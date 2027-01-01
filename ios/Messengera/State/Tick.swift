import EraCore

/// How far an own message has come.
enum Tick: Equatable, Sendable, CaseIterable {
    /// Still on this phone.
    case onPhone
    /// It has left the phone.
    case sent
    case onMac
    /// Claude has really read it.
    case read
    case failed

    init(_ m: ChatMessage, hasLeft: Bool) {
        self = switch m.delivery {
        case _ where m.isFailed: .failed
        case .sending: hasLeft ? .sent : .onPhone
        case .queued: .onMac
        case .delivered: .read
        case .failed: .failed
        }
    }

    /// For VoiceOver.
    var spoken: String {
        switch self {
        case .onPhone: String(localized: "sending")
        case .sent: String(localized: "sent")
        case .onMac: String(localized: "delivered to your Mac")
        case .read: String(localized: "read")
        case .failed: String(localized: "not sent")
        }
    }
}
