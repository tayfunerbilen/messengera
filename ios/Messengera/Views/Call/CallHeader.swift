import EraCore
import SwiftUI

/// Time or state, name, and one sentence when something is wrong.
struct CallHeader: View {
    let scene: CallScene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var isSmall = false
    /// The large one had to make room.
    var hasFace = false

    var body: some View {
        VStack(spacing: Space.xs) {
            if hasFace { CallMascot(stage: scene.stage, size: MascotSize.small).padding(.bottom, Space.m).transition(reduceMotion ? .opacity : .scale(scale: 0.5).combined(with: .opacity)) }
            CallStatus(scene: scene, showsTurn: !scene.saysTurn).font(.callClock).foregroundStyle(.white.opacity(0.85))
            Text(verbatim: scene.name).font(isSmall ? .title.weight(.semibold) : .callName).lineLimit(2).minimumScaleFactor(0.6)
                // The name is large already, and the question needs the room.
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            if let text = scene.note.text { Text(verbatim: text).padding(.top, Space.s).dynamicTypeSize(...DynamicTypeSize.accessibility2) }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .allowsHitTesting(false)
    }
}

/// "connecting…", then the time. Beside it whose turn it is: bars that follow the user's voice, or dots while the other end thinks.
struct CallStatus: View {
    let stage: CallStage
    let connectedAt: Millis?
    let isMuted: Bool
    let showsTurn: Bool

    init(scene: CallScene, showsTurn: Bool = true) {
        self.showsTurn = showsTurn
        stage = scene.stage
        connectedAt = scene.call?.connectedAt
        isMuted = scene.call?.isMuted == true
    }

    /// Nil while the clock runs.
    static func text(_ stage: CallStage) -> String? {
        switch stage {
        case .connecting: String(localized: "connecting…")
        case .ringing: String(localized: "ringing…")
        case .talking: nil
        case .reconnecting: String(localized: "reconnecting…")
        case .ended(.over): String(localized: "call ended")
        case .ended(.broken): String(localized: "connection lost")
        case .ended(.busy): String(localized: "busy")
        case .ended(.unreachable): String(localized: "no answer")
        }
    }

    var body: some View {
        Group {
            if let text = Self.text(stage) {
                Text(verbatim: text).id(text)
            } else if let connectedAt {
                Text(connectedAt.date, style: .timer).monospacedDigit()
                    // Beside the time and not in a row with it, or the time would move with every turn.
                    .overlay(alignment: .trailing) { turn.fixedSize().padding(.leading, 10).frame(width: 0, alignment: .leading) }
            }
        }
        .transition(.opacity)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    @ViewBuilder private var turn: some View {
        if !showsTurn {
            EmptyView()
        } else if isMuted {
            Image(systemName: "mic.slash.fill").imageScale(.small).foregroundStyle(Color.danger).accessibilityLabel("Your microphone is off").transition(.opacity)
        } else if stage == .talking(.listening) {
            LevelBars().transition(.opacity)
        } else if stage == .talking(.thinking) {
            TypingDots().accessibilityElement().accessibilityLabel("Thinking").transition(.opacity)
        }
    }
}

struct LevelBars: View {
    @Environment(AppModel.self) private var model
    @ScaledMetric(relativeTo: .title3) private var unit = 1.0

    var body: some View {
        let levels = model.calls.meter.levels
        HStack(spacing: 2.5 * unit) {
            // Positions are fixed, only heights change.
            ForEach(levels.indices, id: \.self) { i in
                Capsule().frame(width: 3.5 * unit, height: (5 + 15 * CGFloat(levels[i])) * unit)
            }
        }
        .animation(.linear(duration: 0.06), value: levels)
        .accessibilityElement()
        .accessibilityLabel("Your turn")
    }
}
