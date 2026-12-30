import Foundation

/// A word that a newer version may add to. One that is not known here counts as missing, so the rest of the message can still be read.
protocol OpenWord: RawRepresentable, Codable where RawValue == String {}

extension KeyedDecodingContainer {
    func decodeIfPresent<W: OpenWord>(_ type: W.Type, forKey key: Key) throws -> W? { try decodeIfPresent(String.self, forKey: key).flatMap(W.init(rawValue:)) }
    func decodeIfPresent(_ type: SessionAbsence.Type, forKey key: Key) throws -> SessionAbsence? { try? decode(type, forKey: key) }
}

/// What a session does now. A passing state: it ends by itself when nobody renews it, and neither side writes it to disk.
public struct SessionActivity: Codable, Sendable, Hashable {
    public enum Phase: String, Codable, Sendable, CaseIterable {
        /// Words for this chat are being written. Nothing else is.
        case writing
        case working
        /// The model has not sent anything for a while.
        case waitingForModel
        /// The long conversation is being summed up.
        case compacting
        /// A request on the phone holds up the turn.
        case waitingForYou
        /// Something that can only be settled at the Mac holds up the turn.
        case waitingAtMac
        /// The turn is over, but tasks of it still run.
        case background
        /// The usage limit is reached.
        case limited
        /// The user stopped Claude at the Mac; a message is read once they type something there.
        case stopped
        case idle

        public init(from decoder: any Decoder) throws {
            self = Phase(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .working
        }
    }
    /// Of `waitingAtMac`.
    public enum Cause: String, Sendable, OpenWord {
        /// macOS or Claude Code asks for leave to do something.
        case permission
        /// Another window, such as a form or a sign-in.
        case window
    }

    public var sessionId: String
    public var phase: Phase
    /// Turkish, for `working`: what is being done, ready to show. Never a command, a path or a secret. Nil: not known.
    public var text: String?
    public var cause: Cause?
    /// When a limit ends, if that is known.
    public var until: Millis?
    /// When this began, by the clock of the Mac, as are the other times.
    public var since: Millis
    /// When this was sent: the phone corrects `since` by it.
    public var at: Millis
    /// Grows with every activity that the Mac sends. The phone takes only a higher one than its last for the chat.
    public var rev: Int64

    public init(sessionId: String, phase: Phase, text: String? = nil, cause: Cause? = nil, until: Millis? = nil, since: Millis, at: Millis = .now, rev: Int64) {
        self.sessionId = sessionId; self.phase = phase; self.text = text; self.cause = cause
        self.until = until; self.since = since; self.at = at; self.rev = rev
    }
}

/// Why a chat cannot be reached although the Mac can.
public struct SessionAbsence: Codable, Sendable, Hashable {
    public enum Reason: String, Codable, Sendable {
        /// The session was closed on the Mac.
        case closed
        /// It runs, but does not answer.
        case silent
        /// `/callme off`.
        case off
    }
    public var reason: Reason
    public var since: Millis
    public init(reason: Reason, since: Millis) { self.reason = reason; self.since = since }
}

/// The user wants this waiting message read before the present step is over. It approves nothing.
public struct ChatUrgent: Codable, Sendable, Hashable {
    public var sessionId: String
    public var messageId: String
    public init(sessionId: String, messageId: String) { self.sessionId = sessionId; self.messageId = messageId }
}
