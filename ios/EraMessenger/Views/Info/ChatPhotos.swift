import EraCore
import SwiftUI

extension ThreadModel {
    /// Every picture and video of the chat, also those of its questions. The newest first.
    var allPhotos: [Attachment] { kept.map(\.attachment).filter(\.isVisual) }
    /// The sounds and documents, without voice messages.
    var allFiles: [KeptFile] { kept.filter { !$0.attachment.isVisual } }

    /// All of them, the newest first.
    var kept: [KeptFile] {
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

/// Everything that was sent in a chat. Pictures and videos as squares, sounds and documents as rows.
struct ChatMediaView: View {
    enum Page { case media, files }

    let thread: ThreadModel
    /// Nil: the pictures, when there are any.
    @State var page: Page?

    init(thread: ThreadModel, page: Page? = nil) {
        self.thread = thread
        _page = State(initialValue: page)
    }

    var body: some View {
        let photos = thread.allPhotos, files = thread.allFiles
        let shown = photos.isEmpty ? .files : files.isEmpty ? .media : page ?? .media
        Group {
            switch shown {
            case .media: ScrollView { PhotoWall(photos: photos, session: thread.id) }
            case .files: List(files) { KeptFileRow(file: $0) }.onCanvas()
            }
        }
        .navigationTitle("Medya ve dosyalar")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !photos.isEmpty, !files.isEmpty {
                ToolbarItem(placement: .principal) {
                    Picker("Medya ve dosyalar", selection: Binding { shown } set: { page = $0 }) {
                        Text("Medya").tag(Page.media)
                        Text("Dosyalar").tag(Page.files)
                    }
                    .pickerStyle(.segmented).fixedSize()
                }
            }
        }
    }
}

/// Three squares in a row. The viewer leads through all of them, also those that are not shown here.
private struct PhotoWall: View {
    @Environment(AppModel.self) private var model
    let photos: [Attachment]
    let session: String
    @State private var opened: Attachment?
    @Namespace private var zoom

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.xs), count: 3), spacing: Space.xs) {
            ForEach(photos) { photo in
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
