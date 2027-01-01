import Foundation

/// The phone looks through the project of a chat, or opens one file of it.
public struct FileQuery: Codable, Sendable, Hashable {
    public var sessionId: String
    /// From the folder of the project. Nil: which files are there?
    public var path: String?
    public init(sessionId: String, path: String? = nil) { self.sessionId = sessionId; self.path = path }
}

/// The answer of the Mac. Nothing is ever written there.
public struct FileReport: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable {
        /// Every file of the project, one path per line.
        case tree
        case text
        /// Ready to be shown, whatever it was on the Mac.
        case picture
        /// For the preview of the system: a PDF, a sound, a video.
        case document
        /// Its name says that it holds keys. It stays on the Mac.
        case secret
        case tooLarge
        /// Nothing that can be shown.
        case other
        /// It is not there any more, or never belonged to the project.
        case gone
        /// The session works in no project, such as in the home folder, and nobody asked to have all of that read.
        case closed
        /// It is there but could not be sent.
        case failed

        public init(from decoder: Decoder) throws { self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other }
    }

    public var sessionId: String
    public var path: String?
    public var kind: Kind
    /// Of a tree or a text. Nil: it is too long for a message, and `file` holds it.
    public var text: String?
    public var file: Attachment?
    /// Of the file on the Mac.
    public var size: Int?
    /// Files of a very large project that the tree leaves out.
    public var more: Int?
    /// Passwords and keys in it were blacked out.
    public var isCleaned: Bool?

    public init(_ q: FileQuery, _ kind: Kind, text: String? = nil, file: Attachment? = nil, size: Int? = nil, more: Int? = nil, isCleaned: Bool? = nil) {
        sessionId = q.sessionId; path = q.path
        self.kind = kind; self.text = text; self.file = file; self.size = size; self.more = more; self.isCleaned = isCleaned
    }

    public var query: FileQuery { FileQuery(sessionId: sessionId, path: path) }
}
