import EraCore
import SwiftUI
import UIKit

/// Pulling a message to the right answers it. The bubble follows the finger, and the symbol behind it tells when it is far enough.
struct SwipeToReply: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let message: ChatMessage
    @State private var offset: CGFloat = 0
    @State private var seekAreas: [CGRect] = []
    static let far: CGFloat = 60, farthest: CGFloat = 72

    /// Follows the finger and becomes slower at the end.
    static func offset(for distance: CGFloat) -> CGFloat {
        let distance = max(0, distance)
        return distance < far ? distance : min(farthest, far + (distance - far) / 4)
    }

    func body(content: Content) -> some View {
        content
            .offset(x: offset)
            .background(alignment: .leading) { if offset > 0 { ReplySymbol(progress: min(1, offset / Self.far)) } }
            .contentShape(.rect)
            .modifier(RightPan(excluded: seekAreas, moved: moved, ended: ended))
            .coordinateSpace(.named(SeekArea.space))
            .onPreferenceChange(SeekArea.self) { [$seekAreas] in $seekAreas.wrappedValue = $0 }
            #if DEBUG
            .onAppear { if Demo.screen == "swipe" { offset = ["t6": 64, "t7": 40, "t8": 18][message.id] ?? 0 } }
            #endif
    }

    private func moved(_ distance: CGFloat) {
        let new = Self.offset(for: distance)
        if new >= Self.far, offset < Self.far { Haptic.light.play() }
        offset = new
    }

    private func ended(_ isCancelled: Bool) {
        if !isCancelled, offset >= Self.far { model.reply(to: message) }
        withAnimation(Motion.settle(reduceMotion)) { offset = 0 }
    }
}

private struct ReplySymbol: View {
    let progress: CGFloat

    var body: some View {
        Image(systemName: "arrowshape.turn.up.left.fill")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(progress < 1 ? Color.meta : .accentColor)
            .frame(width: 34, height: 34)
            .background(Color.card, in: .circle)
            .scaleEffect(0.4 + 0.6 * progress)
            .opacity(progress)
            .padding(.leading, Space.s)
            .accessibilityHidden(true)
    }
}

/// Begins only when the finger clearly moves to the right, so that the list scrolls as if it were not there.
private struct RightPan: ViewModifier {
    let excluded: [CGRect]
    let moved: (CGFloat) -> Void
    /// True: the system took the touch away.
    let ended: (Bool) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.gesture(RightPanGesture(excluded: excluded, moved: moved, ended: ended))
        } else {
            content.modifier(RightDrag(excluded: excluded, moved: moved, ended: ended))
        }
    }
}

@available(iOS 18, *)
private struct RightPanGesture: UIGestureRecognizerRepresentable {
    let excluded: [CGRect]
    let moved: (CGFloat) -> Void
    let ended: (Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> RightPanDelegate { RightPanDelegate { converter.localLocation } }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        context.coordinator.excluded = excluded
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) { context.coordinator.excluded = excluded }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        switch pan.state {
        case .changed: moved(pan.translation(in: pan.view).x)
        case .ended: ended(false)
        case .cancelled, .failed: ended(true)
        default: break
        }
    }
}

final class RightPanDelegate: NSObject, UIGestureRecognizerDelegate {
    var excluded: [CGRect] = []
    private let location: () -> CGPoint

    init(location: @escaping () -> CGPoint) { self.location = location }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let pan = gesture as? UIPanGestureRecognizer, !excluded.contains(where: { $0.contains(location()) }) else { return false }
        return Self.isMeant(pan.velocity(in: pan.view))
    }

    static func isMeant(_ direction: CGPoint) -> Bool { direction.x > 0 && direction.x > abs(direction.y) * 1.5 }
}

private struct RightDrag: ViewModifier {
    let excluded: [CGRect]
    let moved: (CGFloat) -> Void
    let ended: (Bool) -> Void
    /// Decided with the first movement.
    @State private var isMeant: Bool?
    @GestureState private var isActive = false

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(DragGesture(minimumDistance: 12)
                .updating($isActive) { _, isActive, _ in isActive = true }
                .onChanged { drag in
                    if isMeant == nil {
                        isMeant = !excluded.contains { $0.contains(drag.startLocation) } && RightPanDelegate.isMeant(CGPoint(x: drag.translation.width, y: drag.translation.height))
                    }
                    if isMeant == true { moved(drag.translation.width - 12) }
                }
                .onEnded { _ in if isMeant == true { ended(false) } })
            // Also when the system ends it without `onEnded`.
            .onChange(of: isActive) {
                guard !isActive else { return }
                if isMeant == true { ended(true) }
                isMeant = nil
            }
    }
}

/// From iOS 26 a page can be pushed back from anywhere, which would take the swipe away from the messages. The edge of the screen still does it.
struct BackFromEdgeOnly: UIViewRepresentable {
    func makeUIView(context: Context) -> Switch { Switch() }
    func updateUIView(_ view: Switch, context: Context) {}

    final class Switch: UIView {
        private weak var pages: UINavigationController?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard #available(iOS 26, *) else { return }
            if window == nil {
                pages?.interactiveContentPopGestureRecognizer?.isEnabled = true
            } else {
                pages = sequence(first: self as UIResponder, next: \.next).lazy.compactMap { $0 as? UINavigationController }.first
                pages?.interactiveContentPopGestureRecognizer?.isEnabled = false
            }
        }
    }
}
