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
    /// In the language of the phone, for `working`: what is being done, ready to show. Never a command, a path or a secret. Nil: not known.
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

    /// What is being done now, since Claude's last words. Nil: nothing yet, or an older plugin does not say it.
    public var group: StepGroup?
    /// What Claude started and does not wait for, in every phase but `idle`. Nil: nothing, or an older plugin does not say it.
    public var tasks: [SessionTask]?

    public init(sessionId: String, phase: Phase, text: String? = nil, cause: Cause? = nil, until: Millis? = nil, since: Millis, at: Millis = .now, rev: Int64, group: StepGroup? = nil, tasks: [SessionTask]? = nil) {
        self.group = group; self.tasks = tasks
        self.sessionId = sessionId; self.phase = phase; self.text = text; self.cause = cause
        self.until = until; self.since = since; self.at = at; self.rev = rev
    }
}

/// A command, a helper or a whole workflow that goes on beside the conversation. Only for the chat itself, as a step is.
public struct SessionTask: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case run, agent, workflow, watch, other
        public init(from decoder: any Decoder) throws { self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other }
    }
    /// A `stepQuery` takes it in the place of `toolUse`.
    public var id: String
    public var kind: Kind
    public var text: String
    /// What a helper is doing.
    public var now: String?
    /// Nil: it began before the plugin looked.
    public var since: Millis?
    public init(id: String, kind: Kind, text: String, now: String? = nil, since: Millis? = nil) {
        self.id = id; self.kind = kind; self.text = text; self.now = now; self.since = since
    }
}

/// One thing that Claude did. Only for the chat itself: unlike `SessionActivity.text` it may name a file or a page.
public struct ActivityStep: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case read, edit, run, search, web, agent, plan, other
        public init(from decoder: any Decoder) throws { self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other }
    }
    /// Grows from step to step.
    public var id: Int
    public var kind: Kind
    public var text: String
    /// A file, a page, a service: what it was done to.
    public var object: String?
    public var isDone: Bool
    /// By which the Mac finds what stands behind it. Nil: there is nothing to look at.
    public var toolUse: String?
    public init(id: Int, kind: Kind, text: String, object: String? = nil, isDone: Bool, toolUse: String? = nil) {
        self.id = id; self.kind = kind; self.text = text; self.object = object; self.isDone = isDone; self.toolUse = toolUse
    }
}

/// What was done between two texts of Claude. It stays in the chat, below the first of them.
public struct StepGroup: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var sessionId: String
    /// The message above it. Nil: its time tells the place.
    public var after: String?
    public var since: Millis
    /// Nil: it still goes on.
    public var until: Millis?
    public var steps: [ActivityStep]
    public init(id: String, sessionId: String, after: String? = nil, since: Millis, until: Millis? = nil, steps: [ActivityStep]) {
        self.id = id; self.sessionId = sessionId; self.after = after; self.since = since; self.until = until; self.steps = steps
    }
}

/// A small square of the picture behind a step, for the list. The Mac sends it once.
public struct StepPreview: Codable, Sendable, Hashable {
    public var sessionId: String
    public var toolUse: String
    /// JPEG of some kilobytes.
    public var data: Data
    public init(sessionId: String, toolUse: String, data: Data) { self.sessionId = sessionId; self.toolUse = toolUse; self.data = data }
}

/// The user tapped a step.
public struct StepQuery: Codable, Sendable, Hashable {
    public var sessionId: String
    public var toolUse: String
    public init(sessionId: String, toolUse: String) { self.sessionId = sessionId; self.toolUse = toolUse }
}

public struct StepDetail: Codable, Sendable, Hashable {
    public struct Part: Codable, Sendable, Hashable {
        /// A path, or what it is. May be empty.
        public var title: String
        public var text: String
        /// As behind the fence of a code block: `bash`, `diff`, the ending of a file.
        public var language: String
        /// A picture that Claude looked at. `text` is empty then.
        public var picture: Attachment?
        /// The same as `text`, to be drawn as a list: the helpers of a workflow, or the steps of a helper, the oldest first.
        public var rows: [Row]?
        public init(title: String, text: String, language: String, picture: Attachment? = nil, rows: [Row]? = nil) { self.title = title; self.text = text; self.language = language; self.picture = picture; self.rows = rows }
    }
    /// How far something in the background is.
    public enum State: String, Codable, Sendable {
        case running, done, failed
        /// It ended before it was done.
        case stopped
        public init(from decoder: any Decoder) throws { self = State(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .stopped }
    }
    public struct Row: Codable, Sendable, Hashable {
        /// Of a helper: a `StepQuery` with it tells what that one has done.
        public var id: String?
        /// Of a step.
        public var kind: ActivityStep.Kind?
        public var text: String
        public var object: String?
        public var state: State?
        /// What a helper does at the moment.
        public var now: String?
        public var since: Millis?
        public var until: Millis?
        public init(id: String? = nil, kind: ActivityStep.Kind? = nil, text: String, object: String? = nil, state: State? = nil, now: String? = nil, since: Millis? = nil, until: Millis? = nil) {
            self.id = id; self.kind = kind; self.text = text; self.object = object; self.state = state; self.now = now; self.since = since; self.until = until
        }
    }
    public var sessionId: String
    public var toolUse: String
    /// Empty: the Mac did not find it.
    public var parts: [Part]
    /// It has no result yet.
    public var isRunning: Bool?
    /// Only of something in the background. Nil: nobody knows how it ended.
    public var state: State?
    public var since: Millis?
    public var until: Millis?
    public init(sessionId: String, toolUse: String, parts: [Part], isRunning: Bool? = nil, state: State? = nil, since: Millis? = nil, until: Millis? = nil) {
        self.sessionId = sessionId; self.toolUse = toolUse; self.parts = parts; self.isRunning = isRunning; self.state = state; self.since = since; self.until = until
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
