import EraCore
import SwiftUI

/// Named colours and not `.primary` or `.secondary`: in the selected row of a wide window these turn white, on a light background.
struct ChatRowView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let row: ChatRow

    var body: some View {
        let isLarge = typeSize.isAccessibilitySize
        let head = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xs)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Space.m))
        HStack(alignment: .top, spacing: Space.l) {
            Avatar(id: row.id, name: row.name, size: isLarge ? AvatarSize.call : AvatarSize.row, presence: row.presence, isAsking: row.preview.kind == .question)
                .padding(.top, isLarge ? 0 : 3)
            VStack(alignment: .leading, spacing: Space.xs) {
                head {
                    Text(verbatim: row.name).font(.rowTitle).foregroundStyle(Color(.label)).lineLimit(isLarge ? 2 : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: time).font(.rowText).foregroundStyle(row.isUnread ? Color.accentText : .meta)
                }
                HStack(alignment: .top, spacing: Space.m) {
                    VStack(alignment: .leading, spacing: 0) {
                        // Every row is as high as the others: two lines, or one and what goes on there.
                        PreviewLine(preview: row.preview).lineLimit(row.word == nil ? 2 : 1, reservesSpace: true)
                        if let word = row.word { Text(verbatim: word).foregroundStyle(Color.accentText).lineLimit(1) }
                    }
                    .font(.rowText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    marks
                }
            }
            // Large names would stop after one line.
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
    }

    private var marks: some View {
        HStack(spacing: 6) {
            Group {
                if row.isMuted { Image(systemName: "bell.slash") }
                if row.isPinned { Image(systemName: "pin") }
            }
            .font(.footnote)
            .foregroundStyle(Color.meta)
            if row.isUnread { UnreadBadge(count: row.unread) }
        }
        // As high as the badge: otherwise the signs would jump when it goes.
        .frame(minHeight: 22)
        .padding(.top, 1)
    }

    private var time: String { When.short(row.at, now: model.today) }

    private var spoken: String {
        [
            row.name, row.status,
            row.unread > 0 ? String(localized: "\(row.unread) unread messages") : row.isMarkedUnread ? String(localized: "unread") : "",
            row.preview.kind == .typing ? "" : row.preview.spoken, time, row.isPinned ? String(localized: "pinned") : "", row.isMuted ? String(localized: "muted") : "",
        ].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

private struct PreviewLine: View {
    let preview: ChatPreview

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            icon.imageScale(.small)
            text
        }
        .foregroundStyle(Color.meta)
    }

    @ViewBuilder private var text: some View {
        switch preview.kind {
        case .question: Text(verbatim: preview.text).foregroundStyle(Color(.label))
        case .typing: Text(verbatim: preview.text).foregroundStyle(Color.accentText)
        case .missedCall: Text(verbatim: preview.text).foregroundStyle(Color.danger)
        case .draft: Text("\(Text("Draft:").foregroundStyle(Color.accentText)) \(preview.text)")
        default: Text(verbatim: preview.text)
        }
    }

    @ViewBuilder private var icon: some View {
        switch preview.kind {
        case .own(let tick): if let tick { Ticks(tick: tick) }
        case .failed: Ticks(tick: .failed)
        case .voice: Image(systemName: "mic")
        case .missedCall: Image(systemName: "phone.arrow.down.left").foregroundStyle(Color.danger)
        case .call: Image(systemName: "phone")
        // The avatar has the sign of a question.
        case .question, .message, .files, .typing, .draft: EmptyView()
        }
        if let symbol = preview.symbol { Image(systemName: symbol) }
    }
}

private extension ChatPreview {
    /// The signs before the text, in words.
    var spoken: String {
        switch kind {
        case .question: String(localized: "question: \(text)")
        case .draft: String(localized: "draft: \(text)")
        case .failed: String(localized: "not sent: \(text)")
        case .voice: String(localized: "voice message: \(text)")
        case .files(let word): text.localizedStandardContains(word) ? text : "\(word): \(text)"
        case .own(let tick): [String(localized: "You: \(text)"), tick?.spoken].compactMap(\.self).joined(separator: ", ")
        case .message, .typing, .missedCall, .call: text
        }
    }
}

/// A message that the search has found.
struct SearchHitView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let hit: SearchHit
    let query: String

    var body: some View {
        let isLarge = typeSize.isAccessibilitySize
        let head = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xs)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Space.m))
        VStack(alignment: .leading, spacing: 3) {
            head {
                Text(verbatim: hit.name).font(.rowTitle).foregroundStyle(Color(.label)).lineLimit(isLarge ? 2 : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: When.short(hit.at, now: model.today)).font(.rowText).foregroundStyle(Color.meta)
            }
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                if let symbol = hit.symbol { Image(systemName: symbol).imageScale(.small).accessibilityHidden(true) }
                Text(marked).lineLimit(isLarge ? 2 : 1)
            }
            .font(.rowText).foregroundStyle(Color.meta)
        }
        .accessibilityElement(children: .combine)
    }

    private var marked: AttributedString {
        var text = AttributedString(hit.text)
        if let match = hit.text.match(query), let range = Range(match, in: text) {
            text[range].font = .rowText.weight(.semibold)
            text[range].foregroundColor = Color(.label)
        }
        return text
    }
}
