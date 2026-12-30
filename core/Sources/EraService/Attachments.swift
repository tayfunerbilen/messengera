import CoreGraphics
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
    /// Set once the relay has it.
    public var blobId: String?

    var attachment: Attachment? {
        blobId.map { Attachment(id: $0, number: number, name: name, mime: mime, size: size, width: width, height: height) }
    }
}

public enum Attachments {
    public static let maxCount = 10
    static let maxPixels = 2048
    static let maxInput = 60 << 20
    /// The relay takes 15 MB; encryption adds a few bytes.
    static let maxOutput = 14 << 20
    private static let maxPNG = 3 << 20

    static let documents: [String: String] = [
        "pdf": "application/pdf", "txt": "text/plain", "log": "text/plain", "md": "text/markdown", "csv": "text/csv",
        "json": "application/json", "html": "text/html",
        "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
    ]

    /// Checks every path first, then writes prepared copies. Images are scaled down and lose their metadata.
    public static func prepare(paths: [String], cwd: String?, home: EraHome) throws -> [LocalFile] {
        guard paths.count <= maxCount else { throw EraFailure("En fazla \(maxCount) dosya eklenebilir.") }
        var made: [LocalFile] = []
        do {
            for (i, path) in paths.enumerated() {
                let url = try validate(path, cwd: cwd, home: home)
                let (data, name, mime, size) = try load(url)
                let file = UUID().uuidString.lowercased()
                try SafeFile.write(data, to: home.files.appendingPathComponent(file))
                made.append(LocalFile(file: file, number: i + 1, name: name, mime: mime, size: data.count,
                                      width: size.map { Int($0.width) }, height: size.map { Int($0.height) }))
            }
        } catch {
            remove(made, home: home)
            throw error
        }
        return made
    }

    /// A picture from the phone, decoded and written anew, so that nothing but pixels gets here. Returns its path.
    static func store(picture data: Data, id: String, home: EraHome) throws -> String {
        let raw = home.temp.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: raw) }
        try SafeFile.write(data, to: raw)
        guard let image = image(at: raw), let jpeg = encode(opaque(image) ?? image, .jpeg) else { throw EraFailure("Fotoğraf açılamadı.") }
        let file = home.inbox.appendingPathComponent("\(id).jpg")
        try SafeFile.write(jpeg, to: file)
        return file.path
    }

    static func remove(_ files: [LocalFile], home: EraHome) {
        for f in files { try? FileManager.default.removeItem(at: home.files.appendingPathComponent(f.file)) }
    }

    static func validate(_ path: String, cwd: String?, home: EraHome, user: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        let base = cwd.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let url = URL(fileURLWithPath: expanded, relativeTo: base).resolvingSymlinksInPath().standardizedFileURL
        var info = stat()
        guard stat(url.path, &info) == 0 else { throw EraFailure("Dosya bulunamadı: \(path)") }
        guard info.st_mode & S_IFMT == S_IFREG else { throw EraFailure("Bu bir dosya değil: \(path)") }
        guard access(url.path, R_OK) == 0 else { throw EraFailure("Dosya okunamıyor: \(path)") }
        guard info.st_size > 0 else { throw EraFailure("Dosya boş: \(path)") }
        guard info.st_size <= maxInput else { throw EraFailure("Dosya çok büyük: \(path)") }
        let user = user.resolvingSymlinksInPath().path
        let closed = [home.root.resolvingSymlinksInPath().path] + [".ssh", ".aws", ".gnupg", ".config/gh", "Library/Keychains"].map { "\(user)/\($0)" }
        let name = url.lastPathComponent.lowercased()
        guard !name.hasPrefix("."), !name.contains("credential"), !name.contains("secret"),
              !closed.contains(where: { url.path.hasPrefix($0 + "/") }) else { throw mayHoldSecrets(path) }
        // Programs keep their logins in hidden folders. Images are decoded, so nothing else can pass as one.
        if documents[url.pathExtension.lowercased()] != nil {
            guard name != "auth.json" else { throw mayHoldSecrets(path) }
            let session = base?.resolvingSymlinksInPath().standardizedFileURL.path
            let trusted = [user, session].compactMap { $0 }.filter { url.path.hasPrefix($0 + "/") }.max { $0.count < $1.count }
            if url.path.hasPrefix(user + "/"), let trusted, url.path.dropFirst(trusted.count).contains("/.") { throw mayHoldSecrets(path) }
        }
        return url
    }

    private static func mayHoldSecrets(_ path: String) -> EraFailure { EraFailure("Gizli bilgi içerebilecek bir dosya gönderilemez: \(path)") }

    private static func load(_ url: URL) throws -> (Data, String, String, CGSize?) {
        let name = url.lastPathComponent, ext = url.pathExtension.lowercased()
        if let mime = documents[ext] {
            let d = try Data(contentsOf: url)
            guard d.count <= maxOutput else { throw EraFailure("Dosya 14 MB sınırını aşıyor: \(name)") }
            guard !["PRIVATE KEY-----", "\"private_key\""].contains(where: { d.range(of: Data($0.utf8)) != nil }) else { throw mayHoldSecrets(name) }
            return (d, name, mime, nil)
        }
        guard let image = image(at: url) else { throw EraFailure("Bu dosya türü gönderilemiyor ya da fotoğraf açılamadı: \(name)") }
        let stem = url.deletingPathExtension().lastPathComponent
        // Screenshots stay sharp as PNG; photos and heavy images become JPEG.
        let isPhoto = ["jpg", "jpeg", "heic", "heif"].contains(ext)
        if !isPhoto, let png = encode(image, .png), png.count <= maxPNG {
            return (png, stem + ".png", "image/png", CGSize(width: image.width, height: image.height))
        }
        guard let jpeg = encode(opaque(image) ?? image, .jpeg) else { throw EraFailure("Fotoğraf dönüştürülemedi: \(name)") }
        return (jpeg, stem + ".jpg", "image/jpeg", CGSize(width: image.width, height: image.height))
    }

    /// Decodes with the camera orientation applied, at most `maxPixels` on the long side.
    private static func image(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
              let type = CGImageSourceGetType(source) as String?, UTType(type)?.conforms(to: .image) == true else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let long = max(props?[kCGImagePropertyPixelWidth] as? Int ?? 0, props?[kCGImagePropertyPixelHeight] as? Int ?? 0)
        guard long > 0 else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(long, maxPixels),
        ] as CFDictionary)
    }

    private static func opaque(_ image: CGImage) -> CGImage? {
        guard let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let all = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        c.setFillColor(.white)
        c.fill(all)
        c.draw(image, in: all)
        return c.makeImage()
    }

    /// Only the pixels are written, so location, camera and author fields are gone.
    private static func encode(_ image: CGImage, _ type: UTType) -> Data? {
        let data = NSMutableData()
        guard let d = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(d, image, type == .jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary : nil)
        return CGImageDestinationFinalize(d) ? data as Data : nil
    }
}
