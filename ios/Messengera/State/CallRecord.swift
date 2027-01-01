import EraCore
import Foundation

/// One line of the call list, and a small bubble in its chat.
struct CallRecord: Codable, Hashable, Identifiable, Sendable {
    enum Result: String, Codable, Sendable {
        case answered, missed
        /// Declined, given up before anyone answered, or settled elsewhere while the phone rang.
        case dismissed
        /// Our own call that the Mac did not take.
        case unreachable
    }

    /// The id of the call.
    var id: String
    var requestId: String
    var sessionId: String
    var name: String
    var at: Millis
    var isOutgoing = false
    var result: Result
    var seconds: Int?
    /// Something was shown live in it. Nil in those from before January 2027.
    var wasLive: Bool?

    var isMissed: Bool { result == .missed }

    /// What it was, without how it went.
    var kind: String { wasLive == true ? String(localized: "Video call") : String(localized: "Voice call") }

    /// In a list, with its direction.
    var symbol: String {
        if wasLive == true { isOutgoing ? "arrow.up.right.video" : "arrow.down.left.video" } else { isOutgoing ? "phone.arrow.up.right" : "phone.arrow.down.left" }
    }

    /// In the chat: "Missed call", "Voice call · 2 min".
    var title: String {
        switch result {
        case .missed: String(localized: "Missed call")
        case .unreachable: String(localized: "No answer")
        case .answered, .dismissed: seconds.map { "\(kind) · \(CallTime.short($0))" } ?? kind
        }
    }

    /// In the call list, below the name.
    var detail: String {
        switch result {
        case .missed: String(localized: "Missed")
        case .unreachable: String(localized: "No answer")
        case .answered, .dismissed: (isOutgoing ? String(localized: "Outgoing") : String(localized: "Incoming")) + (seconds.map { " · \(CallTime.short($0))" } ?? "")
        }
    }
}

extension CallRecord {
    init(_ s: CallMachine.Summary) {
        let result: Result = if s.seconds != nil || (s.wasAnswered && !s.isOutgoing) { .answered }
            else if s.isOutgoing { s.reason == .hungUp ? .dismissed : .unreachable }
            else {
                switch s.reason {
                case .declined, .answeredOnMac, .finished: .dismissed
                default: .missed
                }
            }
        self.init(id: s.ring.callId, requestId: s.ring.requestId, sessionId: s.ring.sessionId, name: s.ring.callerName, at: s.startedAt,
                  isOutgoing: s.isOutgoing, result: result, seconds: s.seconds, wasLive: s.wasLive ? true : nil)
    }

    /// A ring the phone could not even show.
    init(missed r: CallRing, at: Millis = .now) {
        self.init(id: r.callId, requestId: r.requestId, sessionId: r.sessionId, name: r.callerName, at: at, result: .missed)
    }
}

enum CallTime {
    /// "45 sec", "2 min", "1 hr 5 min"
    static func short(_ seconds: Int) -> String {
        switch seconds {
        case ..<60: String(localized: "\(seconds) sec")
        case ..<3600: minutes(seconds / 60)
        default: hours(seconds / 3600) + (seconds % 3600 >= 60 ? " " + minutes(seconds % 3600 / 60) : "")
        }
    }
    private static func minutes(_ n: Int) -> String { String(localized: "\(n) min") }
    private static func hours(_ n: Int) -> String { String(localized: "\(n) hr") }

    /// On the call screen: "0:12".
    static func clock(_ seconds: Int) -> String {
        Duration.seconds(max(0, seconds)).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}
