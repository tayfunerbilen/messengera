import EraCore
import SwiftUI

/// Claude works while the user is in the call: that their words arrived, and what is being done right now. Without it a silence looks as if nobody had listened.
struct CallWorkLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let scene: CallScene
    /// Over a picture that fills the screen: one short line.
    var isSmall = false

    var body: some View {
        let thread = model.store.thread(scene.session), isThere = scene.call != nil && scene.stage != .reconnecting
        let text = isThere ? CallWorkText(work: scene.work, status: thread.status, line: thread.line) : nil
        ZStack {
            if let text { row(text).transition(.opacity) }
        }
        .animation(Motion.settle(reduceMotion), value: text)
        .onChange(of: text?.title) { _, new in if let new, scene.work != nil { AccessibilityNotification.Announcement(new).post() } }
    }

    private func row(_ text: CallWorkText) -> some View {
        HStack(spacing: isSmall ? Space.s : Space.m) {
            Group {
                if text.isDone { Image(systemName: "checkmark.circle.fill").resizable().foregroundStyle(Color.presence) } else { WorkingRing(size: isSmall ? 14 : 20) }
            }
            .frame(width: isSmall ? 14 : 20, height: isSmall ? 14 : 20)
            if isSmall {
                Text(verbatim: text.step ?? text.title).font(.caption.weight(.medium)).lineLimit(1)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: text.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    if let step = text.step { Text(verbatim: step).font(.footnote).foregroundStyle(.white.opacity(0.8)).lineLimit(1).contentTransition(.opacity) }
                }
            }
        }
        .padding(.horizontal, isSmall ? Space.m : Space.l)
        .padding(.vertical, isSmall ? 5 : Space.m)
        .background(.black.opacity(isSmall ? 0.75 : 0), in: .capsule)
        .background(.white.opacity(isSmall ? 0.14 : 0.12), in: .rect(cornerRadius: isSmall ? 20 : Radius.card, style: .continuous))
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
        .allowsHitTesting(false)
    }
}

/// The words of the line. Nil: nothing goes on, or the user is the one who is waited for.
struct CallWorkText: Equatable {
    var title: String
    /// What is being done at this moment.
    var step: String?
    var isDone = false

    init?(work: CallWork.State?, status: ChatStatus, line: String?) {
        let now: String? = switch status.kind {
        case .writing: String(localized: "Writing the answer")
        case .working, .waitingForModel, .compacting: line.map(ChatStatus.withoutNow)
        default: nil
        }
        if work == .waiting || work == .working, case .waitingAtMac = status.kind, let line = status.line(now: .now) {
            title = line
            return
        }
        switch work {
        case .waiting:
            title = String(localized: "Got it. I'll start after this step.")
            step = now
        case .working:
            title = String(localized: "Working on what you asked for")
            step = now
        case .done:
            title = String(localized: "Done")
            isDone = true
        case .gone, nil:
            guard let now else { return nil }
            title = now
        }
    }
}
