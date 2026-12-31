import Foundation

/// How much of its limits a Claude account has used.
public struct UsageLimit: Codable, Sendable, Hashable, Identifiable {
    /// As Claude Code names the window: `five_hour`, `seven_day`. For one model alone its name stands behind it: `seven_day:Fable`.
    public var id: String
    /// 0 to 100, with at most one decimal.
    public var percent: Double
    public var resetsAt: Millis?
    /// It counts for this model alone.
    public var model: String?
    public init(id: String, percent: Double, resetsAt: Millis?, model: String? = nil) { self.id = id; self.percent = percent; self.resetsAt = resetsAt; self.model = model }

    public static let weekly = "seven_day", session = "five_hour"
    /// Nil: a window that this version does not know.
    public var length: Millis? { id == Self.session ? 5 * 3_600_000 : id.hasPrefix(Self.weekly) ? 7 * 86_400_000 : nil }

    /// Within a window it only grows, so a session that has done nothing for hours cannot take it back.
    public func with(_ newer: UsageLimit) -> UsageLimit {
        // The end of the same window is not always told to the second.
        let slack: Millis = 5 * 60_000
        guard let mine = resetsAt, let its = newer.resetsAt else { return newer.resetsAt == nil && resetsAt != nil ? self : newer }
        return its > mine + slack ? newer : its < mine - slack ? self : newer.percent >= percent ? newer : self
    }
}

public struct AccountUsage: Codable, Sendable, Hashable, Identifiable {
    /// The address of the account.
    public var id: String
    /// Such as "Claude Max".
    public var plan: String?
    /// The most important one first. Empty: nothing is known yet.
    public var limits: [UsageLimit]
    /// When Claude said it.
    public var at: Millis
    /// The Mac can ask for it at any time. Without that it is known from the last answer in a chat of this account.
    public var isAsked: Bool?
    public init(id: String, plan: String? = nil, limits: [UsageLimit], at: Millis, isAsked: Bool? = nil) { self.id = id; self.plan = plan; self.limits = limits; self.at = at; self.isAsked = isAsked }
}

public struct UsageReport: Codable, Sendable, Hashable {
    /// The one of `claude` itself first.
    public var accounts: [AccountUsage]
    public init(accounts: [AccountUsage]) { self.accounts = accounts }
}
