import Foundation

/// What a widget shows: what waits for the user, what is at work, and how much of the limits is left.
public struct Glance: Codable, Sendable, Hashable {
    public struct Chat: Codable, Sendable, Hashable, Identifiable {
        public var id: String
        public var name: String
        /// It waits for the user. Else Claude works there.
        public var isAsking: Bool
        public var since: Millis
        public init(id: String, name: String, isAsking: Bool, since: Millis) { self.id = id; self.name = name; self.isAsking = isAsking; self.since = since }
    }

    /// By the clock of the Mac. An older one never takes the place of a newer one.
    public var at: Millis
    /// What waits comes first. Only a few; the numbers count all of them.
    public var chats: [Chat]
    public var asking: Int
    public var working: Int
    /// Without the limits that count for one model alone.
    public var accounts: [AccountUsage]
    public init(at: Millis, chats: [Chat], asking: Int, working: Int, accounts: [AccountUsage]) {
        self.at = at; self.chats = chats; self.asking = asking; self.working = working; self.accounts = accounts
    }

    /// For this long what was at work may be taken to go on without news.
    public static let life: Millis = 90 * 60_000
}

extension UsageLimit {
    /// The window has begun anew since it was told.
    public func isOver(at now: Millis) -> Bool { resetsAt.map { $0 <= now } ?? false }
    public func percent(at now: Millis) -> Double { isOver(at: now) ? 0 : percent }
}
