import EraCore
import Foundation

/// A file on its way from a session to the service.
///
/// macOS asks per program whether it may look into Documents, Desktop or Downloads. The service would raise that window at any time and stand still behind it.
/// So the short-lived `era` that the session started reads the file, as a part of that session, and the service gets a copy inside its own folder.
public struct HandedFile: Codable, Sendable, Equatable {
    /// Its own name, without the folder.
    public var name: String
    /// The folder of the copy inside `tmp/`; it holds nothing else. Nil when the file was refused.
    public var copy: UUID?
    var sort: Attachments.Sort?
    var isHidden: Bool?
    /// A sentence in the language of the user.
    public var refusal: String?

    /// `isStrict`: one bad file spoils all, so nothing is copied then.
    static func hand(_ paths: [String], cwd: String?, home: EraHome, isStrict: Bool) -> [HandedFile] {
        let checked = paths.map { path in
            ((path as NSString).lastPathComponent, Result { try Attachments.check(path, cwd: cwd, home: home) })
        }
        let mustCopy = !isStrict || paths.count <= Attachments.maxCount && checked.allSatisfy { (try? $0.1.get()) != nil }
        return checked.map { name, result in
            do {
                let file = try result.get()
                guard mustCopy else { return HandedFile(name: name) }
                let id = UUID()
                try copy(file.url, to: folder(id, home))
                return HandedFile(name: file.url.lastPathComponent, copy: id, sort: file.sort, isHidden: file.isHidden)
            } catch { return HandedFile(name: name, refusal: (error as? Attachments.Refusal)?.reason ?? tx("The file can't be read.", tr: "Dosya okunamıyor.")) }
        }
    }

    /// On the same disk this takes no time and no room, however long the video is.
    private static func copy(_ from: URL, to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let to = folder.appendingPathComponent(from.lastPathComponent)
        guard copyfile(from.path, to.path, nil, copyfile_flags_t(COPYFILE_CLONE)) == 0, chmod(to.path, 0o600) == 0 else {
            try? FileManager.default.removeItem(at: folder)
            throw Attachments.Refusal(tx("The file can't be read.", tr: "Dosya okunamıyor."))
        }
    }

    static func remove(_ files: [HandedFile], home: EraHome) {
        for id in files.compactMap(\.copy) { try? FileManager.default.removeItem(at: folder(id, home)) }
    }

    private static func folder(_ id: UUID, _ home: EraHome) -> URL { home.temp.appendingPathComponent("dosya-\(id.uuidString.lowercased())") }

    /// Only ever inside `tmp/`: whatever the caller names, the service opens nothing else.
    func checked(_ home: EraHome) throws -> Attachments.Checked {
        if let refusal { throw Attachments.Refusal(refusal) }
        guard let copy, let sort, !name.contains("/"), !["", ".", ".."].contains(name) else { throw Attachments.Refusal(tx("The file couldn't be prepared.", tr: "Dosya hazırlanamadı.")) }
        let url = Self.folder(copy, home).appendingPathComponent(name)
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw Attachments.Refusal(tx("The file wasn't found.", tr: "Dosya bulunamadı.")) }
        guard info.st_mode & S_IFMT == S_IFREG else { throw Attachments.Refusal(tx("This isn't a file.", tr: "Bu bir dosya değil.")) }
        return Attachments.Checked(url: url, sort: sort, isHidden: isHidden ?? true)
    }
}
