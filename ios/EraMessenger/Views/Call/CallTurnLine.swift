import EraCore
import SwiftUI

/// Whose turn it is, in words. Beside a live picture there is no mascot that shows it, and whoever sees only the picture wonders whether anybody listens.
struct CallTurnLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let scene: CallScene
    /// Over a picture that fills the screen.
    var isSmall = false

    var body: some View {
        let text = CallTurnText(scene)
        ZStack {
            // Keeps its height, or the picture would jump with every turn.
            row(.listening).hidden()
            if let text {
                if text == .muted {
                    Button { model.calls.setMuted(false) } label: { row(text) }.buttonStyle(.plain).transition(.opacity)
                } else {
                    row(text).allowsHitTesting(false).transition(.opacity)
                }
            }
        }
        .animation(Motion.settle(reduceMotion), value: text)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func row(_ text: CallTurnText) -> some View {
        HStack(spacing: Space.s) {
            switch text {
            case .listening: LevelBars().accessibilityHidden(true)
            case .thinking: TypingDots().accessibilityHidden(true)
            case .speaking: Image(systemName: "waveform").accessibilityHidden(true)
            case .muted: Image(systemName: "mic.slash.fill").foregroundStyle(Color.danger).accessibilityHidden(true)
            }
            Text(verbatim: text.title).lineLimit(1).minimumScaleFactor(0.8)
        }
        .font((isSmall ? Font.caption : .subheadline).weight(.medium))
        .padding(.horizontal, isSmall ? Space.m : Space.l)
        .frame(minHeight: isSmall ? 26 : 36)
        .background(.black.opacity(isSmall ? 0.75 : 0), in: .capsule)
        .background(.white.opacity(text == .muted ? 0.22 : 0.12), in: .capsule)
        .contentShape(.capsule)
        .accessibilityElement(children: .combine)
    }
}

enum CallTurnText: Equatable {
    case listening, thinking, speaking
    /// Nothing is heard. What was said before still gets its answer, so that is shown first.
    case muted

    /// Nil: nobody's turn, or there is no connection, which stands elsewhere.
    init?(stage: CallStage, isMuted: Bool) {
        switch stage {
        case .talking(.thinking): self = .thinking
        case .talking(.speaking): self = .speaking
        case .talking(.listening): self = isMuted ? .muted : .listening
        case .talking(nil) where isMuted: self = .muted
        default: return nil
        }
    }

    init?(_ scene: CallScene) {
        guard let call = scene.call else { return nil }
        self.init(stage: scene.stage, isMuted: call.isMuted)
    }

    var title: String {
        switch self {
        case .listening: String(localized: "Listening to you")
        case .thinking: String(localized: "Claude is thinking")
        case .speaking: String(localized: "Claude is speaking")
        case .muted: String(localized: "Microphone off. Tap to talk.")
        }
    }
}
