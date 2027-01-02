import EraCore
import EraVoice
import Foundation

/// What a session has told that it can be shown live.
public enum LiveTarget: Codable, Sendable, Hashable {
    /// `app`: the bundle id of what is being built, when it is known.
    case simulator(udid: String, name: String, app: String?)
    /// A page that this Mac serves itself. `url`: with its path.
    case browser(url: URL, name: String)
    /// The window of a Mac app that is built here. `path`: as in `MacApp`.
    case app(path: String, name: String)
    /// A moving picture, to try the connection.
    case test

    var udid: String? { if case .simulator(let id, _, _) = self { id } else { nil } }

    var source: LiveSource {
        switch self {
        case .simulator(_, let name, _): LiveSource(kind: .simulator, name: name)
        case .browser(_, let name): LiveSource(kind: .browser, name: name)
        case .app(_, let name): LiveSource(kind: .app, name: name)
        case .test: LiveSource(kind: .test, name: "Test")
        }
    }
}

/// How a running show gets on.
public enum LiveNews: Sendable, Hashable {
    /// Pictures can be captured. Comes once, before anything is sent.
    case ready
    /// It is over and does not come back.
    case failed(LiveProblem)
}

public enum LiveProblem: String, Codable, Sendable, Hashable {
    /// The simulator is switched off, or is gone.
    case notRunning
    /// It is there, but no picture can be had from it, for example because Xcode has changed.
    case noPicture
    /// macOS does not let Messengera see windows.
    case noPermission
    /// The relay is an older one and has no way for live pictures.
    case oldRelay
    case broken
}

/// One running show. Dropping it is not enough: it runs until `stop`.
public protocol LiveShow: Sendable {
    /// Ends after `failed`, and after `stop`.
    var news: AsyncStream<LiveNews> { get }
    /// Nil when it can only be looked at.
    var hands: (any Hands)? { get }
    func stop() async
}

public extension LiveShow { var hands: (any Hands)? { nil } }

/// Starts shows. The real one captures in a process of its own, so that a crash costs the picture and not the call.
public protocol LiveStage: Sendable {
    func show(_ target: LiveTarget, to address: LiveSocket.Address) -> any LiveShow
}
