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
        case .onPhone: "gönderiliyor"
        case .sent: "gönderildi"
        case .onMac: "Mac'e ulaştı"
        case .read: "okundu"
        case .failed: "gönderilemedi"
        }
    }
}
