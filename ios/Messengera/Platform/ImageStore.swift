import EraCore
import ImageIO
import UIKit

/// Decrypted pictures, videos, sounds and files, cached on the device because the relay keeps them for a week only.
/// What the user sends waits in a folder of its own, which the system never empties, until the relay has it.
actor ImageStore {
    enum Failure: Error { case gone, unreadable, offline }

    private let folder: URL
    private let outgoing: URL
    private var running: [String: Task<Data, Error>] = [:]
    private let fetch: @Sendable (String) async throws -> Data
    private static let shared = URL.temporaryDirectory.appending(path: "shared")
    private static let protection: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]

    init(folder: URL, outgoing: URL? = nil, fetch: @escaping @Sendable (String) async throws -> Data) {
        self.folder = folder
        self.outgoing = outgoing ?? folder.appending(path: "outgoing")
        self.fetch = fetch
        for f in [self.folder, self.outgoing] { try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true) }
    }

    /// `maxPixels` is the longer side; pictures are decoded at that size to keep memory low.
    func image(_ id: String, maxPixels: Int) async throws -> UIImage {
        guard let image = Self.decode(try await data(id), maxPixels: maxPixels) else { throw Failure.unreadable }
        return UIImage(cgImage: image)
    }

    static func decode(_ data: Data, maxPixels: Int) -> CGImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: maxPixels]
        return CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) }
    }

    /// A copy under its own name, for players, previews and other apps. They are deleted at the next launch.
    func file(_ a: Attachment) async throws -> URL {
        let data = try await data(a.id), place = Self.shared.appending(path: a.id), url = place.appending(path: a.fileName)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        // The file system shares the bytes of a copy. What still waits for the relay has another folder.
        do { try FileManager.default.copyItem(at: folder.appending(path: a.id), to: url) } catch { try data.write(to: url, options: Self.protection) }
        return url
    }

    func prefetch(_ ids: [String]) async { for id in ids { _ = try? await data(id) } }

    /// Mapped, not read: a video has up to 14 MB.
    func data(_ id: String) async throws -> Data {
        // Ids come from the Mac, but they become file names here.
        guard UUID(uuidString: id) != nil else { throw Failure.unreadable }
        let url = folder.appending(path: id)
        if let d = (try? Data(contentsOf: url, options: .mappedIfSafe)) ?? waiting(id) { return d }
        if let t = running[id] { return try await t.value }
        let t = Task { [fetch] in
            do { return try await fetch(id) }
            catch RelayError.http(404) { throw Failure.gone }
            catch EraError.decryptionFailed { throw Failure.unreadable }
            catch { throw Failure.offline }
        }
        running[id] = t
        defer { running[id] = nil }
        let d = try await t.value
        try? d.write(to: url, options: Self.protection)
        return d
    }

    // MARK: On its way out

    func keep(_ data: Data, as id: String) throws { try data.write(to: outgoing.appending(path: id), options: Self.protection) }

    /// Nil when it was sent already.
    func waiting(_ id: String) -> Data? { UUID(uuidString: id) == nil ? nil : try? Data(contentsOf: outgoing.appending(path: id)) }

    /// The relay has it as `blob`; from now on it is found under that name.
    func uploaded(_ id: String, as blob: String) {
        guard UUID(uuidString: blob) != nil else { return }
        try? waiting(id)?.write(to: folder.appending(path: blob), options: Self.protection)
    }

    func forget(waiting id: String) {
        guard UUID(uuidString: id) != nil else { return }
        try? FileManager.default.removeItem(at: outgoing.appending(path: id))
    }

    /// Of a deleted chat.
    func remove(_ ids: [String]) {
        for id in ids where UUID(uuidString: id) != nil {
            for f in [folder, outgoing, Self.shared] { try? FileManager.default.removeItem(at: f.appending(path: id)) }
        }
    }

    /// Deletes what belongs to no message any more. A new file may belong to one that is just being made.
    func sweep(keeping ids: Set<String>, olderThan age: TimeInterval = 86_400) {
        try? FileManager.default.removeItem(at: Self.shared)
        func files(_ folder: URL) -> [URL] { (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] }
        for f in files(outgoing) + files(folder).filter({ UUID(uuidString: $0.lastPathComponent) != nil }) where !ids.contains(f.lastPathComponent) {
            guard let made = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, made.timeIntervalSinceNow < -age else { continue }
            try? FileManager.default.removeItem(at: f)
        }
    }

    func clear() {
        try? FileManager.default.removeItem(at: Self.shared)
        for f in [folder, outgoing] {
            try? FileManager.default.removeItem(at: f)
            try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        }
    }
}

/// A picture made ready for sending: scaled down, turned upright and without the place where it was taken. Or a video, see `prepare(video:)`.
struct OutgoingPhoto: Sendable, Identifiable {
    let id = UUID().uuidString.lowercased()
    /// Of a video its still picture.
    var data: Data
    var width: Int
    var height: Int
    var video: Video?
    struct Video: Sendable {
        var data: Data
        var durationMs: Int
        let poster = UUID().uuidString.lowercased()
    }
    /// Everything that has to be uploaded.
    var files: [(id: String, data: Data)] { video.map { [($0.poster, data), (id, $0.data)] } ?? [(id, data)] }
    static let maxPixels = 2048, maxCount = 10

    static func prepare(_ original: Data) async -> OutgoingPhoto? {
        await Task.detached(priority: .userInitiated) {
            guard let image = ImageStore.decode(original, maxPixels: maxPixels) else { return nil }
            let format = UIGraphicsImageRendererFormat()
            (format.scale, format.opaque, format.preferredRange) = (1, true, .standard)
            // Drawn anew: not every picture that can be shown can be written as JPEG, and stickers need a ground.
            let all = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            let jpeg = UIGraphicsImageRenderer(size: all.size, format: format).jpegData(withCompressionQuality: 0.8) { c in
                UIColor.white.setFill()
                c.fill(all)
                UIImage(cgImage: image).draw(in: all)
            }
            return OutgoingPhoto(data: jpeg, width: image.width, height: image.height)
        }.value
    }
}
