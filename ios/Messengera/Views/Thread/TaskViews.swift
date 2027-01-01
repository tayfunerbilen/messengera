import EraCore
import SwiftUI

/// Something that goes on in the background, told as simply as it can be: what it is, how long it takes, and who is at it.
/// Everything that is over or only for the curious stands folded below.
struct TaskContent: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let detail: StepDetail

    var body: some View {
        let helpers = detail.parts.lazy.compactMap(\.rows).first { $0.contains { $0.state != nil } }
        VStack(spacing: Space.xxl) {
            TaskHead(title: title, detail: detail)
            if let helpers { workflow(helpers) } else { single }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func workflow(_ rows: [StepDetail.Row]) -> some View {
        let atWork = rows.filter { $0.state == .running }
        if !atWork.isEmpty { TaskCard { HelperRows(rows: atWork) } }
        let over = [StepDetail.State.done, .failed, .stopped].map { state in (state, rows.filter { $0.state == state }) }.filter { !$0.1.isEmpty }
        TaskCard {
            ForEach(over, id: \.0) { state, some in
                Fold(title: state.counted(some.count), isOpen: atWork.isEmpty, isFirst: state == over.first?.0) { HelperRows(rows: some) }
            }
        }
        .animation(Motion.settle(reduceMotion), value: rows.map(\.state))
    }

    /// A command or one helper.
    @ViewBuilder private var single: some View {
        let words = detail.parts.first { $0.rows == nil && MarkdownBlock.isMarkdown($0.language) && $0 != detail.parts.last }
        if let words { TaskWords(text: words.text).frame(maxWidth: .infinity, alignment: .leading) }
        if let first = detail.parts.first {
            if let rows = first.rows { StepTimeline(rows: rows, isRunning: detail.state == .running) } else { StepPart(part: .init(title: "", text: first.text, language: first.language), file: "") }
        }
        if let last = detail.parts.last, detail.parts.count > 1 {
            TaskCard {
                Fold(title: Text(verbatim: last.title), isOpen: false, isFirst: true) {
                    Group {
                        if MarkdownBlock.isMarkdown(last.language) { TaskWords(text: last.text) }
                        else { Text(CodeText.styled(last.text, CodeText.language(last.language) ?? .plain, limit: 20_000)).font(.command).textSelection(.enabled) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding([.horizontal, .bottom], Space.l)
                }
            }
        }
    }
}

private struct TaskHead: View {
    @Environment(\.verticalSizeClass) private var height
    let title: String
    let detail: StepDetail

    var body: some View {
        VStack(spacing: Space.l) {
            Mascot(mood: mood, size: height == .compact ? MascotSize.small : MascotSize.empty)
            VStack(spacing: Space.s) {
                Text(verbatim: title).font(.title3.bold()).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                HStack(spacing: Space.s) {
                    Text(state)
                    if let since = detail.since, detail.state == .running || detail.until != nil {
                        Text(verbatim: "·").accessibilityHidden(true)
                        TaskTime(since: since, until: detail.until)
                    }
                }
                .font(.subheadline.monospacedDigit()).foregroundStyle(Color.meta)
            }
        }
        .padding(.top, Space.m)
        .frame(maxWidth: .infinity)
    }

    private var mood: MascotMood {
        switch detail.state {
        case .running: .working
        case .done: .happy
        case .failed: .sad
        case .stopped, nil: .idle
        }
    }

    private var state: LocalizedStringKey {
        switch detail.state {
        case .running: "Running"
        case .failed: "Failed"
        case .done: "Done"
        case .stopped: "Cut off"
        case nil: "No longer running"
        }
    }
}

private struct TaskCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .frame(maxWidth: .infinity)
            .background(Color.card)
            .clipShape(.rect(cornerRadius: 14, style: .continuous))
    }
}

private struct Fold<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var choice: Bool?
    let title: Text
    /// Until the user has touched it.
    let isOpen: Bool
    let isFirst: Bool
    @ViewBuilder let content: Content

    var body: some View {
        let isOpen = choice ?? isOpen
        VStack(spacing: 0) {
            Button { withAnimation(Motion.settle(reduceMotion)) { choice = !isOpen } } label: {
                HStack {
                    title.font(.subheadline).foregroundStyle(Color.meta).contentTransition(.numericText())
                    Spacer(minLength: Space.m)
                    Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(Color.meta).rotationEffect(.degrees(isOpen ? 180 : 0)).accessibilityHidden(true)
                }
                .padding(.horizontal, Space.l)
                .frame(minHeight: 48)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .overlay(alignment: .top) { if !isFirst { Color.hairline.frame(height: 0.5).padding(.leading, Space.l) } }
            if isOpen { content.transition(.opacity) }
        }
    }
}

/// A tap opens what one has done.
private struct HelperRows: View {
    let rows: [StepDetail.Row]

    var body: some View {
        ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
            NavigationLink(value: ActivityStep(id: 0, kind: .agent, text: row.text, isDone: false, toolUse: row.id)) {
                HStack(spacing: Space.m) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: row.text).font(.body).foregroundStyle(Color(.label)).lineLimit(2)
                        if let now = row.now { Text(verbatim: now).font(.footnote).foregroundStyle(Color.meta).lineLimit(1).contentTransition(.opacity) }
                    }
                    Spacer(minLength: 0)
                    if let since = row.since { TaskTime(since: since, until: row.until).font(.footnote.monospacedDigit()).foregroundStyle(Color.meta) }
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(Color.meta).accessibilityHidden(true)
                }
                .padding(.horizontal, Space.l).padding(.vertical, Space.m)
                .frame(minHeight: row.now == nil ? 48 : 64)
                .contentShape(.rect)
                .accessibilityElement(children: .combine)
            }
            .buttonStyle(.plain)
            .disabled(row.id == nil)
            .overlay(alignment: .top) { if i > 0 { Color.hairline.frame(height: 0.5).padding(.leading, Space.l) } }
        }
    }
}

/// What a helper has done, the newest first.
private struct StepTimeline: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsAll = false
    private static let few = 5
    let rows: [StepDetail.Row]
    let isRunning: Bool

    var body: some View {
        let all = Array(rows.enumerated().reversed()), shown = showsAll ? all : Array(all.prefix(Self.few))
        TaskCard {
            ForEach(shown, id: \.offset) { i, row in
                let isNow = isRunning && i == rows.count - 1
                HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                    words(row, isNow).font(.subheadline).lineLimit(2)
                    Spacer(minLength: 0)
                    if let since = row.since { Text(since.date, format: .dateTime.hour().minute()).font(.footnote.monospacedDigit()).foregroundStyle(Color.meta) }
                }
                .padding(.horizontal, Space.l).padding(.vertical, Space.m)
                .frame(minHeight: 44)
                .accessibilityElement(children: .combine)
            }
            if all.count > shown.count {
                Button { withAnimation(Motion.settle(reduceMotion)) { showsAll = true } } label: {
                    Text("\(all.count - shown.count) earlier steps").font(.subheadline).foregroundStyle(Color.accentText)
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                        .padding(.horizontal, Space.l).contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func words(_ row: StepDetail.Row, _ isNow: Bool) -> Text {
        Text(verbatim: [row.text, row.object].compactMap(\.self).joined(separator: " ")).foregroundStyle(isNow ? Color(.label) : Color.meta)
    }
}

/// Words of Claude, or to it.
private struct TaskWords: View {
    @State private var blocks: [MarkdownBlock]?
    let text: String

    var body: some View {
        Group {
            if let blocks { MarkdownText(blocks: blocks) } else { Text(verbatim: text).font(.body) }
        }
        .task(id: text) { blocks = await MarkdownBlock.read(text) }
    }
}

/// What goes on counts on.
private struct TaskTime: View {
    let since: Millis
    let until: Millis?

    var body: some View {
        Group {
            if let until { Text(verbatim: StepsView.time(from: since.date, to: until.date, isExact: false)) }
            else { TimelineView(.periodic(from: since.date, by: 1)) { c in Text(verbatim: StepsView.time(from: since.date, to: c.date)) } }
        }
        .fixedSize()
    }
}

private extension StepDetail.State {
    func counted(_ count: Int) -> Text {
        switch self {
        case .failed: Text("\(count) failed")
        case .done: Text("\(count) done")
        case .stopped, .running: Text("\(count) cut off")
        }
    }
}
