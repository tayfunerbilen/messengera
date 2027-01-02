import ActivityKit
import EraCore
import SwiftUI
import WidgetKit

/// While Claude works for long. The Mac begins and ends it.
struct WorkCardWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WorkAttributes.self) { c in
            let s = CardShown(c)
            HStack(spacing: 14) {
                StillMascot(size: 42)
                CardWords(shown: s)
                Spacer(minLength: 8)
                CardTime(shown: s, width: 92).font(.title2.weight(.medium))
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .environment(\.colorScheme, .dark)
            .activityBackgroundTint(CardShown.ground)
            .activitySystemActionForegroundColor(.white)
            .widgetURL(s.link)
        } dynamicIsland: { c in
            let s = CardShown(c)
            return DynamicIsland {
                // Beside the camera there is no room for a name, so the row stands below it.
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 12) {
                        StillMascot(size: 40)
                        CardWords(shown: s)
                        Spacer(minLength: 8)
                        CardTime(shown: s, width: 88).font(.title3.weight(.medium))
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
                }
            } compactLeading: {
                StillMascot(size: 20).padding(.leading, 2)
            } compactTrailing: {
                if s.isAsking {
                    Image(systemName: "questionmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, Color.asked).accessibilityLabel(Text(verbatim: s.status))
                } else {
                    CardTime(shown: s, width: s.isLong ? 58 : 42).font(.subheadline.weight(.medium))
                }
            } minimal: {
                StillMascot(size: 20)
            }
            .keylineTint(.accentColor)
            .widgetURL(s.link)
        }
    }
}

/// The words for one state of the card.
struct CardShown {
    let card: WorkCard?
    let isStale: Bool
    static let ground = Color(red: 0.035, green: 0.047, blue: 0.082)

    init(_ c: ActivityViewContext<WorkAttributes>) {
        speak()
        self.init(card: c.state.card(), isStale: c.isStale)
    }
    init(card: WorkCard?, isStale: Bool) { self.card = card; self.isStale = isStale }

    var isAsking: Bool { card?.isAsking == true }
    /// Between a restart of the iPhone and its first unlock nothing can be opened.
    var name: String { card?.name ?? "Messengera" }
    var status: String {
        guard let card, !isStale || card.isAsking else { return card == nil ? words("At work") : words("No news from your Mac") }
        if card.isAsking { return words("Waiting for you") }
        if card.others > 0 { return words("\(card.others) more chats at work") }
        return card.jobs > 1 ? words("\(card.jobs) tasks running") : words("At work")
    }
    /// It counts on by itself. Nobody knows how long the work took when there was no news.
    var since: Date? { isStale ? nil : card?.since.date }
    var isLong: Bool { since.map { Date.now.timeIntervalSince($0) > 50 * 60 } ?? false }
    var link: URL? { card.flatMap { $0.sessionId.isEmpty ? nil : WidgetLink.chat($0.sessionId).url } }
}

private struct CardWords: View {
    let shown: CardShown

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: shown.name).font(.headline).foregroundStyle(.white).privacySensitive()
            Text(verbatim: shown.status).font(.subheadline).foregroundStyle(shown.isAsking ? AnyShapeStyle(Color.asked) : AnyShapeStyle(.white.opacity(0.62)))
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

private struct CardTime: View {
    let shown: CardShown
    /// A text that counts takes all the room it can get.
    let width: CGFloat

    var body: some View {
        if let since = shown.since {
            Text(since, style: .timer).monospacedDigit().foregroundStyle(.white).multilineTextAlignment(.trailing).lineLimit(1).minimumScaleFactor(0.6).frame(width: width, alignment: .trailing)
        }
    }
}
