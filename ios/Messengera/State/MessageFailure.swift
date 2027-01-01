import EraCore

/// What is said about a message that did not get through, and what helps.
struct MessageFailure: Equatable, Sendable {
    var title: String
    var canResend: Bool

    init(_ m: ChatMessage) {
        // Before the others: the Mac also marks such a message as failed.
        if m.voice?.isUnclear == true || m.failure == .unclear { (title, canResend) = (String(localized: "Couldn't make out what you said."), false); return }
        (title, canResend) = switch m.failure {
        case .off: (String(localized: "This chat isn't connected to your phone."), false)
        case .expired: (String(localized: "Not read for 7 days."), true)
        case .file: (String(localized: "The file didn't reach your Mac."), true)
        case .tooLarge: (m.attachments.isEmpty ? String(localized: "The message is too long.") : String(localized: "The file is too big."), false)
        case .refused: (String(localized: "This message didn't get through to Claude."), true)
        case .unclear, nil: (String(localized: "The message wasn't sent."), true)
        }
    }
}
