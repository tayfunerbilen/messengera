import SwiftUI

/// Pictures the user chose for chats. They stay on this phone.
@MainActor
final class AvatarStore {
    private let folder: URL
    private let cache = NSCache<NSString, UIImage>()
    private var shared: [String: Shared] = [:]
    private var drawing: Task<Void, Never>?
    /// Sharp at every size in which an avatar is shown.
    static let side: CGFloat = 512

    init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Cut to a square around the middle. Returns the name of the file.
    func save(_ image: UIImage) -> String? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = Self.side / min(size.width, size.height)
        let drawn = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let square = UIGraphicsImageRenderer(size: CGSize(width: Self.side, height: Self.side), format: format).image { _ in
            image.draw(in: CGRect(x: (Self.side - drawn.width) / 2, y: (Self.side - drawn.height) / 2, width: drawn.width, height: drawn.height))
        }
        let name = UUID().uuidString.lowercased() + ".jpg"
        guard let data = square.jpegData(compressionQuality: 0.85),
              (try? data.write(to: folder.appending(path: name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil else { return nil }
        cache.setObject(square, forKey: name as NSString)
        return name
    }

    /// Small files, so reading one in place is quicker than showing a placeholder.
    func image(_ name: String) -> UIImage? {
        if let i = cache.object(forKey: name as NSString) { return i }
        guard let i = UIImage(contentsOfFile: folder.appending(path: name).path) else { return nil }
        cache.setObject(i, forKey: name as NSString)
        return i
    }

    /// A small one that comes from the Mac.
    func keep(_ data: Data, as name: String) { try? data.write(to: folder.appending(path: name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }

    /// Deletes all others.
    func sweep(keeping names: Set<String>) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !names.contains(name) { remove(name) }
    }

    func remove(_ name: String) {
        cache.removeObject(forKey: name as NSString)
        try? FileManager.default.removeItem(at: folder.appending(path: name))
    }

    // MARK: For notifications

    /// All that is seen of a chat in a notification.
    struct Shared: Equatable, Sendable {
        var name: String
        var look: ChatAvatar?
    }

    /// Draws into the app group what has changed, away from the main thread, and removes the pictures of chats that are gone.
    func share(_ chats: [String: Shared], to target: @escaping @Sendable (String) -> URL? = AppGroup.avatar) {
        guard chats != shared else { return }
        let new = chats.filter { shared[$0.key] != $0.value }, isFirst = shared.isEmpty
        let gone = shared.keys.filter { chats[$0] == nil }
        shared = chats
        drawing = Task.detached(priority: .utility) { [folder, before = drawing] in
            await before?.value
            // What is there from an earlier launch may belong to chats that are gone.
            if isFirst, var all = target("")?.deletingLastPathComponent() {
                let known = Set(chats.keys.compactMap { target($0)?.lastPathComponent })
                for f in (try? FileManager.default.contentsOfDirectory(at: all, includingPropertiesForKeys: nil)) ?? [] where !known.contains(f.lastPathComponent) {
                    try? FileManager.default.removeItem(at: f)
                }
                try? FileManager.default.createDirectory(at: all, withIntermediateDirectories: true)
                all.excludeFromBackup()
            }
            for id in gone { target(id).map { try? FileManager.default.removeItem(at: $0) } }
            for (id, chat) in new {
                guard let url = target(id) else { continue }
                let photo = chat.look?.photo.flatMap { UIImage(contentsOfFile: folder.appending(path: $0).path) }
                try? AvatarPicture.draw(id, name: chat.name, emoji: chat.look?.emoji, color: chat.look?.color, photo: photo).pngData()?.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        }
    }

    func clear() {
        share([:])
        cache.removeAllObjects()
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
}
