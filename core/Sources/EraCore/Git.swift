import Foundation

/// How the project of a chat stands in git. Only facts of the Mac's own folder; nothing is fetched.
public struct GitState: Codable, Sendable, Hashable {
    /// Nil: no branch is checked out.
    public var branch: String?
    /// Files that are not committed, new ones too.
    public var files: Int
    public var added: Int
    public var removed: Int
    /// Commits that only this Mac has. Nil: the branch has no counterpart elsewhere.
    public var unpushed: Int?
    /// Address of the repository in a browser. Nil: it is only on this Mac.
    public var page: String?
    /// The first of them, for the list.
    public var changes: [GitChange]

    public init(branch: String?, files: Int = 0, added: Int = 0, removed: Int = 0, unpushed: Int? = nil, page: String? = nil, changes: [GitChange] = []) {
        self.branch = branch; self.files = files; self.added = added; self.removed = removed; self.unpushed = unpushed; self.page = page; self.changes = changes
    }
}

public struct GitChange: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable { case new, changed, deleted, renamed }
    /// From the folder of the repository.
    public var path: String
    public var kind: Kind
    public var added: Int
    public var removed: Int
    public var id: String { path }

    public init(path: String, kind: Kind, added: Int = 0, removed: Int = 0) { self.path = path; self.kind = kind; self.added = added; self.removed = removed }
}

/// The phone shows a chat, or one changed file of it.
public struct GitQuery: Codable, Sendable, Hashable {
    public var sessionId: String
    /// Nil: how everything stands, answered with a `GitReport`. Else the change of this file, answered with a `StepDetail`.
    public var path: String?
    public init(sessionId: String, path: String? = nil) { self.sessionId = sessionId; self.path = path }
    /// Stands for the tool use in the answer.
    public var detailId: String { "git:\(sessionId):\(path ?? "")" }
}

public struct GitReport: Codable, Sendable, Hashable {
    public var sessionId: String
    /// Nil: its folder belongs to no git project.
    public var git: GitState?
    public init(sessionId: String, git: GitState?) { self.sessionId = sessionId; self.git = git }
}
