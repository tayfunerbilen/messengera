import EraCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A prepared copy of an attachment, kept in `files/` while its request is open so it can be uploaded again.
public struct LocalFile: Codable, Sendable, Hashable {
    /// File name inside `files/`.
    public var file: String
    public var number: Int
    public var name: String
    public var mime: String
    public var size: Int
    public var width: Int?
    public var height: Int?
    public var durationMs: Int?
    public var levels: [Int]?
    /// Set once the relay has it.
    public var blobId: String?
    /// The still picture of a video, also inside `files/`.
    public var posterFile: String?
    public var posterBlobId: String?

    var attachment: Attachment? {
        blobId.map {
            Attachment(id: $0, number: number, name: name, mime: mime, size: size, width: width, height: height, durationMs: durationMs, levels: levels, poster: posterBlobId)
        }
    }

    /// Everything of it inside `files/`.
    var localNames: [String] { [file, posterFile].compactMap(\.self) }

    enum Part { case itself, poster }
    /// What the relay does not have yet.
    var missing: (part: Part, file: String)? {
        blobId == nil ? (.itself, file) : posterBlobId == nil ? posterFile.map { (.poster, $0) } : nil
    }
}

/// A file as it goes to the phone.
struct Prepared: Sendable {
    var data: Data
    var name: String
    var mime: String
    var width: Int?
    var height: Int?
    var durationMs: Int?
    var levels: [Int]?
    var poster: Data?
}

/// A file that was not taken. `file` is only its name, `reason` a sentence in the language of the user.
public struct RefusedFile: Codable, Sendable, Equatable {
    public var file: String
    public var reason: String
}

public enum Attachments {
    /// Per message.
    public static let maxCount = 10
    /// The relay takes 15 MB; encryption adds a few bytes.
    static let maxOutput = 14 << 20
    private static let maxPicture = 60 << 20
    /// Sounds and videos are converted from the disk.
    private static let maxMedia = 4 << 30

    /// Everything else gets the type that the system knows for its extension.
    static let documents: [String: String] = [
        "pdf": "application/pdf", "txt": "text/plain", "log": "text/plain", "md": "text/markdown", "csv": "text/csv",
        "json": "application/json", "html": "text/html", "svg": "image/svg+xml", "ts": "text/plain", "mts": "text/plain",
        "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
    ]
    private static let videos: Set = ["mp4", "m4v", "mov", "qt", "webm", "mkv", "avi", "wmv", "asf", "flv", "mpg", "mpeg", "m2v", "3gp", "3g2", "ogv", "m2ts"]
    /// Recordings of a television or a camera, but also TypeScript.
    private static let streamsOrText: Set = ["ts", "mts"]
    private static let sounds: Set = ["mp3", "m4a", "m4b", "aac", "wav", "wave", "aif", "aiff", "aifc", "caf", "flac", "ogg", "oga", "opus", "wma", "amr", "ac3", "mka", "au"]
    private static let pictures: Set<String> = Set((CGImageSourceCopyTypeIdentifiers() as? [String] ?? []).compactMap { UTType($0) }.filter { $0.conforms(to: .image) }
        .flatMap { $0.tags[.filenameExtension] ?? [] })

    /// Keys, certificates and the stores in which programs keep logins.
    private static let secretTypes: Set = ["pem", "key", "p8", "p12", "pfx", "p7b", "p7c", "cer", "crt", "der", "csr", "mobileprovision", "provisionprofile", "keychain", "keychain-db",
                                           "env", "jks", "keystore", "ppk", "kdb", "kdbx", "gpg", "pgp", "asc", "ovpn", "1pif", "1pux", "agilekeychain", "opvault"]
    private static let secretNames: Set = ["auth.json", "logins.json", "login data", "login data for account", "key3.db", "key4.db", "signons.sqlite", "cookies", "cookies.sqlite",
                                           "cookies.binarycookies", "web data", "passwords.csv", "chrome passwords.csv", "id_rsa", "id_dsa", "id_ecdsa", "id_ed25519"]
    private static let secretWords = ["PRIVATE KEY-----", "PRIVATE KEY BLOCK-----", "PuTTY-User-Key-File", "\"private_key\""]

    typealias Refusal = MediaRefusal

    enum Sort: String, Codable, Sendable { case picture, video, sound, other }
    struct Checked { var url: URL; var sort: Sort; var isHidden: Bool }

    /// All or nothing: one bad file is an error.
    static func prepare(_ files: [HandedFile], home: EraHome) async throws -> [LocalFile] {
        guard files.count <= maxCount else { throw EraFailure(tx("You can attach \(maxCount) files at most.", tr: "En fazla \(maxCount) dosya eklenebilir.")) }
        let (made, refused) = try await take(files, home: home, isStrict: true)
        guard refused.isEmpty else { throw failure(refused) }
        return made
    }

    static func failure(_ refused: [RefusedFile]) -> EraFailure { EraFailure(refused.map { "\($0.file): \($0.reason)" }.joined(separator: " ")) }

    /// Writes prepared copies and uses up what was handed over. `isStrict`: the first bad file ends it, and nothing is made.
    static func take(_ handed: [HandedFile], home: EraHome, isStrict: Bool = false, ffmpeg: String? = Tools.ffmpeg()) async throws -> (files: [LocalFile], refused: [RefusedFile]) {
        defer { HandedFile.remove(handed, home: home) }
        var refused: [(Int, RefusedFile)] = [], good: [(Int, Checked)] = [], made: [LocalFile] = []
        func refuse(_ i: Int, _ e: any Error) throws {
            if e is CancellationError { throw e }
            refused.append((i, RefusedFile(file: handed[i].name, reason: (e as? Refusal)?.reason ?? tx("The file couldn't be prepared.", tr: "Dosya hazırlanamadı."))))
        }
        do {
            for (i, file) in handed.enumerated() {
                do { good.append((i, try file.checked(home))) } catch { try refuse(i, error) }
            }
            if !isStrict || refused.isEmpty {
                for (i, file) in good {
                    try Task.checkCancellation()
                    do { made.append(try keep(await load(file, home: home, ffmpeg: ffmpeg), number: made.count + 1, home: home)) } catch { try refuse(i, error) }
                    if isStrict, !refused.isEmpty { break }
                }
            }
        } catch {
            remove(made, home: home)
            throw error
        }
        if isStrict, !refused.isEmpty { remove(made, home: home); made = [] }
        return (made, refused.sorted { $0.0 < $1.0 }.map(\.1))
    }

    private static func keep(_ p: Prepared, number: Int, home: EraHome) throws -> LocalFile {
        func write(_ d: Data) throws -> String {
            let file = UUID().uuidString.lowercased()
            try SafeFile.write(d, to: home.files.appendingPathComponent(file))
            return file
        }
        return LocalFile(file: try write(p.data), number: number, name: p.name, mime: p.mime, size: p.data.count, width: p.width, height: p.height,
                         durationMs: p.durationMs, levels: p.levels, posterFile: p.poster.flatMap { try? write($0) })
    }

    static func remove(_ files: [LocalFile], home: EraHome) {
        for f in files.flatMap(\.localNames) { try? FileManager.default.removeItem(at: home.files.appendingPathComponent(f)) }
    }

    /// In the program that the session started: the service itself never looks at the user's folders.
    static func check(_ path: String, cwd: String?, home: EraHome, user: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> Checked {
        let expanded = (path as NSString).expandingTildeInPath
        let base = cwd.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let url = URL(fileURLWithPath: expanded, relativeTo: base).resolvingSymlinksInPath().standardizedFileURL
        var info = stat()
        guard stat(url.path, &info) == 0 else { throw Refusal(tx("The file wasn't found.", tr: "Dosya bulunamadı.")) }
        guard info.st_mode & S_IFMT == S_IFREG else { throw Refusal(tx("This isn't a file.", tr: "Bu bir dosya değil.")) }
        guard access(url.path, R_OK) == 0 else { throw Refusal(tx("The file can't be read.", tr: "Dosya okunamıyor.")) }
        guard info.st_size > 0 else { throw Refusal(tx("The file is empty.", tr: "Dosya boş.")) }

        let user = user.resolvingSymlinksInPath().path
        let closed = [home.root.resolvingSymlinksInPath().path] + [".ssh", ".aws", ".gnupg", ".config/gh", "Library/Keychains"].map { "\(user)/\($0)" }
        let name = url.lastPathComponent.lowercased(), ext = url.pathExtension.lowercased()
        guard !name.hasPrefix("."), !name.contains("credential"), !name.contains("secret"), !secretNames.contains(name), !secretTypes.contains(ext),
              !closed.contains(where: { url.path.hasPrefix($0 + "/") }) else { throw Refusal.secret }

        let sort: Sort = videos.contains(ext) || streamsOrText.contains(ext) && isTransportStream(url) ? .video : sounds.contains(ext) ? .sound : documents[ext] == nil && (pictures.contains(ext) || Pictures.isPicture(url)) ? .picture : .other
        switch sort {
        case .picture: guard info.st_size <= maxPicture else { throw Refusal(tx("The photo is too large. The limit is 60 MB.", tr: "Fotoğraf çok büyük; en fazla 60 MB olabilir.")) }
        case .video, .sound: guard info.st_size <= maxMedia else { throw Refusal(tx("The file is too large. The limit is 4 GB.", tr: "Dosya çok büyük; en fazla 4 GB olabilir.")) }
        case .other: guard info.st_size <= maxOutput else { throw Refusal.tooLarge }
        }
        // Programs keep their logins in hidden folders. What is decoded and written anew carries nothing else along.
        let session = base?.resolvingSymlinksInPath().standardizedFileURL.path
        let trusted = [user, session].compactMap { $0 }.filter { url.path.hasPrefix($0 + "/") }.max { $0.count < $1.count }
        let isHidden = url.path.hasPrefix(user + "/") && trusted.map { url.path.dropFirst($0.count).contains("/.") } ?? false
        if isHidden, sort == .other { throw Refusal.secret }
        return Checked(url: url, sort: sort, isHidden: isHidden)
    }

    /// Its packets of 188 bytes, in a camera with 4 more in front, all begin with the same byte.
    private static func isTransportStream(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        let b = [UInt8]((try? h.read(upToCount: 5 * 192)) ?? Data())
        return [(0, 188), (4, 192)].contains { first, step in
            let starts = stride(from: first, to: b.count, by: step)
            return b.count >= 3 * step && starts.allSatisfy { b[$0] == 0x47 }
        }
    }

    private static func load(_ file: Checked, home: EraHome, ffmpeg: String?) async throws -> Prepared {
        let url = file.url
        switch file.sort {
        case .picture:
            if let gif = Pictures.animation(at: url), let video = try await Media.prepare(animation: gif, of: url, home: home) { return video }
            guard let picture = Pictures.prepare(url) else { throw Refusal(tx("The photo couldn't be opened.", tr: "Fotoğraf açılamadı.")) }
            return picture
        case .video, .sound: return try await Media.prepare(url, isVideo: file.sort == .video, mustEncode: file.isHidden, home: home, ffmpeg: ffmpeg)
        case .other: return Prepared(data: try untouched(url), name: url.lastPathComponent, mime: mime(url.pathExtension.lowercased()))
        }
    }

    /// The content of a file that goes to the phone as it is.
    static func untouched(_ url: URL) throws -> Data {
        guard let d = try? Data(contentsOf: url) else { throw Refusal(tx("The file can't be read.", tr: "Dosya okunamıyor.")) }
        guard d.count <= maxOutput else { throw Refusal.tooLarge }
        guard !secretWords.contains(where: { d.range(of: Data($0.utf8)) != nil }) else { throw Refusal.secret }
        return d
    }

    /// Never one that the phone would try to play or draw: this file is neither.
    static func mime(_ ext: String) -> String {
        let known = documents[ext] ?? UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        return Attachment(id: "", number: 0, name: "", mime: known, size: 0).kind == .file ? known : "application/octet-stream"
    }
}

extension MediaRefusal {
    static var secret: MediaRefusal { MediaRefusal(tx("It may hold secrets, so it isn't sent.", tr: "Gizli bilgi içerebileceği için gönderilmez.")) }
    static var tooLarge: MediaRefusal { MediaRefusal(tx("The file is too large. The limit is 14 MB.", tr: "Dosya çok büyük; en fazla 14 MB gönderilebilir.")) }
}
