import EraCore
import SwiftUI

/// A photo that fills its frame. A tap opens it, or loads it again when that did not work. Give it a frame and an accessibility label.
struct PhotoTile: View {
    @Environment(AppModel.self) private var model
    let photo: Attachment
    /// The number the user says aloud.
    var number: Int?
    let action: () -> Void
    @State private var phase = AttachmentImage.Phase.loading
    @State private var attempt = 0

    var body: some View {
        Button {
            if case .failed(_, canRetry: true) = phase { attempt += 1 } else { action() }
        } label: {
            Color.code
                .overlay { content }
                // A clipped picture still takes touches outside its frame, on the tile next to it.
                .clipShape(.rect)
                .contentShape(.rect)
                .overlay(alignment: .bottomTrailing) { if let number { NumberBadge(number: number).padding(6) } }
        }
        .buttonStyle(.plain)
        .task(id: attempt) {
            // Coming back to the screen starts this again.
            if case .ready = phase { return }
            phase = .loading
            if let new = await AttachmentImage.load(photo.id, maxPixels: 900, from: model.images) { withAnimation(.fade) { phase = new } }
        }
        .accessibilityAddTraits(.isImage)
        .accessibilityValue(Text(verbatim: { if case .failed(let text, _) = phase { text } else { "" } }()))
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .loading: ProgressView()
        case .ready(let image): Image(uiImage: image).resizable().scaledToFill()
        case .failed(_, let canRetry): Image(systemName: canRetry ? "arrow.clockwise" : "photo.badge.exclamationmark").font(.title2).foregroundStyle(Color.meta)
        }
    }
}

extension View {
    /// `ImageViewer` grows out of this view and goes back to it.
    func photoSource(_ id: String, in namespace: Namespace.ID) -> some View { modifier(PhotoSource(id: id, namespace: namespace)) }
}

private struct PhotoSource: ViewModifier {
    let id: String
    let namespace: Namespace.ID

    func body(content: Content) -> some View {
        if #available(iOS 18, *) { content.matchedTransitionSource(id: id, in: namespace) } else { content }
    }
}
