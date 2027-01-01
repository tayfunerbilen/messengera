import EraCore
import WidgetKit

enum LimitChoice: String, CaseIterable, Sendable { case session, weekly }

/// What a widget shows at one moment.
struct Entry: TimelineEntry {
    var date: Date
    var glance: Glance?
    var account: String?
    var choice = LimitChoice.session

    private var now: Millis { Millis(date.timeIntervalSince1970 * 1000) }

    var limit: UsageLimit? {
        let accounts = glance?.accounts ?? []
        let limits = (account.flatMap { id in accounts.first { $0.id == id } } ?? accounts.first { !$0.limits.isEmpty })?.limits ?? []
        let wanted = choice == .session ? UsageLimit.session : UsageLimit.weekly
        // Not every account has both.
        return limits.first { $0.id == wanted } ?? limits.first
    }
    /// 0 to 100. What is used is rounded down everywhere, so this is its counterpart.
    var left: Int? { limit.map { 100 - Int(min(100, max(0, $0.percent(at: now))).rounded(.down)) } }
    /// Nil once it has begun anew.
    var resetsAt: Millis? { limit.flatMap { $0.isOver(at: now) ? nil : $0.resetsAt } }

    /// Without news nobody knows whether the work still goes on. A question waits until it is answered.
    private var isCurrent: Bool { glance.map { now - $0.at < Glance.life } ?? false }
    var chats: [Glance.Chat] { (glance?.chats ?? []).filter { $0.isAsking || isCurrent } }
    var working: Int { isCurrent ? glance?.working ?? 0 : 0 }
    var asking: Int { glance?.asking ?? 0 }

    /// Every moment at which something changes without news.
    static func all(_ glance: Glance?, account: String? = nil, choice: LimitChoice = .session, now: Date = .now) -> [Entry] {
        let later = (glance?.accounts.flatMap(\.limits).compactMap(\.resetsAt) ?? []) + [glance.map { $0.at + Glance.life }].compactMap(\.self)
        return ([now] + Set(later).map(\.date).filter { $0 > now }.sorted()).map { Entry(date: $0, glance: glance, account: account, choice: choice) }
    }

    /// In the gallery of the widgets, where nothing may be empty.
    static let sample = Entry(date: .now, glance: Glance(at: .now, chats: [
        .init(id: "sample-1", name: tx("Invoices", tr: "Faturalar"), isAsking: true, since: .now - 300_000),
        .init(id: "sample-2", name: tx("Delivery app", tr: "Teslimat"), isAsking: false, since: .now - 754_000),
        .init(id: "sample-3", name: tx("New website", tr: "Yeni site"), isAsking: false, since: .now - 161_000),
    ], asking: 1, working: 2, accounts: [AccountUsage(id: "", limits: [UsageLimit(id: UsageLimit.session, percent: 38, resetsAt: .now + 2 * 3_600_000)], at: .now)]))
}
