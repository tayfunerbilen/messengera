import Foundation

/// What the card on the lock screen and the Dynamic Island show while Claude works for long (an activity of ActivityKit).
public struct WorkCard: Codable, Sendable, Hashable {
    /// By the clock of the Mac.
    public var at: Millis
    /// The chat that waits for the user, else the one that has been at work the longest.
    public var sessionId: String
    public var name: String
    /// When its work began.
    public var since: Millis
    public var isAsking: Bool
    /// What goes on in it side by side, at least 1.
    public var jobs: Int
    /// How many more chats are at work.
    public var others: Int
    public init(at: Millis, sessionId: String, name: String, since: Millis, isAsking: Bool = false, jobs: Int = 1, others: Int = 0) {
        self.at = at; self.sessionId = sessionId; self.name = name; self.since = since; self.isAsking = isAsking; self.jobs = jobs; self.others = others
    }

    /// Without news for this long nobody knows whether the work still goes on.
    public static let life: Millis = 90 * 60_000
}

/// From the phone: by which addresses Apple lets the Mac begin a card, and change the one that is there.
public struct CardTokens: Codable, Sendable, Hashable {
    /// Nil: the user does not want such cards, or iOS is too old.
    public var start: String?
    /// Nil: there is no card.
    public var card: String?
    public init(start: String? = nil, card: String? = nil) { self.start = start; self.card = card }
}
