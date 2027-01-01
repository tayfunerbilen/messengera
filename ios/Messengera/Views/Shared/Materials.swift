import SwiftUI

extension View {
    /// Header, field, plus, microphone, down button, buttons of the call screen: glass, or a card before iOS 26.
    func floating<S: Shape>(in shape: S) -> some View { modifier(Floating(shape: shape)) }

    /// The same over photographs. Give the content a white colour.
    func floatingOverPhoto<S: Shape>(in shape: S) -> some View { modifier(FloatingOverPhoto(shape: shape)) }
}

/// Glass elements next to each other are drawn together, otherwise each one would mirror its neighbour.
struct FloatingGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        if #available(iOS 26, *) { GlassEffectContainer(spacing: Space.m) { content } } else { content }
    }
}

private struct Floating<S: Shape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.displayScale) private var scale
    let shape: S

    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background { card }
        } else if #available(iOS 26, *) {
            // Clear glass over a photo leaves nothing to read the text against.
            content.glassEffect(.regular.tint(Color.card.opacity(0.75)).interactive(), in: shape)
        } else {
            content.background { card.shadow(color: .black.opacity(0.08), radius: 6, y: 1) }
        }
    }

    private var card: some View { shape.fill(Color.card).overlay { shape.stroke(Color.hairline, lineWidth: 1 / scale) } }
}

private struct FloatingOverPhoto<S: Shape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: S

    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(.black.opacity(0.7), in: shape)
        } else if #available(iOS 26, *) {
            content.background(.black.opacity(0.45), in: shape).glassEffect(.clear.interactive(), in: shape)
        } else {
            content.background { shape.fill(.ultraThinMaterial).environment(\.colorScheme, .dark) }
        }
    }
}
