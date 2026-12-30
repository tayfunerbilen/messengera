import EraCore
import SwiftUI

/// A video in the viewer: its still and a play button, then the moving picture.
struct VideoPage: View {
    @Environment(AppModel.self) private var model
    let video: Attachment
    /// With the buttons of the viewer.
    let showsControls: Bool
    let onPlay: () -> Void
    let onTap: () -> Void
    @State private var still: UIImage?

    var body: some View {
        let player = model.video, screen = player.current == video.id ? player.player : nil
        let failure = player.failed.flatMap { $0.id == video.id ? $0.why : nil }
        ZStack {
            Color.black
            if let still { Image(uiImage: still).resizable().scaledToFit() }
            if let screen { VideoScreen(player: screen) }
        }
        .contentShape(.rect)
        .onTapGesture(perform: onTap)
        .overlay {
            if let failure {
                VStack(spacing: Space.s) {
                    Text(verbatim: video.text(for: failure)).font(.subheadline)
                    if failure == .offline { Button("Yeniden dene", action: onPlay).font(.subheadline.weight(.semibold)).frame(minHeight: Hit.min) }
                }
                .padding(.horizontal, Space.xl).padding(.vertical, Space.l)
                .background(.black.opacity(0.65), in: .rect(cornerRadius: Radius.photo, style: .continuous))
            } else if screen == nil || showsControls {
                Button { if screen == nil { onPlay() } else { player.toggle() } } label: {
                    PlayMark(side: 68, isPlaying: screen != nil && player.isPlaying)
                        .opacity(player.isLoading(video.id) ? 0 : 1)
                        .overlay { if player.isLoading(video.id) { ProgressView().controlSize(.large).tint(.white) } }
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(screen != nil && player.isPlaying ? "Duraklat" : "Oynat")
                // A call has the sound for itself.
                .disabled(model.calls.call != nil)
                .opacity(model.calls.call != nil ? 0.4 : 1)
                .transition(.opacity)
            }
        }
        // Without it the video can be played nevertheless.
        .task { if let picture = video.picture { still = try? await model.images.image(picture, maxPixels: 1600) } }
        .accessibilityElement(children: .contain)
    }
}

/// How far the video has come. Outside of the pages, which would take the finger for themselves.
struct VideoProgress: View {
    @Environment(AppModel.self) private var model
    @State private var dragged: Double?

    var body: some View {
        let video = model.video, length = max(video.length, 0.1)
        TimelineView(.animation(minimumInterval: 1 / 10, paused: !video.isPlaying)) { _ in
            let at = min(max(dragged ?? video.seconds, 0), length)
            HStack(spacing: Space.l) {
                Text(verbatim: CallTime.clock(Int(at)))
                Slider(value: Binding { at } set: { new in dragged = new; Task { await video.seek(to: new) } }, in: 0...length) { Text("Konum") } onEditingChanged: { isEditing in
                    if isEditing { video.hold() } else { Task { await end() } }
                }
                .tint(.white)
                .accessibilityValue(Text(verbatim: "\(CallTime.clock(Int(at))) / \(CallTime.clock(PlayedTime.whole(length)))"))
                Text(verbatim: CallTime.clock(PlayedTime.whole(length)))
            }
            .font(.footnote.monospacedDigit())
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
    }

    private func end() async {
        if let dragged { await model.video.seek(to: dragged) }
        dragged = nil
        model.video.letGo()
    }
}
