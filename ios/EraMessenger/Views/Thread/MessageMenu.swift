import EraCore
import SwiftUI
import UniformTypeIdentifiers

/// What a long press on a message offers.
struct MessageMenu: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    /// The words of the bubble, where they are not those of the message.
    var words: String?
    /// What stands in the bubble, where the message does not carry it itself.
    var files: [Attachment] = []

    private var text: String { words ?? message.text }
    private var shown: [Attachment] { words == nil ? message.attachments : files }
    private var photos: [Attachment] { message.voice == nil && words == nil ? message.attachments.filter { $0.kind == .image } : [] }

    var body: some View {
        if message.isFailed {
            if MessageFailure(message).canResend, model.store.canSend(message.sessionId) { Button("Yeniden gönder", systemImage: "arrow.clockwise") { model.resend(message) } }
            copy
            Divider()
            Button("Sil", systemImage: "trash", role: .destructive) { model.delete(message) }
        } else {
            Button("Yanıtla", systemImage: "arrowshape.turn.up.left") { model.reply(to: message) }
            copy
            share
            if message.author != .user { SaveButtons(files: shown) }
            Divider()
            if model.store.thread(message.sessionId).pinned.contains(where: { $0.id == message.id }) {
                Button("Sabitlemeyi kaldır", systemImage: "pin.slash") { model.setPinned(false, message: message.id, in: message.sessionId) }
            } else {
                Button("Sabitle", systemImage: "pin") { model.setPinned(true, message: message.id, in: message.sessionId) }
            }
        }
    }

    @ViewBuilder private var copy: some View {
        if !photos.isEmpty {
            Button("Kopyala", systemImage: "doc.on.doc") { Task { await copyPhotos() } }
        } else if !text.isEmpty {
            Button("Kopyala", systemImage: "doc.on.doc") { UIPasteboard.general.string = text }
        }
    }

    @ViewBuilder private var share: some View {
        if !shown.isEmpty {
            ShareFilesButton(files: shown)
        } else if !text.isEmpty {
            ShareLink(item: text) { Label("Paylaş", systemImage: "square.and.arrow.up") }
        }
    }

    private func copyPhotos() async {
        var items: [[String: Any]] = []
        for photo in photos {
            guard let data = try? await model.images.data(photo.id) else { continue }
            items.append([(UTType(mimeType: photo.mime) ?? .image).identifier: data])
        }
        if !items.isEmpty { UIPasteboard.general.items = items }
    }
}

/// Pictures and videos belong to Photos, everything else to Files.
struct SaveButtons: View {
    @Environment(AppModel.self) private var model
    let files: [Attachment]

    var body: some View {
        let visual = files.filter(\.isVisual), others = files.filter { !$0.isVisual }
        if !visual.isEmpty {
            Button("Fotoğraflar'a kaydet", systemImage: "square.and.arrow.down") { Task { await Handover.saveToPhotos(visual, from: model.images) } }
        }
        if !others.isEmpty {
            Button("Dosyalar'a kaydet", systemImage: "folder") { Task { await Handover.saveToFiles(others, from: model.images) } }
        }
    }
}

struct ShareFilesButton: View {
    @Environment(AppModel.self) private var model
    let files: [Attachment]

    var body: some View {
        Button("Paylaş", systemImage: "square.and.arrow.up") { Task { await Handover.share(files, from: model.images) } }
    }
}

/// A tap on a message that did not get through.
struct FailureDialog: ViewModifier {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        let failure = MessageFailure(message)
        content.confirmationDialog(Text(verbatim: failure.title), isPresented: $isPresented, titleVisibility: .visible) {
            if failure.canResend, model.store.canSend(message.sessionId) { Button("Yeniden gönder") { model.resend(message) } }
            if !message.text.isEmpty { Button("Kopyala") { UIPasteboard.general.string = message.text } }
            Button("Sil", role: .destructive) { model.delete(message) }
            Button("Vazgeç", role: .cancel) {}
        }
    }
}
