import EraCore
import Foundation

/// When the phone rings. Pure: time comes in as an argument.
public struct RingPolicy: Sendable {
    public var ringTime: Millis = 35_000
    /// Room for an answer that is already on its way when the ring ends.
    public var answerSlack: Millis = 5_000
    public var retries: [Millis] = [2 * 60_000, 10 * 60_000]
    public var declineMute: Millis = 30 * 60_000
    /// Silence between two calls, and after the user wrote something.
    public var pauseAfterCall: Millis = 5_000
    public var pauseAfterChat: Millis = 60_000
    /// After a connection, for answers that the phone gave in the meantime.
    public var pauseAfterConnect: Millis = 3_000
    public init() {}

    public func grace(_ kind: RequestKind) -> Millis { kind == .call ? 5_000 : 15_000 }

    /// nil means the request lives in the chat only.
    public func firstRing(kind: RequestKind, createdAt: Millis, asksSomething: Bool) -> Millis? {
        kind == .stopped && !asksSomething ? nil : createdAt + grace(kind)
    }

    /// `attempts` counts the rings so far, this one included.
    public func afterMissed(attempts: Int, now: Millis) -> Millis? {
        retries.indices.contains(attempts - 1) ? now + retries[attempts - 1] : nil
    }

    public struct Candidate: Sendable, Equatable {
        public var id: String
        public var risk: Risk
        public var createdAt: Millis
        /// The earliest time it may ring: its own schedule and the session's mute together.
        public var ringAt: Millis
        public init(id: String, risk: Risk, createdAt: Millis, ringAt: Millis) {
            self.id = id; self.risk = risk; self.createdAt = createdAt; self.ringAt = ringAt
        }
    }

    /// Riskier first, then older first.
    public static func isBefore(_ a: Candidate, _ b: Candidate) -> Bool {
        a.risk != b.risk ? a.risk > b.risk : a.createdAt != b.createdAt ? a.createdAt < b.createdAt : a.id < b.id
    }
    public func next(_ all: [Candidate], now: Millis) -> Candidate? {
        all.filter { $0.ringAt <= now }.min(by: Self.isBefore)
    }
}
