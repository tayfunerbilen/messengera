import EraCore
import SwiftUI

/// What Claude did between two texts, step by step, as the Claude app shows it. It stays below the message it follows.
struct StepsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(ListPlace.self) private var place
    /// Whether the user likes to follow the work.
    @AppStorage("steps.isOpen") private var isOpenAtWork = true
    /// What the user did with this one. Nobody else closes what is open and being read.
    @State private var choice: Bool?
    @State private var wasOver: Bool
    @State private var showsAll = false
    let group: StepGroup
    let thread: ThreadModel
    /// So many stay in sight.
    static let few = 4

    init(group: StepGroup, thread: ThreadModel) {
        self.group = group
        self.thread = thread
        _wasOver = State(initialValue: group.until != nil)
    }

    private var steps: [ActivityStep] { group.steps }
    private var until: Millis? { group.until }
    private var isNewest: Bool { thread.newestGroup == group.id }
    private var isOpen: Bool { choice ?? (isNewest && !wasOver && isOpenAtWork) }
    private var title: String { thread.line ?? steps.last.map { [$0.text, $0.object].compactMap(\.self).joined(separator: " ") } ?? "" }

    var body: some View {
        let shown = showsAll ? steps : Array(steps.suffix(Self.few)), older = steps.count - shown.count
        VStack(alignment: .leading, spacing: Space.m) {
            Button {
                let new = !isOpen
                if until == nil { isOpenAtWork = new }
                withAnimation(Motion.settle(reduceMotion)) { choice = new }
            } label: { header }
                .buttonStyle(.plain)
                .accessibilityHint(isOpen ? "Hides the steps" : "Shows the steps")
            if isOpen {
                VStack(alignment: .leading, spacing: 0) {
                    if older > 0 {
                        Button { withAnimation(Motion.settle(reduceMotion)) { showsAll = true } } label: {
                            Text("\(older) earlier steps").font(.footnote.weight(.medium)).foregroundStyle(Color.accentText)
                                .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                                .padding(.horizontal, Space.l).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(shown) { step in
                        Button { choice = true; thread.shownStep = step } label: { StepRow(step: step) }
                            .buttonStyle(.plain)
                            .disabled(step.toolUse == nil)
                            .overlay(alignment: .top) { if older > 0 || step.id != shown.first?.id { Color.hairline.frame(height: 0.5) } }
                            .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
                    }
                }
                .background(Color.card)
                .clipShape(.rect(cornerRadius: 14, style: .continuous))
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(Motion.settle(reduceMotion), value: steps)
        // Newer steps follow. Whoever has scrolled up to read keeps what they see.
        .onChange(of: isNewest) { if !isNewest, choice == nil, !wasOver, !place.isFollowing { choice = isOpenAtWork } }
        #if DEBUG
        .onAppear {
            if Demo.screen == "state-steps-detail" { thread.shownStep = steps.first { $0.kind == .edit } }
            if Demo.screen == "state-steps-picture" { thread.shownStep = steps.first { $0.toolUse == Demo.stepPicture.toolUse } }
        }
        #endif
    }

    private var header: some View {
        HStack(spacing: Space.m) {
            if until == nil { WorkSpark() } else { Image(systemName: "checkmark.circle").font(.footnote).foregroundStyle(Color.meta).accessibilityHidden(true) }
            Text(verbatim: until == nil ? title : String(localized: "\(steps.count) steps")).font(.footnote.weight(.medium)).foregroundStyle(Color(.label)).lineLimit(1)
                .contentTransition(.opacity)
            if let until {
                Text(verbatim: Self.time(from: group.since.date, to: until.date)).font(.footnote.monospacedDigit()).foregroundStyle(Color.meta)
            } else {
                TimelineView(.periodic(from: group.since.date, by: 1)) { c in
                    Text(verbatim: Self.time(from: group.since.date, to: c.date)).font(.footnote.monospacedDigit()).foregroundStyle(Color.meta)
                }
                .fixedSize()
                .accessibilityHidden(true)
            }
            Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(Color.meta)
                .rotationEffect(.degrees(isOpen ? 0 : -90)).accessibilityHidden(true)
        }
        .padding(.horizontal, Space.s)
        .frame(minHeight: 32)
        .contentShape(.rect)
    }

    static func time(from: Date, to: Date) -> String {
        let all = max(0, Int(to.timeIntervalSince(from))), (h, m, s) = (all / 3600, all / 60 % 60, all % 60)
        let (hours, minutes, seconds) = (String(localized: "\(h) hr"), String(localized: "\(m) min"), String(localized: "\(s) sec"))
        return h > 0 ? "\(hours) \(minutes)" : m > 0 ? "\(minutes) \(seconds)" : seconds
    }
}

/// Claude is at work, but there is no step yet: it thinks. Looks like the title of the steps that will follow.
struct WorkLine: View {
    let text: String

    var body: some View {
        HStack(spacing: Space.m) {
            WorkSpark()
            Text(verbatim: text).font(.footnote.weight(.medium)).foregroundStyle(Color(.label)).lineLimit(2)
        }
        .padding(.horizontal, Space.s)
        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct StepRow: View {
    @Environment(AppModel.self) private var model
    let step: ActivityStep

    var body: some View {
        HStack(spacing: Space.m) {
            Image(systemName: symbol).font(.footnote).foregroundStyle(step.isDone ? Color.meta : .accentText).frame(width: 20).accessibilityHidden(true)
            words.font(.footnote).lineLimit(2)
            Spacer(minLength: 0)
            if step.kind == .read, let small = model.preview(step.toolUse) {
                Image(uiImage: small).resizable().scaledToFill().frame(width: 36, height: 36).clipShape(.rect(cornerRadius: 8, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.hairline, lineWidth: 0.5) }
                    .accessibilityHidden(true)
            }
            if step.toolUse != nil { Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(Color.meta).accessibilityHidden(true) }
        }
        .padding(.horizontal, Space.l).padding(.vertical, Space.m)
        .frame(minHeight: 38)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var words: Text {
        let text = Text(verbatim: step.text).foregroundStyle(step.isDone || step.object != nil ? Color.meta : Color(.label))
        guard let object = step.object else { return text }
        return Text("\(text)  \(Text(verbatim: object).foregroundStyle(Color(.label)))")
    }

    private var symbol: String {
        switch step.kind {
        case .read: "doc.text"
        case .edit: "pencil"
        case .run: "terminal"
        case .search: "magnifyingglass"
        case .web: "globe"
        case .agent: "person.2"
        case .plan: "checklist"
        case .other: "puzzlepiece.extension"
        }
    }
}

/// Four dots that light up one after the other around a small square.
private struct WorkSpark: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                dots { _ in 1 }
            } else {
                KeyframeAnimator(initialValue: 0.0, repeating: true) { time in
                    dots { i in 0.25 + 0.75 * max(0, cos((time - Double(i) / 4) * 2 * .pi)) }
                } keyframes: { _ in
                    KeyframeTrack { LinearKeyframe(1, duration: 1.2) }
                }
            }
        }
        .foregroundStyle(Color.swipeOrange)
        .frame(width: 14, height: 14)
        .accessibilityHidden(true)
    }

    private func dots(_ light: @escaping (Int) -> Double) -> some View {
        ZStack {
            ForEach(0..<4, id: \.self) { i in
                let corner = [(-1.0, -1.0), (1.0, -1.0), (1.0, 1.0), (-1.0, 1.0)][i]
                Circle().frame(width: 5, height: 5).opacity(light(i)).scaleEffect(0.75 + 0.25 * light(i)).offset(x: corner.0 * 4, y: corner.1 * 4)
            }
        }
    }
}
