import CoreServices
import Darwin
import EraCore
import Foundation

/// What the service needs to begin a session on this Mac. Tests replace it.
public protocol SessionStarter: Sendable {
    func projects() async -> [StartProject]
    /// The copies of Claude that run, the oldest first.
    func apps() async -> [ClaudeCopy]
    /// The copy in which this process runs.
    func app(of process: Int32) -> ClaudeCopy?
    /// macOS may ask the user at the Mac, and waits for the answer.
    func canRead(_ folder: String) async -> Bool
    func canOpen(in app: ClaudeCopy) async -> Bool
    /// Makes a session that has calls switched on and nothing else. Claude does no work for it.
    func create(id: String, name: String, folder: String, claude: String?) async throws(StartProblem)
    /// Nil: no copy runs, so Claude is opened.
    func open(id: String, in app: ClaudeCopy?) async throws(StartProblem)
}

public struct StartProblem: Error, Equatable {
    public var failure: StartState.Failure
    /// For the log.
    public var note: String
    public init(_ failure: StartState.Failure, _ note: String = "") { self.failure = failure; self.note = note }
}

/// A running copy of Claude's desktop app.
public struct ClaudeCopy: Sendable, Equatable {
    public var process: ProcessMark
    /// Where it keeps its data; one account per folder.
    public var folder: String
    public init(process: ProcessMark, folder: String) { self.process = process; self.folder = folder }
}

/// Uses what Claude itself offers: `claude -p "/callme on"` makes the session, and the link with which `claude --desktop --resume` hands
/// a session over opens it in the app.
public struct ClaudeDesktop: SessionStarter {
    static let bundleId = "com.anthropic.claudefordesktop"
    static let program = "/Claude.app/Contents/MacOS/Claude"
    var home = FileManager.default.homeDirectoryForCurrentUser.path
    var configFolder = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]

    public init() {}

    // MARK: Folders

    private struct Known: Decodable {
        struct Project: Decodable { var hasTrustDialogAccepted: Bool? }
        var projects: [String: Project]?
    }

    public func projects() async -> [StartProject] {
        let file = configFolder.map { $0 + "/.claude.json" } ?? home + "/.claude.json"
        guard let data = FileManager.default.contents(atPath: file), let known = try? JSONDecoder().decode(Known.self, from: data) else { return [] }
        let transcripts = (configFolder ?? home + "/.claude") + "/projects"
        return (known.projects ?? [:])
            // A session without a window never asks whether the folder is trusted, so only those count where the user said so.
            .filter { $0.value.hasTrustDialogAccepted == true && isOwn($0.key) }.keys
            .map { (path: $0, at: lastUse($0, in: transcripts)) }
            .sorted { ($0.at, $1.path) > ($1.at, $0.path) }
            .prefix(40)
            .map { StartProject(id: $0.path, name: ($0.path as NSString).lastPathComponent, place: place($0.path)) }
    }

    /// A folder that somebody chose: no worktree and nothing that a program made for itself.
    func isOwn(_ path: String) -> Bool {
        guard path.hasPrefix(home + "/"), !path.hasPrefix(home + "/Library/") else { return false }
        guard !path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { return false }
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
    }

    private func place(_ path: String) -> String {
        "~" + (path as NSString).deletingLastPathComponent.dropFirst(home.count)
    }

    /// Claude Code writes the conversations of a folder into one whose name is its path, with a dash for everything but letters and digits.
    private func lastUse(_ path: String, in transcripts: String) -> Date {
        let name = String(path.unicodeScalars.map { $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil) ? Character($0) : "-" })
        let folder = URL(fileURLWithPath: transcripts).appendingPathComponent(name)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.pathExtension == "jsonl" }
            .compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max() ?? .distantPast
    }

    public func canRead(_ folder: String) async -> Bool {
        await offPool { (try? FileManager.default.contentsOfDirectory(atPath: folder)) != nil }
    }

    // MARK: The running copies

    public func apps() async -> [ClaudeCopy] {
        var ids = [Int32](repeating: 0, count: Int(max(proc_listallpids(nil, 0), 0)) + 64)
        let n = proc_listallpids(&ids, Int32(ids.count * MemoryLayout<Int32>.size))
        return ids.prefix(Int(max(n, 0))).compactMap(copy).sorted { $0.process.startedAt < $1.process.startedAt }
    }

    public func app(of process: Int32) -> ClaudeCopy? {
        var id = process
        for _ in 0..<20 where id > 1 {
            if let c = copy(id) { return c }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(id, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
            id = Int32(info.pbi_ppid)
        }
        return nil
    }

    private func copy(_ id: Int32) -> ClaudeCopy? {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard id > 1, proc_pidpath(id, &path, UInt32(path.count)) > 0,
              String(decoding: path.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self).hasSuffix(Self.program), let mark = ProcessMark(id: id) else { return nil }
        let option = "--user-data-dir="
        let given = Self.arguments(of: id).last { $0.hasPrefix(option) }?.dropFirst(option.count)
        return ClaudeCopy(process: mark, folder: given.map(String.init) ?? home + "/Library/Application Support/Claude")
    }

    static func arguments(of id: Int32) -> [String] {
        var name = [CTL_KERN, KERN_PROCARGS2, id], size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var data = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &data, &size, nil, 0) == 0, size > 4 else { return [] }
        return arguments(in: data.prefix(size))
    }

    /// The number of arguments, the path of the program, padding, then the arguments and after them the environment, which stays unread.
    static func arguments(in data: ArraySlice<UInt8>) -> [String] {
        guard data.count > 4 else { return [] }
        let count = data.prefix(4).reversed().reduce(0) { $0 << 8 | Int($1) }
        let rest = data.dropFirst(4).drop { $0 != 0 }.drop { $0 == 0 }
        return rest.split(separator: 0, maxSplits: count, omittingEmptySubsequences: false).prefix(count).map { String(decoding: $0, as: UTF8.self) }
    }

    // MARK: Making and opening

    public func create(id: String, name: String, folder: String, claude: String?) async throws(StartProblem) {
        guard let claude else { throw StartProblem(.noClaude) }
        let o = await Tools.run(claude, ["-p", "--session-id", id, "--permission-mode", "default", "--name", name, "--output-format", "json", "/callme on"],
                                folder: URL(fileURLWithPath: folder), timeout: 60)
        guard o.status == 0 else { throw StartProblem(.other, "claude ended with \(o.status)\(o.timedOut ? ", too slow" : "")") }
        // Without the plugin the command would be unknown, and an older Claude would take it for a message.
        struct Result: Decodable { var num_turns: Int?; var result: String? }
        guard let r = try? JSONDecoder().decode(Result.self, from: o.out), r.num_turns == 0, r.result?.hasPrefix("callme:") == true else { throw StartProblem(.noPlugin) }
    }

    /// macOS gives a link to the copy that was opened first. Any other one has to be spoken to directly, for which macOS asks the user once.
    public func canOpen(in app: ClaudeCopy) async -> Bool {
        if await apps().first == app { return true }
        return await offPool { Self.permission(for: app, asks: true) == noErr }
    }

    private static let getURL: UInt32 = 0x4755_524C // GURL

    private static func permission(for app: ClaudeCopy, asks: Bool) -> OSStatus {
        let target = NSAppleEventDescriptor(processIdentifier: app.process.id)
        guard let address = target.aeDesc else { return OSStatus(procNotFound) }
        return withExtendedLifetime(target) { AEDeterminePermissionToAutomateTarget(address, getURL, getURL, asks) }
    }

    public func open(id: String, in app: ClaudeCopy?) async throws(StartProblem) {
        let link = "claude://resume?session=\(id)", all = await apps()
        guard let app else { return try await open(link) }
        guard all.contains(app) else { throw StartProblem(.appClosed) }
        if all.count == 1 { return try await open(link) }
        guard await offPool({ Self.permission(for: app, asks: false) }) == noErr else {
            guard all.first == app else { throw StartProblem(.appAccess) }
            return try await open(link)
        }
        let e = NSAppleEventDescriptor(eventClass: Self.getURL, eventID: Self.getURL, targetDescriptor: NSAppleEventDescriptor(processIdentifier: app.process.id),
                                       returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        e.setParam(NSAppleEventDescriptor(string: link), forKeyword: keyDirectObject)
        do { _ = try e.sendEvent(options: .noReply, timeout: 10) } catch { throw StartProblem(.appAccess, "event: \((error as NSError).code)") }
    }

    private func open(_ link: String) async throws(StartProblem) {
        let o = await Tools.run("/usr/bin/open", ["-b", Self.bundleId, link], timeout: 20)
        guard o.status == 0 else { throw StartProblem(.notOpened, "open ended with \(o.status)") }
    }

    /// Some of these calls wait for the user's click, which must not hold up a thread that others need.
    private func offPool<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { done in Thread.detachNewThread { done.resume(returning: work()) } }
    }
}
