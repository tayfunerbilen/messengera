import EraCore
import SwiftUI

extension ThreadModel {
    /// Every picture of the chat, also those of its questions. The newest first.
    var allPhotos: [Attachment] {
        var known: Set<String> = []
        let all = items.flatMap { item in
            switch item.kind {
            case .message(let m, let card): m.attachments + (card?.request.attachments ?? [])
            case .card(let card): card.request.attachments
            default: [Attachment]()
            }
        }
        return all.filter { $0.mime.hasPrefix("image/") && known.insert($0.id).inserted }.reversed()
    }
}

/// The newest pictures in the info of a chat, and the way to all of them.
struct PhotoSection: View {
    let thread: ThreadModel
    private static let count = 6

    var body: some View {
        let photos = thread.allPhotos
        if !photos.isEmpty {
            Section("Fotoğraflar") {
                PhotoWall(photos: photos, session: thread.id, shown: Self.count).listRowInsets(EdgeInsets())
                if photos.count > Self.count {
                    NavigationLink("Tümünü gör") { AllPhotosView(thread: thread) }.foregroundStyle(Color.accentColor)
                }
            }
        }
    }
}

struct AllPhotosView: View {
    let thread: ThreadModel

    var body: some View {
        ScrollView { PhotoWall(photos: thread.allPhotos, session: thread.id) }
            .navigationTitle("Fotoğraflar")
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// Three squares in a row. The viewer leads through all of them, also those that are not shown here.
private struct PhotoWall: View {
    @Environment(AppModel.self) private var model
    let photos: [Attachment]
    let session: String
    var shown = Int.max
    @State private var opened: Attachment?
    @Namespace private var zoom

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.xs), count: 3), spacing: Space.xs) {
            ForEach(photos.prefix(shown)) { photo in
                PhotoTile(photo: photo) { opened = photo }
                    .aspectRatio(1, contentMode: .fit)
                    .photoSource(photo.id, in: zoom)
                    .accessibilityLabel("Fotoğraf")
            }
        }
        .fullScreenCover(item: $opened) { ImageViewer(photos: photos, start: $0.id, session: session, zoom: zoom) }
        .onChange(of: model.chatRequests) { opened = nil }
    }
}
