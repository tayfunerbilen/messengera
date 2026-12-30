import CoreTransferable
import EraCore
import SwiftUI
import UniformTypeIdentifiers

/// What a long press on a message offers.
struct MessageMenu: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    /// The words of the bubble, where they are not those of the message.
    var words: String?

    private var text: String { words ?? message.text }
    private var photos: [Attachment] { message.voice == nil && words == nil ? message.attachments : [] }

    var body: some View {
        if message.isFailed {
            if message.delivery == .failed { Button("Yeniden gönder", systemImage: "arrow.clockwise") { model.resend(message) } }
            copy
            Divider()
            Button("Sil", systemImage: "trash", role: .destructive) { model.delete(message) }
        } else {
            Button("Yanıtla", systemImage: "arrowshape.turn.up.left") { model.reply(to: message) }
            copy
            share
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
        let files = (message.voice == nil ? photos : message.attachments).map { SharedFile(attachment: $0, images: model.images) }
        if !files.isEmpty {
            ShareLink(items: files) { SharePreview($0.name) } label: { Label("Paylaş", systemImage: "square.and.arrow.up") }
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

/// A picture or the sound of a voice message on its way to another app. It is loaded only when that app takes it.
struct SharedFile: Transferable {
    let attachment: Attachment
    let images: ImageStore

    private var type: UTType { UTType(mimeType: attachment.mime) ?? .data }
    var name: String { type.conforms(to: .audio) ? "Sesli mesaj" : "Fotoğraf" }

    static var transferRepresentation: some TransferRepresentation {
        file(.mpeg4Audio)
        file(.png)
        file(.jpeg)
        FileRepresentation(exportedContentType: .image) { try await $0.file() }
            .exportingCondition { ![.mpeg4Audio, .png, .jpeg].contains($0.type) }
    }

    private static func file(_ type: UTType) -> some TransferRepresentation<SharedFile> {
        FileRepresentation(exportedContentType: type) { try await $0.file() }.exportingCondition { $0.type == type }
    }

    private func file() async throws -> SentTransferredFile {
        let folder = URL.temporaryDirectory.appending(path: "shared/\(attachment.id)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name).appendingPathExtension(for: type)
        try await images.data(attachment.id).write(to: url, options: .completeFileProtection)
        return SentTransferredFile(url)
    }
}

/// A tap on a message that did not get through.
struct FailureDialog: ViewModifier {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content.confirmationDialog(message.delivery == .failed ? "Mesaj gönderilemedi" : "Anlaşılamadı", isPresented: $isPresented, titleVisibility: .visible) {
            if message.delivery == .failed { Button("Yeniden gönder") { model.resend(message) } }
            Button("Sil", role: .destructive) { model.delete(message) }
            Button("Vazgeç", role: .cancel) {}
        }
    }
}
