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
        HStack(alignment: isLarge ? .top : .center, spacing: Space.l) {
            Avatar(id: row.id, name: row.name, size: isLarge ? AvatarSize.call : AvatarSize.row, presence: row.isOnline ? .online : .offline)
            VStack(alignment: .leading, spacing: 3) {
                head {
                    Text(verbatim: row.name).font(.rowTitle).foregroundStyle(Color(.label)).lineLimit(isLarge ? 2 : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        Group {
                            if row.isPinned { Image(systemName: "pin.fill") }
                            if row.isMuted { Image(systemName: "bell.slash.fill") }
                        }
                        .font(.caption)
                        .foregroundStyle(Color.meta)
                        Text(verbatim: time).font(.rowText).foregroundStyle(row.isUnread ? Color.accentColor : .meta)
                    }
                }
                HStack(spacing: Space.m) {
                    PreviewLine(preview: row.preview).lineLimit(isLarge ? 2 : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if row.isUnread { UnreadBadge(count: row.unread) }
                }
                // As high as the badge: otherwise the name would jump when it goes.
                .frame(minHeight: 22)
            }
            // Large names would stop after one line.
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
    }

    private var time: String { When.short(row.at, now: model.today) }

    private var spoken: String {
        let isOnline = row.isOnline && model.link.problem == nil
        return [
            row.name, isOnline ? "çevrimiçi" : "çevrimdışı",
            row.unread > 0 ? "\(row.unread) okunmamış mesaj" : row.isMarkedUnread ? "okunmadı" : "",
            row.preview.spoken, time, row.isPinned ? "sabitlendi" : "", row.isMuted ? "sessizde" : "",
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
        .font(.rowText)
        .foregroundStyle(Color.meta)
    }

    @ViewBuilder private var text: some View {
        switch preview.kind {
        case .question: Text(verbatim: preview.text).foregroundStyle(Color(.label))
        case .typing: Text(verbatim: preview.text).foregroundStyle(Color.accentColor)
        case .missedCall: Text(verbatim: preview.text).foregroundStyle(Color.danger)
        case .draft: Text("\(Text("Taslak:").foregroundStyle(Color.accentColor)) \(preview.text)")
        default: Text(verbatim: preview.text)
        }
    }

    @ViewBuilder private var icon: some View {
        switch preview.kind {
        case .question: Image(systemName: "questionmark.circle.fill").foregroundStyle(Color.accentColor)
        case .own(let delivery): Ticks(delivery: delivery)
        case .failed: Ticks(delivery: .failed)
        case .voice: Image(systemName: "mic.fill")
        case .missedCall: Image(systemName: "phone.arrow.down.left.fill").foregroundStyle(Color.danger)
        case .call: Image(systemName: "phone.fill")
        case .message, .files, .typing, .draft: EmptyView()
        }
        if let symbol = preview.symbol { Image(systemName: symbol) }
    }
}

private extension ChatPreview {
    /// The signs before the text, in words.
    var spoken: String {
        switch kind {
        case .question: "soru: \(text)"
        case .draft: "taslak: \(text)"
        case .failed: "gönderilemedi: \(text)"
        case .voice: "sesli mesaj: \(text)"
        case .files(let word): text.localizedStandardContains(word) ? text : "\(word): \(text)"
        case .own: "Sen: \(text)"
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
