import SwiftUI

/// The session is at work. Looks like a bubble in which something is being written.
struct TypingBubble: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TypingDots()
            .foregroundStyle(Color.meta)
            .frame(width: 60, height: 38)
            .bubbleSurface(isOwn: false)
            .accessibilityElement()
            .accessibilityLabel("yazıyor")
            .transition(reduceMotion ? .opacity : .scale(scale: 0.5, anchor: .bottomLeading).combined(with: .opacity))
    }
}

/// Three dots that rise one after the other, in the colour of whoever shows them.
struct TypingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            dots { _ in 0.5 }
        } else {
            KeyframeAnimator(initialValue: 0.0, repeating: true) { time in
                dots { Self.height(of: $0, at: time) }
            } keyframes: { _ in
                KeyframeTrack { LinearKeyframe(1.2, duration: 1.2) }
            }
        }
    }

    /// From 0 to 1 and back within 0.6 s, each dot 0.2 s after the one before it.
    private static func height(of dot: Int, at time: Double) -> Double {
        let t = (time - Double(dot) * 0.2) / 0.6
        return t > 0 && t < 1 ? (1 - cos(2 * .pi * t)) / 2 : 0
    }

    private func dots(_ height: @escaping (Int) -> Double) -> some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { i in
                Circle().frame(width: 7, height: 7)
                    .opacity(0.4 + 0.6 * height(i))
                    .offset(y: reduceMotion ? 0 : -3 * height(i))
            }
        }
    }
}
