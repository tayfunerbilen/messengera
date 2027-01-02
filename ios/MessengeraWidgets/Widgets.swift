import EraCore
import SwiftUI
import WidgetKit

@main
struct MessengeraWidgets: WidgetBundle {
    var body: some Widget {
        LimitWidget()
        OverviewWidget()
        ChatsWidget()
        WorkCardWidget()
    }
}

/// How much of a limit is left.
struct LimitWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "limit", intent: LimitIntent.self, provider: LimitProvider()) { e in
            LimitView(entry: e).widgetURL(WidgetLink.usage.url).containerBackground(Color("Card"), for: .widget)
        }
        .configurationDisplayName("Limit")
        .description("How much of your Claude limit is left.")
        .supportedFamilies([.systemSmall, .accessoryCircular])
    }
}

/// The limit, and beside it what waits and what is at work.
struct OverviewWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "overview", intent: LimitIntent.self, provider: LimitProvider()) { e in
            OverviewView(entry: e).widgetURL(WidgetLink.usage.url).containerBackground(Color("Card"), for: .widget)
        }
        .configurationDisplayName("Overview")
        .description("Your limit, the chats that wait for you and those at work.")
        .supportedFamilies([.systemMedium])
    }
}

/// On the lock screen only the numbers, because anybody can read it.
struct ChatsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "chats", provider: ChatsProvider()) { e in
            ChatsView(entry: e).containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("Chats")
        .description("How many chats are at work and how many wait for you.")
        .supportedFamilies([.accessoryRectangular])
    }
}

func words(_ key: String.LocalizationValue) -> String { String(localized: key, bundle: Language.current.texts) }

struct LimitView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry

    var body: some View {
        if family == .accessoryCircular { ring } else { LimitColumn(entry: entry) }
    }

    private var ring: some View {
        Gauge(value: Double(entry.left ?? 0), in: 0...100) { EmptyView() } currentValueLabel: {
            Text(verbatim: entry.left.map { "\($0)" } ?? "–").monospacedDigit()
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .widgetAccentable()
        .accessibilityLabel(Text(verbatim: entry.left.map { words("\($0)% left") } ?? "Messengera"))
    }
}

private struct LimitColumn: View {
    @Environment(\.widgetRenderingMode) private var mode
    let entry: Entry

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                StillMascot(size: 34)
                Spacer(minLength: 4)
                Text(verbatim: name).font(.caption).foregroundStyle(Color("Meta")).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let left = entry.left {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(verbatim: (Double(left) / 100).formatted(.percent.precision(.fractionLength(0)).locale(Language.formats))).font(.system(size: 34, weight: .bold)).monospacedDigit().minimumScaleFactor(0.7)
                        Text(verbatim: words("left")).font(.subheadline).foregroundStyle(Color("Meta"))
                    }
                    .lineLimit(1)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(mode == .fullColor ? AnyShapeStyle(Color("Hairline")) : AnyShapeStyle(.primary.opacity(0.25)))
                            if left > 0 { Capsule().fill(Color.accentColor).frame(width: max(5, g.size.width * Double(left) / 100)).widgetAccentable() }
                        }
                    }
                    .frame(height: 5)
                    .accessibilityHidden(true)
                    Text(verbatim: entry.resetsAt.map(resets) ?? words("Just reset")).font(.caption).foregroundStyle(Color("Meta")).lineLimit(1).minimumScaleFactor(0.8)
                }
                .accessibilityElement(children: .combine)
            } else {
                Text(verbatim: words("Open Messengera once to see your limit.")).font(.footnote).foregroundStyle(Color("Meta")).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var name: String {
        switch entry.limit?.id {
        case UsageLimit.session: words("5 hours")
        case UsageLimit.weekly: words("Weekly")
        default: ""
        }
    }

    private func resets(_ at: Millis) -> String {
        let isToday = Calendar.current.isDate(at.date, inSameDayAs: entry.date)
        let day = at.date.formatted(Date.FormatStyle(locale: Language.formats).weekday(.wide))
        let isSoon = at.date.timeIntervalSince(entry.date) < 12 * 3600
        guard isToday || isSoon else { return words("Resets \(day)") }
        return words("Resets at \(Language.current == .tr ? TurkishTime.at(at.date) : at.date.formatted(Date.FormatStyle(locale: Language.formats).hour().minute()))")
    }
}

struct OverviewView: View {
    let entry: Entry

    var body: some View {
        HStack(spacing: 20) {
            LimitColumn(entry: entry).frame(width: 126)
            let chats = entry.chats.prefix(3)
            if chats.isEmpty {
                Text(verbatim: words("Nothing at work")).font(.subheadline).foregroundStyle(Color("Meta")).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 11) {
                    ForEach(chats) { c in Link(destination: WidgetLink.chat(c.id).url) { ChatLine(chat: c) } }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: chats.count == 3 ? .center : .top)
            }
        }
    }
}

private struct ChatLine: View {
    let chat: Glance.Chat

    var body: some View {
        HStack(spacing: 10) {
            picture.clipShape(.circle).frame(width: 36, height: 36).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: chat.name).font(.subheadline.weight(.semibold)).foregroundStyle(Color(.label)).lineLimit(1).privacySensitive()
                if chat.isAsking {
                    Text(verbatim: words("Waiting for you")).font(.caption.weight(.medium)).foregroundStyle(Color("AccentText")).lineLimit(1).widgetAccentable()
                } else {
                    // It counts on by itself.
                    Text(chat.since.date, style: .timer).font(.caption.monospacedDigit()).foregroundStyle(Color("Meta")).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
    }

    @ViewBuilder private var picture: some View {
        let own = AppGroup.avatar(of: chat.id).flatMap { UIImage(contentsOfFile: $0.path) }
        let image = Image(uiImage: own ?? AvatarPicture.draw(chat.id, name: chat.name)).resizable()
        if #available(iOS 18, *) { image.widgetAccentedRenderingMode(.desaturated) } else { image }
    }
}

struct ChatsView: View {
    let entry: Entry

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: "Messengera").font(.headline).widgetAccentable()
            if entry.working > 0 { Text(verbatim: words("\(entry.working) chats at work")) }
            if entry.asking > 0 { Text(verbatim: words("\(entry.asking) questions for you")) }
            if entry.working + entry.asking == 0 { Text(verbatim: words("Nothing at work")) }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Nothing moves by itself in a widget.
struct StillMascot: View {
    @Environment(\.widgetRenderingMode) private var mode
    let size: CGFloat

    var body: some View {
        let side = size * MascotDrawing.canvas / MascotDrawing.body
        MascotDrawing(pose: .still(.idle), rings: [], isLarge: false, isCutOut: mode != .fullColor).frame(width: side, height: side).frame(width: size, height: size)
            .widgetAccentable().accessibilityHidden(true)
    }
}
