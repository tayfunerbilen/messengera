import Foundation

/// A new session, begun from the phone. The phone asks (`startQuery`), the Mac says what there is (`startOptions`), the phone chooses (`start`),
/// and the Mac tells how it goes (`startState`) until the chat is there.

/// A folder that the user already works in with Claude Code.
public struct StartProject: Codable, Sendable, Hashable, Identifiable {
    /// Its path. Only what the Mac has offered is accepted back.
    public var id: String
    public var name: String
    /// Where it lies, such as `~/Documents`.
    public var place: String
    public init(id: String, name: String, place: String) { self.id = id; self.name = name; self.place = place }
}

/// A running copy of Claude's desktop app. Several run at once when the user has several accounts.
public struct ClaudeApp: Codable, Sendable, Hashable, Identifiable {
    /// The folder in which this copy keeps its data.
    public var id: String
    /// Its account, or the name of the folder while no session has named the account.
    public var name: String
    /// Names of the chats that run in it.
    public var chats: [String]
    public init(id: String, name: String, chats: [String]) { self.id = id; self.name = name; self.chats = chats }
}

public struct StartOptions: Codable, Sendable, Hashable {
    /// The one used last comes first.
    public var projects: [StartProject]
    /// Empty: Claude is closed on the Mac and will be opened. There is something to choose only from two on.
    public var apps: [ClaudeApp]
    public init(projects: [StartProject], apps: [ClaudeApp]) { self.projects = projects; self.apps = apps }
}

public struct StartRequest: Codable, Sendable, Hashable, Identifiable {
    /// A UUID made by the phone. It becomes the id of the session and of its first message, so that a message that arrives twice starts one session.
    public var id: String
    public var projectId: String
    /// Nil: there was nothing to choose.
    public var appId: String?
    /// The first message. Empty: the user writes, speaks or calls once the chat is there.
    public var text: String
    public init(id: String = UUID().uuidString.lowercased(), projectId: String, appId: String? = nil, text: String) {
        self.id = id; self.projectId = projectId; self.appId = appId; self.text = text
    }
}

public struct StartState: Codable, Sendable, Hashable, Identifiable {
    public enum Phase: String, Codable, Sendable {
        case opening
        /// macOS shows a window on the Mac that only the user can answer there.
        case waitsForMac
        /// The chat `id` is there and has the first message.
        case started
        case failed
    }
    public enum Failure: String, Codable, Sendable {
        /// The folder is gone or was never offered.
        case folder
        /// macOS does not let the service into the folder.
        case folderAccess
        /// The chosen copy of Claude has been closed.
        case appClosed
        /// macOS does not let the service speak to the chosen copy of Claude.
        case appAccess
        /// Claude Code is not installed on the Mac.
        case noClaude
        /// The session began without the callme plugin.
        case noPlugin
        /// Claude did not open the session in time.
        case notOpened
        case other
    }
    /// Of the `StartRequest`, and so of the session.
    public var id: String
    public var phase: Phase
    public var failure: Failure?
    public init(id: String, phase: Phase, failure: Failure? = nil) { self.id = id; self.phase = phase; self.failure = failure }
}

/// What the user has set about new sessions. The phone sends it to change it, the Mac sends back what counts.
public struct StartSettings: Codable, Sendable, Hashable {
    /// Sessions that begin on the Mac come to the phone without `/callme on`.
    public var isAutomatic: Bool
    public init(isAutomatic: Bool) { self.isAutomatic = isAutomatic }
}
