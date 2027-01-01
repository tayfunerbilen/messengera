import CoreTransferable
import EraCore
import Foundation
import UIKit
import UniformTypeIdentifiers

/// What somebody chose, dropped or pasted, before it is made ready.
enum Chosen: Sendable {
    case picture(Data)
    /// A copy that belongs to the app.
    case video(URL)

    func prepared() async throws(MediaRefusal) -> OutgoingPhoto {
        switch self {
        case .picture(let data):
            guard let photo = await OutgoingPhoto.prepare(data) else { throw MediaRefusal(String(localized: "Couldn't add the photo")) }
            return photo
        case .video(let url): return try await OutgoingPhoto.prepare(video: url)
        }
    }
}

/// The system deletes its own file as soon as this returns, so it is copied.
struct ChosenVideo: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { ChosenVideo(url: try copy($0.file)) }
    }

    static func copy(_ file: URL) throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: "video-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "video.\(file.pathExtension.isEmpty ? "mov" : file.pathExtension)")
        try FileManager.default.copyItem(at: file, to: url)
        return url
    }
}

extension OutgoingPhoto {
    /// As much as the relay takes.
    static let maxVideoBytes = 14 << 20

    /// Made small enough; one that already is goes as it is, only without the place where it was filmed. Deletes the file.
    static func prepare(video url: URL) async throws(MediaRefusal) -> OutgoingPhoto {
        let folder = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let failed = MediaRefusal(String(localized: "Couldn't add the video"))
        do {
            guard let source = await MediaSource(url), source.canDecodeVideo else { throw failed }
            let made = try await VideoMaker.make(source, desk: MediaDesk(folder: folder, end: .now + 15 * 60, limit: maxVideoBytes))
            guard let result = await MediaSource(made), let shown = result.shown, let still = await result.still(maxPixels: 1280),
                  let poster = UIImage(cgImage: still).jpegData(compressionQuality: 0.8) else { throw failed }
            return OutgoingPhoto(data: poster, width: Int(shown.width.rounded()), height: Int(shown.height.rounded()),
                                 // Mapped, so that ten of them do not fill the memory. The content stays when the file is deleted.
                                 video: Video(data: try Data(contentsOf: made, options: .mappedIfSafe), durationMs: Int(result.seconds * 1000)))
        } catch { throw error as? MediaRefusal ?? failed }
    }
}
