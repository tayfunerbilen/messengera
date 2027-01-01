import EraCore
import Photos
import UIKit

/// Gives files of a chat to Photos, to Files and to other apps.
@MainActor
enum Handover {
    /// `button`: where it was asked for, in the window.
    static func share(_ files: [Attachment], from images: ImageStore, button: CGRect? = nil) async {
        if let urls = await urls(files, images) { present(UIActivityViewController(activityItems: urls, applicationActivities: nil), button) }
    }

    static func saveToFiles(_ files: [Attachment], from images: ImageStore) async {
        if let urls = await urls(files, images) { present(UIDocumentPickerViewController(forExporting: urls, asCopy: true)) }
    }

    /// True when all of them are there.
    @discardableResult
    static func saveToPhotos(_ files: [Attachment], from images: ImageStore) async -> Bool {
        guard let urls = await urls(files, images) else { return false }
        switch await PHPhotoLibrary.requestAuthorization(for: .addOnly) {
        case .authorized, .limited: break
        default:
            say(String(localized: "No access to Photos"), String(localized: "To save, allow access in Settings."), offersSettings: true)
            return false
        }
        do {
            try await add(zip(files, urls).map { ($0.kind, $1) })
            Haptic.success.play()
            return true
        } catch {
            say(files.count == 1 ? String(localized: "\(files[0].word) couldn't be saved") : String(localized: "Couldn't save"))
            return false
        }
    }

    /// Photos calls back on a queue of its own.
    private nonisolated static func add(_ files: [(kind: Attachment.Kind, url: URL)]) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            for f in files { PHAssetCreationRequest.forAsset().addResource(with: f.kind == .video ? .video : .photo, fileURL: f.url, options: nil) }
        }
    }

    private static func urls(_ files: [Attachment], _ images: ImageStore) async -> [URL]? {
        var out: [URL] = []
        for f in files {
            do { out.append(try await images.file(f)) } catch {
                say(f.text(for: error as? ImageStore.Failure ?? .offline))
                return nil
            }
        }
        return out
    }

    private static func say(_ title: String, _ text: String? = nil, offersSettings: Bool = false) {
        let alert = UIAlertController(title: title, message: text, preferredStyle: .alert)
        if offersSettings {
            alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: String(localized: "Open Settings"), style: .default) { _ in
                if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
            })
        } else {
            alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
        }
        present(alert)
    }

    /// Asked for in menus, which are gone by the time the file is here.
    private static func present(_ c: UIViewController, _ button: CGRect? = nil) {
        let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
        guard var top = windows.first?.rootViewController else { return }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        // Only in a wide window.
        c.popoverPresentationController?.sourceView = top.view
        c.popoverPresentationController?.sourceRect = button ?? CGRect(x: top.view.bounds.midX, y: top.view.bounds.maxY, width: 0, height: 0)
        top.present(c, animated: true)
    }
}
