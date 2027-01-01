import EraCore
import Foundation

public struct EraFailure: Error, Sendable, Equatable, CustomStringConvertible {
    /// In the language of the user, ready to show.
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// The folder that holds everything the service keeps on this Mac.
public struct EraHome: Sendable, Hashable {
    public let root: URL
    public init(root: URL) { self.root = root }

    public static var current: EraHome {
        if let p = ProcessInfo.processInfo.environment["ERA_HOME"], !p.isEmpty {
            return EraHome(root: URL(fileURLWithPath: (p as NSString).expandingTildeInPath).standardizedFileURL)
        }
        return standard
    }
    static var standard: EraHome {
        EraHome(root: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".era"))
    }

    public var config: URL { root.appendingPathComponent("config.json") }
    public var secrets: URL { root.appendingPathComponent("secrets.json") }
    public var state: URL { root.appendingPathComponent("state.json") }
    public var socket: URL { root.appendingPathComponent("era.sock") }
    public var lock: URL { root.appendingPathComponent("era.lock") }
    public var logs: URL { root.appendingPathComponent("logs") }
    public var log: URL { logs.appendingPathComponent("era.log") }
    public var files: URL { root.appendingPathComponent("files") }
    /// Pictures the user sent from the phone. The sessions read them here.
    public var inbox: URL { root.appendingPathComponent("inbox") }
    /// The optional second recogniser.
    public var ear: URL { root.appendingPathComponent("ear") }
    /// Short accounts of the sessions, for their calls.
    public var briefs: URL { root.appendingPathComponent("briefs") }
    public var temp: URL { root.appendingPathComponent("tmp") }
    public var binary: URL { root.appendingPathComponent("bin/era") }
    public var model: URL { root.appendingPathComponent("models/ggml-large-v3-turbo.bin") }
    /// The model that speaks, with its own Python.
    public var voice: URL { root.appendingPathComponent("voice") }
    /// The language of the paired phone, for the commands: each of them is a program of its own.
    public var languageFile: URL { root.appendingPathComponent("language") }
    /// Nil without a phone, or when `ERA_LANGUAGE` says something else: then it is the one of this Mac.
    public var language: Language? {
        guard ProcessInfo.processInfo.environment["ERA_LANGUAGE"].flatMap(Language.init(rawValue:)) == nil else { return nil }
        // Right after an update nobody has written it down yet.
        return writtenLanguage ?? phoneLanguage
    }
    var writtenLanguage: Language? { (try? String(contentsOf: languageFile, encoding: .utf8)).flatMap { Language(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines)) } }
    /// Nil without a phone.
    var phoneLanguage: Language? {
        guard let d = try? Data(contentsOf: state), let s = try? EraJSON.decode(ServiceState.self, from: d) else { return nil }
        return s.phone?.language
    }
    public func relayState(room: String) -> URL { root.appendingPathComponent("relay-\(room).json") }

    public func prepare() throws {
        for d in [root, logs, files, inbox, temp, root.appendingPathComponent("models"), root.appendingPathComponent("bin")] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        chmod(root.path, 0o700)
    }
}

/// Appends to `logs/era.log`. Lines describe events by id; they never carry message text, tokens or keys.
public final class EraLog: @unchecked Sendable {
    private let url: URL
    private let echo: Bool
    private let lock = NSLock()
    private let limit = 5 << 20

    public init(url: URL, echo: Bool = false) { self.url = url; self.echo = echo }

    public func write(_ line: String) {
        let text = "\(Date().formatted(.iso8601)) \(Redactor.redact(line).replacingOccurrences(of: "\n", with: " "))\n"
        lock.lock(); defer { lock.unlock() }
        if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int, size > limit {
            let old = url.appendingPathExtension("1")
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.moveItem(at: url, to: old)
        }
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        if fd >= 0 {
            _ = text.withCString { Darwin.write(fd, $0, strlen($0)) }
            close(fd)
        }
        if echo { FileHandle.standardError.write(Data(text.utf8)) }
    }
}
