import EraCore
import SwiftUI

extension ThreadModel {
    /// Every picture and video of the chat, also those of its questions. The newest first.
    var allPhotos: [Attachment] { kept.map(\.attachment).filter(\.isVisual) }
    /// The sounds and documents, without voice messages.
    var allFiles: [KeptFile] { kept.filter { !$0.attachment.isVisual } }

    private var kept: [KeptFile] {
        var known: Set<String> = []
        let all = items.flatMap { item in
            switch item.kind {
            case .message(let m, let card): ((m.voice == nil ? m.attachments : []) + (card?.request.attachments ?? [])).map { KeptFile(attachment: $0, at: m.createdAt) }
            case .card(let card): card.request.attachments.map { KeptFile(attachment: $0, at: card.request.createdAt) }
            default: [KeptFile]()
            }
        }
        return all.filter { known.insert($0.id).inserted }.reversed()
    }
}

struct KeptFile: Identifiable, Equatable {
    let attachment: Attachment
    let at: Millis
    var id: String { attachment.id }
}

private extension [Attachment] {
    var sectionTitle: String { contains { $0.kind == .video } ? "Fotoğraflar ve videolar" : "Fotoğraflar" }
}

/// The newest pictures in the info of a chat, and the way to all of them.
struct PhotoSection: View {
    let thread: ThreadModel
    private static let count = 6

    var body: some View {
        let photos = thread.allPhotos
        if !photos.isEmpty {
            Section(photos.sectionTitle) {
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
            .navigationTitle(thread.allPhotos.sectionTitle)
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
                PhotoTile(photo: photo, mark: nil) { opened = photo }
                    .aspectRatio(1, contentMode: .fit)
                    .photoSource(photo.id, in: zoom)
                    .accessibilityLabel(Text(verbatim: [photo].spoken(0)))
            }
        }
        .fullScreenCover(item: $opened) { ImageViewer(photos: photos, start: $0.id, session: session, zoom: zoom) }
        .onChange(of: model.chatRequests) { opened = nil }
    }
}
