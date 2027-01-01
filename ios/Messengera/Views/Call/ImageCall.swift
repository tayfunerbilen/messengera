import EraCore
import SwiftUI

/// The pictures of a question, one per page.
struct CallPictures: View {
    let pictures: [Attachment]
    @Binding var current: String?
    let onTap: () -> Void

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(pictures) { a in
                    AttachmentImage(attachment: a, maxPixels: 2400, mode: .fit, isZoomable: true, onTap: onTap)
                        .containerRelativeFrame([.horizontal, .vertical])
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $current)
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .modifier(SharpEdges())
        .background(.black)
    }
}

/// iOS would blur the picture below the status bar.
struct SharpEdges: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) { content.scrollEdgeEffectHidden() } else { content }
    }
}

/// As in a video call: small name and time at the top, buttons at the bottom, both over the picture.
struct PictureControls: View {
    let scene: CallScene
    let insets: EdgeInsets
    let margin: CGFloat
    let picture: String?
    /// Where a live picture stands. It is not covered: it is an app, with its own buttons at the edges.
    @Binding var room: CGRect?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: Space.l) {
            VStack(spacing: Space.xs) {
                Text(verbatim: scene.name).font(.header).lineLimit(1)
                CallStatus(scene: scene, showsTurn: !scene.saysTurn).font(.subheadline)
                if let text = scene.note.text { Text(verbatim: text).font(.subheadline) }
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .multilineTextAlignment(.center)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .padding(.top, insets.top > 0 ? Space.s : Space.xl)
            .frame(maxWidth: .infinity)
            .background { shade(.top) }
            .allowsHitTesting(false)
            Color.clear.allowsHitTesting(false)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("call")) } action: { new in
                    withAnimation(room == nil ? nil : Motion.settle(reduceMotion)) { room = new }
                }
                // Over pictures that lie behind everything it is only a gap, and the question needs the height.
                .layoutPriority(scene.hasLive ? 0 : -1)
            VStack(spacing: Space.l) {
                if let card = scene.note.card, scene.note.pictureChoice(picture, of: scene.pictures) == nil {
                    CallDecision(card: card, session: scene.session, isOverPicture: true)
                }
                PictureChoice(note: scene.note, picture: picture, pictures: scene.pictures)
                PageDots(pictures: scene.pictures, current: picture)
                if scene.note.card == nil { CallWorkLine(scene: scene) }
                if scene.saysTurn { CallTurnLine(scene: scene).transition(.opacity) }
                CallControls(scene: scene, isOneRow: true, isOverPicture: true)
            }
            .padding(.bottom, insets.bottom > 0 ? Space.m : Space.xl)
            .background { shade(.bottom) }
        }
        .padding(.horizontal, margin)
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Keeps white text readable on a white picture.
    @ViewBuilder private func shade(_ edge: VerticalEdge) -> some View {
        if !scene.hasLive {
            LinearGradient(stops: [.init(color: .black.opacity(0.7), location: 0), .init(color: .black.opacity(0.55), location: 0.7), .init(color: .clear, location: 1)],
                           startPoint: edge == .top ? .top : .bottom, endPoint: edge == .top ? .bottom : .top)
                .padding(edge == .top ? .top : .bottom, -(edge == .top ? insets.top : insets.bottom))
                .padding(edge == .top ? .bottom : .top, -40)
                .padding(.horizontal, -1000)
                .allowsHitTesting(false)
        }
    }
}

/// Which picture it is, and how many there are.
struct PageDots: View {
    let pictures: [Attachment]
    let current: String?

    var body: some View {
        if pictures.count > 1 {
            HStack(spacing: Space.m) {
                ForEach(pictures) { Circle().frame(width: 7, height: 7).opacity($0.id == current ? 1 : 0.4) }
            }
            .animation(.fade, value: current)
            .accessibilityElement()
            .accessibilityLabel(Text("Photo \((pictures.firstIndex { $0.id == current } ?? 0) + 1) of \(pictures.count)"))
        }
    }
}
