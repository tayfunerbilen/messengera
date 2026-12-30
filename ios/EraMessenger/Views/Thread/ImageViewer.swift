import EraCore
import SwiftUI

/// Full screen, one picture or video per page: pinch or double tap to zoom, one tap for the picture alone, pull down to close.
struct ImageViewer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOver
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The chat it was opened from.
    let session: String
    let zoom: Namespace.ID
    /// As the chat has them now.
    let latest: [Attachment]
    /// Those of the moment it opened, and the page is a place among them: a photo gets another id once it is sent.
    @State private var photos: [Attachment]
    @State private var current: Int?
    @State private var showsControls = true
    @State private var isOpen = false
    /// What the current photo came with.
    @State private var origin: PhotoOrigin?
    @State private var shareButton = CGRect.zero
    /// The place of the one that has just been saved.
    @State private var saved: Int?

    init(photos: [Attachment], start: String, session: String, zoom: Namespace.ID) {
        self.session = session
        self.zoom = zoom
        latest = photos
        _photos = State(initialValue: photos)
        _current = State(initialValue: photos.firstIndex { $0.id == start } ?? 0)
    }

    var body: some View {
        // Not a TabView: that one moves the page to the side on a folded iPhone Duo.
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(photos.indices, id: \.self) { i in
                    // One view for each place, whatever is in it: with the choice of `page` itself here it opened at the first photo instead of the second.
                    ZStack { page(i) }
                        .containerRelativeFrame([.horizontal, .vertical])
                        .accessibilityLabel(Text(verbatim: photos.spoken(i)))
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $current)
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .modifier(SharpEdges())
        .ignoresSafeArea()
        .background { Color.black.ignoresSafeArea() }
        // VoiceOver could not find hidden buttons again.
        .overlay(alignment: .top) { if isShown { top.transition(.opacity) } }
        .overlay(alignment: .bottom) { if isShown { bottom.transition(.opacity) } }
        .foregroundStyle(.white)
        .statusBarHidden(!isShown)
        .persistentSystemOverlays(isShown ? .automatic : .hidden)
        .environment(\.colorScheme, .dark)
        // Not from the start: the chat behind it would turn dark for a moment while the photo grows (iOS 26 and 27).
        .preferredColorScheme(isOpen ? .dark : nil)
        .onAppear {
            isOpen = true
            model.isViewerOpen = true
            if let photo, photo.kind == .video { play(photo) }
        }
        .onDisappear {
            model.video.stop()
            model.isViewerOpen = false
        }
        .onChange(of: current) { if model.video.current != photo?.id { model.video.stop() } }
        // Out of the way while it plays, and back when it stands still.
        .onChange(of: model.video.isPlaying) { if !model.video.isPlaying { withAnimation(.fade) { showsControls = true } } }
        .task(id: [model.video.isPlaying, showsControls]) {
            guard model.video.isPlaying, showsControls else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { withAnimation(.fade) { showsControls = false } }
        }
        .modifier(ZoomBack(id: photo?.id ?? "", namespace: zoom))
        .task(id: current) {
            saved = nil
            guard let photo else { return }
            if let new = model.store.state.origin(ofPhoto: photo.id, in: session) { origin = new }
        }
        // More or fewer of them would move the page.
        .onChange(of: latest) { if latest.count == photos.count { photos = latest } }
    }

    @ViewBuilder private func page(_ i: Int) -> some View {
        if photos[i].kind == .video {
            VideoPage(video: photos[i], showsControls: isShown, onPlay: { play(photos[i]) }, onTap: toggleControls)
        } else {
            AttachmentImage(attachment: photos[i], maxPixels: 3000, mode: .fit, isZoomable: true, onTap: toggleControls)
        }
    }

    private func toggleControls() { withAnimation(.fade) { showsControls.toggle() } }

    private func play(_ video: Attachment) { model.video.start(video.id) { [images = model.images] in try await images.file(video) } }

    private var photo: Attachment? { current.flatMap { photos.indices.contains($0) ? photos[$0] : nil } }

    private var isShown: Bool { showsControls || isVoiceOver }

    private var top: some View {
        HStack(spacing: Space.m) {
            Button { dismiss() } label: { ViewerSymbol(name: "xmark") }
                .accessibilityLabel("Kapat")
                .keyboardShortcut(.cancelAction)
            VStack(alignment: .leading, spacing: 0) {
                if let origin {
                    Text(verbatim: model.store.thread(session).name).font(.header).lineLimit(1)
                    Text(verbatim: "\(When.day(origin.at.date)) \(When.time(origin.at))").font(.headerStatus).monospacedDigit()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            Button { Task { await save() } } label: { ViewerSymbol(name: saved == current ? "checkmark" : "square.and.arrow.down") }
                .accessibilityLabel(saved == current ? "Fotoğraflar'a kaydedildi" : "Fotoğraflar'a kaydet")
                .disabled(saved == current)
            // Fetches it itself, and says why when that does not work.
            Button { if let photo { Task { await Handover.share([photo], from: model.images, button: shareButton) } } } label: { ViewerSymbol(name: "square.and.arrow.up") }
                .accessibilityLabel("Paylaş")
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { shareButton = $0 }
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal, Space.xl).padding(.vertical, Space.m)
        .background { ViewerShade(edge: .top) }
    }

    private func save() async {
        let place = current
        if let photo, await Handover.saveToPhotos([photo], from: model.images), place == current { saved = place }
    }

    @ViewBuilder private var bottom: some View {
        let caption = origin?.caption ?? "", isMoving = model.video.player != nil
        if isMoving || !caption.isEmpty {
            VStack(spacing: Space.l) {
                if !caption.isEmpty {
                    Text(verbatim: caption)
                        .font(.subheadline).lineLimit(typeSize.isAccessibilitySize ? 8 : 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if isMoving { VideoProgress() }
            }
            .padding(.horizontal, Space.xl).padding(.top, Space.xxl).padding(.bottom, Space.l)
            .background { ViewerShade(edge: .bottom) }
            .allowsHitTesting(isMoving)
        }
    }
}

/// The message or the question that brought a photo.
struct PhotoOrigin: Equatable {
    let at: Millis
    var caption = ""
}

extension ChatState {
    func origin(ofPhoto id: String, in session: String) -> PhotoOrigin? {
        if let m = messages[session]?.first(where: { $0.attachments.contains { $0.id == id } }) {
            return PhotoOrigin(at: m.createdAt, caption: (m.author == .user ? m.text : AgentText.plain(m.text)).trimmed)
        }
        return requests.values.first { $0.sessionId == session && $0.attachments.contains { $0.id == id } }.map { PhotoOrigin(at: $0.createdAt) }
    }
}

private struct ViewerSymbol: View {
    let name: String

    var body: some View {
        Image(systemName: name)
            .font(.body.weight(.semibold))
            .frame(width: Hit.min, height: Hit.min)
            .floatingOverPhoto(in: .circle)
            .contentShape(.circle)
    }
}

/// Keeps white words readable on a white photo.
private struct ViewerShade: View {
    let edge: VerticalEdge

    var body: some View {
        LinearGradient(stops: [.init(color: .black.opacity(0.65), location: 0), .init(color: .black.opacity(0.5), location: 0.8), .init(color: .clear, location: 1)], startPoint: edge == .top ? .top : .bottom, endPoint: edge == .top ? .bottom : .top)
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}

/// Grows out of the thumbnail and goes back to it; also brings the pull to close.
private struct ZoomBack: ViewModifier {
    /// Not optional: that would be another key than the thumbnail has.
    let id: String
    let namespace: Namespace.ID

    func body(content: Content) -> some View {
        if #available(iOS 18, *) { content.navigationTransition(.zoom(sourceID: id, in: namespace)) } else { content.modifier(PullToClose()) }
    }
}

/// iOS 17 has no zoom transition. A picture that is zoomed in takes the finger for itself.
private struct PullToClose: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var distance: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .offset(y: distance)
            .animation(Motion.settle(reduceMotion), value: distance == 0)
            .gesture(DragGesture(minimumDistance: 20)
                .updating($distance) { g, distance, _ in if g.translation.height > abs(g.translation.width) { distance = g.translation.height } }
                .onEnded { if $0.translation.height > max(120, abs($0.translation.width)) { dismiss() } })
    }
}
