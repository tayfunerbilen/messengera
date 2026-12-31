import EraCore
import Foundation

/// Finds and runs the programs we depend on. A LaunchAgent gets a bare PATH, so known folders are checked first.
enum Tools {
    static func claude(configured: String? = nil) -> String? {
        find("claude", configured: configured, extra: ["~/.claude/local"] + nodeFolders())
    }
    static func whisper(configured: String? = nil) -> String? { find("whisper-cli", configured: configured) }

    /// For the sounds and videos that macOS cannot read.
    static func ffmpeg() -> String? { find("ffmpeg", configured: nil) }

    static func find(_ name: String, configured: String?, extra: [String] = []) -> String? {
        if let configured { return isExecutable(configured) ? expand(configured) : nil }
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let folders = ["~/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"] + extra + ["~/.bun/bin", "~/.volta/bin", "~/bin"] + path
        return folders.map { expand($0) + "/" + name }.first(where: isExecutable)
    }

    private static func expand(_ p: String) -> String { (p as NSString).expandingTildeInPath }
    private static func isExecutable(_ p: String) -> Bool {
        var dir: ObjCBool = false
        let e = expand(p)
        return FileManager.default.fileExists(atPath: e, isDirectory: &dir) && !dir.boolValue && FileManager.default.isExecutableFile(atPath: e)
    }
    private static func nodeFolders() -> [String] {
        let nvm = expand("~/.nvm/versions/node")
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: nvm)) ?? []
        return ["~/.npm-global/bin"] + versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(nvm)/\($0)/bin" }
    }

    struct Output: Sendable { var status: Int32; var out: Data; var err: Data; var timedOut = false }

    /// Runs a program without a shell. Never throws: a failed start is status -1. It ends with the task that waits for it.
    static func run(_ path: String, _ args: [String], env: [String: String] = [:], folder: URL? = nil, input: Data? = nil, timeout: TimeInterval) async -> Output {
        let isUnwanted = Flag(), running = Box<Process?>(nil), lock = NSLock()
        return await withTaskCancellationHandler { await withCheckedContinuation { done in
            DispatchQueue.global().async {
                let p = Process(), out = Pipe(), err = Pipe(), given = input.map { _ in Pipe() }
                p.executableURL = URL(fileURLWithPath: path)
                p.arguments = args
                p.currentDirectoryURL = folder
                p.environment = environment(for: path).merging(env) { $1 }
                p.standardInput = given ?? FileHandle.nullDevice
                p.standardOutput = out
                p.standardError = err
                // `waitUntilExit` can miss the end of the child when many processes run at once.
                let ended = DispatchSemaphore(value: 0)
                p.terminationHandler = { _ in ended.signal() }
                do {
                    try lock.withLock {
                        if isUnwanted.isSet { throw CancellationError() }
                        try p.run()
                        running.value = p
                    }
                } catch { return done.resume(returning: Output(status: -1, out: Data(), err: Data())) }
                if let input, let to = given?.fileHandleForWriting {
                    // Without it a program that ends early would take this one with it.
                    _ = fcntl(to.fileDescriptor, F_SETNOSIGPIPE, 1)
                    try? to.write(contentsOf: input)
                    try? to.close()
                }
                let late = Flag()
                let timer = DispatchWorkItem { late.set(); p.terminate(); usleep(500_000); if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
                let errData = Box<Data>(Data()), group = DispatchGroup()
                DispatchQueue.global().async(group: group) { errData.value = err.fileHandleForReading.readDataToEndOfFile() }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                ended.wait()
                timer.cancel()
                done.resume(returning: Output(status: p.terminationStatus, out: data, err: errData.value, timedOut: late.isSet))
            }
        } } onCancel: {
            isUnwanted.set()
            lock.withLock { running.value?.terminate() }
        }
    }

    static func environment(for path: String) -> [String: String] {
        // A script such as `claude` from npm finds its `node` next to itself.
        let own = (path as NSString).deletingLastPathComponent
        // Variables of a surrounding Claude session would change how `claude` behaves. Its login stays.
        return ProcessInfo.processInfo.environment
            .filter { !$0.key.hasPrefix("CLAUDE") || ["CLAUDE_CONFIG_DIR", "CLAUDE_CODE_OAUTH_TOKEN"].contains($0.key) }
            .merging(["PATH": "\(own):\(searchPath)", "DISABLE_AUTOUPDATER": "1"]) { $1 }
    }

    private static var searchPath: String {
        let extra = [expand("~/.local/bin"), "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let now = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return (now + extra.filter { !now.contains($0) }).joined(separator: ":")
    }
}

final class Box<T>: @unchecked Sendable { var value: T; init(_ v: T) { value = v } }

/// Session names as Claude Code knows them.
enum ClaudeSessions {
    struct Entry: Decodable { var sessionId: String?; var name: String? }

    static func names(from json: Data) -> [String: String] {
        guard let all = try? JSONDecoder().decode([Entry].self, from: json) else { return [:] }
        return all.reduce(into: [:]) { r, e in
            if let id = e.sessionId, let n = e.name?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty { r[id] = n }
        }
    }

    static func name(of sessionId: String, claude: String?) async -> String? {
        guard let claude else { return nil }
        let o = await Tools.run(claude, ["agents", "--json"], timeout: 4)
        return o.status == 0 ? names(from: o.out)[sessionId] : nil
    }
}
