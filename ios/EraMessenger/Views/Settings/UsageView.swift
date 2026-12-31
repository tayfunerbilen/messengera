import EraCore
import SwiftUI

/// How much of its limits every Claude account has used, and when they begin anew. It follows as long as it is open.
struct UsageView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase

    private struct Moment: Equatable { var isSeen, isReachable: Bool }

    var body: some View {
        let now = Moment(isSeen: phase == .active, isReachable: model.link.isMacReachable), accounts = model.usage?.accounts ?? []
        ZStack {
            Color.canvas.ignoresSafeArea()
            if !accounts.isEmpty {
                ScrollView {
                    // The time that is left goes on by itself.
                    TimelineView(.periodic(from: .now, by: 20)) { context in
                        VStack(spacing: Space.xl) {
                            ForEach(accounts) { AccountCard(account: $0, now: Millis(context.date.timeIntervalSince1970 * 1000), isLive: now.isReachable) }
                        }
                    }
                    .frame(maxWidth: 560)
                    .padding(.horizontal, Space.xl).padding(.vertical, Space.l)
                    .frame(maxWidth: .infinity)
                }
            } else if !now.isReachable {
                ContentUnavailableView("Can't reach your Mac", systemImage: "laptopcomputer.slash")
            } else if model.usage != nil {
                ContentUnavailableView("No limits to show", systemImage: "gauge.with.dots.needle.0percent", description: Text("Claude didn't report a limit for this account."))
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Usage")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: now) {
            while now.isSeen, now.isReachable, !Task.isCancelled {
                model.askUsage()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }
}

private struct AccountCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let account: AccountUsage
    let now: Millis
    let isLive: Bool

    var body: some View {
        let main = account.limits.first, others = account.limits.dropFirst()
        VStack(alignment: .leading, spacing: Space.xl) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(verbatim: account.id).font(.rowTitle).lineLimit(1).truncationMode(.middle)
                if main != nil { HStack(spacing: Space.s) {
                    if isFresh { Circle().fill(Color.presence).frame(width: 7, height: 7) }
                    Text(verbatim: [account.plan, age].compactMap(\.self).joined(separator: " · "))
                }
                .font(.quoteText).foregroundStyle(Color.meta) }
            }
            .accessibilityElement(children: .combine)
            if let main {
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xl)) : AnyLayout(HStackLayout(spacing: Space.xxl))
                layout {
                    UsageRing(limit: main, now: now)
                    MainLimit(limit: main, now: now)
                }
                .accessibilityElement(children: .combine)
            } else {
                Text("The limit shows up here once a chat on this account gets an answer from Claude.").font(.rowText).foregroundStyle(Color.meta)
            }
            ForEach(others) { limit in
                Color.hairline.frame(height: 1)
                SmallLimit(limit: limit, now: now)
            }
        }
        .padding(Space.xl + Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.card, in: .rect(cornerRadius: Radius.card, style: .continuous))
    }

    private var isFresh: Bool { isLive && now - account.at < 90_000 }
    private var age: String {
        let minutes = Int(max(0, now - account.at) / 60_000)
        if isFresh { return String(localized: "Live") }
        if minutes < 1 { return String(localized: "Just now") }
        return minutes < 60 ? String(localized: "\(minutes) min ago") : minutes < 1440 ? String(localized: "\(minutes / 60) hr ago") : String(localized: "\(minutes / 1440) days ago")
    }
}

private struct UsageRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title) private var size: CGFloat = 116
    let limit: UsageLimit
    let now: Millis

    var body: some View {
        let percent = limit.percent(at: now)
        ZStack {
            Circle().stroke(Color.hairline, lineWidth: 13).padding(6.5)
            Circle().trim(from: 0, to: min(1, max(0, percent / 100))).stroke(limit.color(at: now), style: StrokeStyle(lineWidth: 13, lineCap: percent > 0 ? .round : .butt)).rotationEffect(.degrees(-90)).padding(6.5)
            VStack(spacing: 0) {
                Text(verbatim: UsageLimit.words(percent)).font(.title2.weight(.bold).monospacedDigit()).contentTransition(.numericText(value: percent))
                Text("used").font(.caption2).foregroundStyle(Color.meta)
            }
        }
        .frame(width: min(size, 170), height: min(size, 170))
        .animation(Motion.settle(reduceMotion), value: percent)
    }
}

private struct MainLimit: View {
    let limit: UsageLimit
    let now: Millis

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(verbatim: limit.title).font(.header)
            if let left = limit.left(at: now), let resetsAt = limit.resetsAt {
                Text("Resets in \(left)").font(.rowText)
                Text(verbatim: UsageLimit.day(resetsAt)).font(.rowText).foregroundStyle(Color.meta)
            } else if limit.isOver(at: now) {
                Text("Already reset").font(.rowText)
            }
            if let outlook = limit.outlook(at: now) {
                Label { Text(verbatim: outlook.text) } icon: { Image(systemName: outlook.isTight ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").foregroundStyle(outlook.isTight ? Color.asked : Color.presence) }
                    .font(.quoteText.weight(.medium))
                    .labelStyle(.titleAndIcon)
                    .padding(.top, Space.s)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct SmallLimit: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let limit: UsageLimit
    let now: Millis

    var body: some View {
        let percent = limit.percent(at: now)
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: limit.title).font(.rowText.weight(.medium))
                Spacer(minLength: Space.m)
                Text(verbatim: UsageLimit.words(percent)).font(.rowText.weight(.semibold).monospacedDigit()).contentTransition(.numericText(value: percent))
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.hairline)
                    if percent > 0 { Capsule().fill(limit.color(at: now)).frame(width: max(8, g.size.width * min(1, percent / 100))) }
                }
            }
            .frame(height: 8)
            .animation(Motion.settle(reduceMotion), value: percent)
            Group {
                if let left = limit.left(at: now) { Text("Resets in \(left)") } else if limit.isOver(at: now) { Text("Already reset") }
            }
            .font(.quoteText).foregroundStyle(Color.meta)
        }
        .accessibilityElement(children: .combine)
    }
}

extension UsageLimit {
    var title: String {
        if let model { return String(localized: "Weekly \(model) limit") }
        return id == Self.weekly ? String(localized: "Weekly limit") : id == Self.session ? String(localized: "5-hour limit") : id.replacingOccurrences(of: "_", with: " ")
    }

    /// The window has begun anew since it was told.
    func isOver(at now: Millis) -> Bool { resetsAt.map { $0 <= now } ?? false }
    func percent(at now: Millis) -> Double { isOver(at: now) ? 0 : percent }

    /// How much of the time is over, from 0 to 1.
    func passed(at now: Millis) -> Double? {
        guard let resetsAt, let length, !isOver(at: now) else { return nil }
        return min(1, max(0, 1 - Double(resetsAt - now) / Double(length)))
    }

    func left(at now: Millis) -> String? {
        guard let resetsAt, resetsAt > now else { return nil }
        let minutes = Int((resetsAt - now) / 60_000), hours = minutes / 60, days = hours / 24
        if days > 0 { return hours % 24 == 0 ? String(localized: "\(days) days") : String(localized: "\(days) days") + " " + String(localized: "\(hours % 24) hours") }
        if hours > 0 { return minutes % 60 == 0 ? String(localized: "\(hours) hours") : String(localized: "\(hours) hours") + " " + String(localized: "\(minutes % 60) min") }
        return String(localized: "\(max(1, minutes)) min")
    }

    /// Whether it lasts when the user goes on like this. Nil: too early to tell.
    func outlook(at now: Millis) -> (text: String, isTight: Bool)? {
        guard let resetsAt, let length, let passed = passed(at: now), !isOver(at: now) else { return nil }
        if percent >= 100 { return (String(localized: "Limit reached"), true) }
        guard passed > 0.08, percent >= 3 else { return nil }
        let begin = resetsAt - length, full = begin + Millis(Double(now - begin) * 100 / percent)
        return full < resetsAt ? (String(localized: "Full \(Self.guess(full, now: now)) at this pace"), true) : (String(localized: "Enough at this pace"), false)
    }

    func color(at now: Millis) -> Color {
        let percent = percent(at: now)
        return percent >= 90 ? .danger : percent >= 75 ? .asked : .accentColor
    }

    /// "47%", in Turkish "%47".
    static func words(_ percent: Double) -> String { Int(percent.rounded(.down)).formatted(.percent.locale(Language.formats)) }
    /// "Mon, Jan 4, 11:00 AM", in Turkish "4 Ocak Pazartesi, 11:00". Written out, the English one takes two lines.
    static func day(_ t: Millis) -> String {
        let style = Date.FormatStyle(locale: Language.formats).day()
        return t.date.formatted(Language.current == .tr ? style.month(.wide).weekday(.wide) : style.month(.abbreviated).weekday(.abbreviated)) + ", " + When.time(t)
    }
    private static func weekday(_ d: Date) -> String {
        let name = d.formatted(Date.FormatStyle(locale: Language.formats).weekday(.wide))
        // Within a Turkish sentence it begins small.
        return Language.current == .tr ? name.lowercased(with: Language.formats) : name
    }
    /// "tomorrow around 2:00 PM", within the next week. It is a guess, so to the hour.
    static func guess(_ t: Millis, now: Millis, calendar: Calendar = .current) -> String {
        let hour = (t + 1_800_000) / 3_600_000 * 3_600_000
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now.date), to: calendar.startOfDay(for: hour.date)).day ?? 0
        let day = days <= 0 ? String(localized: "today") : days == 1 ? String(localized: "tomorrow") : weekday(hour.date)
        return String(localized: "\(day) around \(When.time(hour))")
    }
}
