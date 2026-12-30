import EraCore
import SwiftUI

/// A photo or the still of a video that fills its frame. A tap opens it, or loads it again when that did not work. Give it a frame and an accessibility label.
struct PhotoTile: View {
    @Environment(AppModel.self) private var model
    let photo: Attachment
    /// The number the user says aloud.
    var number: Int?
    /// Of the play mark on a video; nil in small tiles, where its length tells enough.
    var mark: CGFloat? = 52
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
                .overlay { if isVideo, let mark { PlayMark(side: mark) } }
                .overlay(alignment: .bottomLeading) { if isVideo { VideoLength(video: photo).padding(mark == nil ? Space.s : Space.m) } }
                .overlay(alignment: .bottomTrailing) { if let number { NumberBadge(number: number).padding(6) } }
        }
        .buttonStyle(.plain)
        .task(id: attempt) {
            // Coming back to the screen starts this again.
            if case .ready = phase { return }
            phase = .loading
            if let new = await AttachmentImage.load(photo, maxPixels: 900, from: model.images) { withAnimation(.fade) { phase = new } }
            // Ready when it is played, and kept after the relay has deleted it.
            if photo.kind == .video { await model.images.prefetch([photo.id]) }
        }
        .accessibilityAddTraits(.isImage)
        .accessibilityValue(Text(verbatim: { if case .failed(let text, _) = phase { text } else { "" } }()))
    }

    private var isVideo: Bool { if case .ready = phase { photo.kind == .video } else { false } }

    @ViewBuilder private var content: some View {
        switch phase {
        case .loading: ProgressView()
        case .ready(nil): Color.black
        case .ready(let image?): Image(uiImage: image).resizable().scaledToFill()
        case .failed(_, let canRetry): Image(systemName: canRetry ? "arrow.clockwise" : photo.kind == .video ? "video.slash" : "photo.badge.exclamationmark").font(.title2).foregroundStyle(Color.meta)
        }
    }
}

/// Tells a video from a photo, and starts it in the viewer.
struct PlayMark: View {
    let side: CGFloat
    var isPlaying = false

    var body: some View {
        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
            .contentTransition(.symbolEffect(.replace))
            .font(.system(size: side * 0.42, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: side, height: side)
            .background(.black.opacity(0.5), in: .circle)
            .accessibilityHidden(true)
    }
}

private struct VideoLength: View {
    let video: Attachment

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "video.fill").imageScale(.small)
            if video.durationMs != nil { Text(verbatim: CallTime.clock(PlayedTime.whole(video.seconds))) }
        }
        .font(.footer)
        .overPhoto()
    }
}

extension View {
    /// White on a shade of its own. Two of them stand side by side on a tall video, so they do not grow without end.
    func overPhoto() -> some View {
        dynamicTypeSize(...DynamicTypeSize.accessibility1).foregroundStyle(.white).padding(.horizontal, Space.m).padding(.vertical, 3).background(.black.opacity(0.5), in: .capsule)
    }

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
