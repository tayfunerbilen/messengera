import Darwin
import EraCore
import Foundation

/// What Chrome has sent, only for reading.
struct ChromeReply: @unchecked Sendable {
    let fields: [String: Any]
    subscript(_ key: String) -> ChromeReply { ChromeReply(fields: fields[key] as? [String: Any] ?? [:]) }
    func text(_ key: String) -> String? { fields[key] as? String }
    func number(_ key: String) -> Double? { (fields[key] as? NSNumber)?.doubleValue }
    func int(_ key: String) -> Int? { (fields[key] as? NSNumber)?.intValue }
    func bool(_ key: String) -> Bool { (fields[key] as? NSNumber)?.boolValue ?? false }
    func list(_ key: String) -> [ChromeReply] { (fields[key] as? [[String: Any]] ?? []).map(ChromeReply.init) }
}

/// The installed Google Chrome, without a window and with a profile of its own that is gone afterwards. It never sees the user's profile, cookies or tabs.
/// It is spoken to over a pipe, so no other program can reach it, and it ends with this process, however that ends.
final class BrowserChrome: @unchecked Sendable {
    /// `at`: when it came, for it may be looked at later than the pictures.
    struct Event: Sendable { var name: String; var session: String?; var fields: ChromeReply; var at: UInt64 }
    enum Failure: Error {
        case missing
        case start(Int32)
        case refused(String)
        case late
        /// A dialog of the page keeps it from doing anything else.
        case dialog
        case over
    }

    /// Whose folder it is, so that a later run can tell what is left over.
    private struct Owner: Codable { var helper: ProcessMark; var chrome: ProcessMark? }

    static let program: String? = ["/Applications", NSHomeDirectory() + "/Applications"].map { $0 + "/Google Chrome.app/Contents/MacOS/Google Chrome" }
        .first(where: FileManager.default.isExecutableFile(atPath:))
    private static let prefix = "era-browser-"

    let events: AsyncStream<Event>
    private let yield: AsyncStream<Event>.Continuation
    /// Runs on the reading thread, for every picture.
    private let picture: @Sendable (ChromeReply) -> Void
    private let folder: URL
    private let id: pid_t
    private let input, output: Int32
    private let writing = DispatchQueue(label: "live.chrome", qos: .userInteractive)
    private let lock = NSLock()
    private var waiting: [Int: (method: String, reply: CheckedContinuation<ChromeReply, any Error>)] = [:]
    private var count = 0
    private var isOver = false

    init(picture: @escaping @Sendable (ChromeReply) -> Void) throws {
        guard let program = Self.program else { throw Failure.missing }
        Self.cleanUp()
        (events, yield) = AsyncStream.makeStream(of: Event.self)
        self.picture = picture
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(Self.prefix + UUID().uuidString.lowercased())
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var owner = ProcessMark(id: getpid()).map { Owner(helper: $0) }
        func sign() { try? EraJSON.encode(owner).write(to: folder.appendingPathComponent("era.json")) }
        sign()
        // A frame that leads to another program, such as "mailto:", would open that on this Mac without a question. Chrome minds this rule wherever the address comes from.
        // Other hosts stay in it: `BrowserPage` refuses them so that the page that is there stays, and here they would replace it by an error.
        let rule = #"{"policy":{"url_blocklist":["*"],"url_allowlist":["http://*","https://*","about:*","blob:*","data:*"]}}"#
        do {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("Default"), withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try Data(rule.utf8).write(to: folder.appendingPathComponent("Default/Preferences"))
        } catch { try? FileManager.default.removeItem(at: folder); throw error }
        do { (id, input, output) = try Self.start(program, Self.arguments(folder)) } catch { try? FileManager.default.removeItem(at: folder); throw error }
        owner?.chrome = ProcessMark(id: id)
        sign()
        Thread.detachNewThread { self.read() }
    }

    private static func arguments(_ folder: URL) -> [String] {
        // Whatever could ask the user of this Mac something, look around in the network or go to a page by itself.
        let off = ["MediaRouter", "DialMediaRouteProvider", "GlobalMediaControls", "Translate", "OptimizationHints", "HttpsUpgrades", "HttpsFirstBalancedModeAutoEnable",
                   // Every document stays in one process, so one connection sees them all.
                   "IsolateOrigins", "site-per-process", "Prerender2", "BackForwardCache"]
        let without = ["WebBluetooth", "Serial", "WebHID", "WebUSB", "WebShare", "FileSystemAccess", "FileSystemAccessLocal", "Presentation"]
        return ["--headless=new", "--remote-debugging-pipe", "--user-data-dir=\(folder.path)", "--force-device-scale-factor=2", "--mute-audio",
                "--use-mock-keychain", "--password-store=basic", "--no-first-run", "--no-default-browser-check", "--no-pings", "--hide-crash-restore-bubble",
                "--disable-background-networking", "--disable-component-update", "--disable-component-extensions-with-background-pages", "--disable-default-apps",
                "--disable-sync", "--disable-extensions", "--disable-breakpad", "--disable-crash-reporter", "--disable-domain-reliability", "--disable-search-engine-choice-screen",
                "--disable-background-timer-throttling", "--disable-renderer-backgrounding", "--disable-backgrounding-occluded-windows", "--disable-site-isolation-trials",
                "--disable-features=" + off.joined(separator: ","), "--disable-blink-features=" + without.joined(separator: ","), "about:blank"]
    }

    /// `Process` hands on no other files than the usual three, and Chrome wants 3 and 4.
    private static func start(_ program: String, _ arguments: [String]) throws -> (pid_t, Int32, Int32) {
        var a: [Int32] = [0, 0], b: [Int32] = [0, 0]
        guard pipe(&a) == 0 else { throw Failure.start(errno) }
        guard pipe(&b) == 0 else { a.forEach { close($0) }; throw Failure.start(errno) }
        // Out of the way of the numbers that they get there.
        let ends = [a[0], b[1], a[1], b[0]].map { fd in defer { close(fd) }; return fcntl(fd, F_DUPFD_CLOEXEC, 16) }
        var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions); posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        for fd: Int32 in 0...2 { posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", O_RDWR, 0) }
        posix_spawn_file_actions_adddup2(&actions, ends[0], 3)
        posix_spawn_file_actions_adddup2(&actions, ends[1], 4)
        // The helper ignores some signals, and that would be inherited. A group of its own can be ended as a whole.
        var all = sigset_t()
        sigfillset(&all)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETPGROUP))
        let kept = ProcessInfo.processInfo.environment.filter { ["HOME", "USER", "LOGNAME", "TMPDIR", "PATH", "LANG"].contains($0.key) }
        let words = ([program] + arguments).map { strdup($0) } + [nil], environment = kept.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (words + environment).forEach { free($0) } }
        var id: pid_t = 0
        let status = posix_spawn(&id, program, &actions, &attributes, words, environment)
        close(ends[0]); close(ends[1])
        guard status == 0 else { close(ends[2]); close(ends[3]); throw Failure.start(status) }
        _ = fcntl(ends[2], F_SETNOSIGPIPE, 1)
        return (id, ends[2], ends[3])
    }

    /// What runs that were cut off have left. Only folders that say whose they are, and whose owner is gone.
    static func cleanUp(in place: URL = FileManager.default.temporaryDirectory) {
        for f in (try? FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: nil)) ?? [] where f.lastPathComponent.hasPrefix(prefix) {
            guard let owner = (try? Data(contentsOf: f.appendingPathComponent("era.json"))).flatMap({ try? EraJSON.decode(Owner.self, from: $0) }),
                  ProcessMark(id: owner.helper.id) != owner.helper else { continue }
            if let c = owner.chrome, ProcessMark(id: c.id) == c { end(c.id) }
            remove(f)
        }
    }

    private static func end(_ id: pid_t) { if killpg(id, SIGKILL) != 0 { kill(id, SIGKILL) } }

    /// Its helpers may write for a moment longer.
    private static func remove(_ folder: URL) {
        for _ in 0..<20 {
            try? FileManager.default.removeItem(at: folder)
            if !FileManager.default.fileExists(atPath: folder.path) { return }
            usleep(25_000)
        }
    }

    var isRunning: Bool { lock.withLock { !isOver } }

    /// Nothing is left when it returns.
    func stop() {
        finish()
        Self.end(id)
        var status: Int32 = 0
        waitpid(id, &status, 0)
        Self.remove(folder)
    }

    private func finish() {
        let left = lock.withLock { () -> [CheckedContinuation<ChromeReply, any Error>] in
            defer { waiting = [:] }
            isOver = true
            return waiting.values.map(\.reply)
        }
        left.forEach { $0.resume(throwing: Failure.over) }
        yield.finish()
    }

    // MARK: Talking to it

    @discardableResult
    func send(_ method: String, _ parameters: [String: any Sendable] = [:], to session: String? = nil, patience: TimeInterval = 5) async throws -> ChromeReply {
        let number = lock.withLock { count += 1; return count }
        let line = Self.line(number, method, parameters, session)
        return try await withCheckedThrowingContinuation { c in
            let isOver = lock.withLock { if !self.isOver { waiting[number] = (method, c) }; return self.isOver }
            guard !isOver else { return c.resume(throwing: Failure.over) }
            write(line)
            DispatchQueue.global().asyncAfter(deadline: .now() + patience) { self.answer(number, .failure(Failure.late)) }
        }
    }

    /// For what nobody waits for.
    func tell(_ method: String, _ parameters: [String: any Sendable] = [:], to session: String? = nil) {
        write(Self.line(lock.withLock { count += 1; return count }, method, parameters, session))
    }

    private static func line(_ number: Int, _ method: String, _ parameters: [String: any Sendable], _ session: String?) -> Data {
        var m: [String: Any] = ["id": number, "method": method, "params": parameters]
        m["sessionId"] = session
        return ((try? JSONSerialization.data(withJSONObject: m)) ?? Data()) + [0]
    }

    private func write(_ line: Data) {
        writing.async { [self] in
            guard isRunning else { return }
            line.withUnsafeBytes { b in
                var at = 0
                while at < b.count {
                    let n = Darwin.write(input, b.baseAddress! + at, b.count - at)
                    if n > 0 { at += n } else if errno != EINTR { return }
                }
            }
        }
    }

    private func answer(_ number: Int, _ r: Result<ChromeReply, any Error>) { lock.withLock { waiting.removeValue(forKey: number) }?.reply.resume(with: r) }

    private func read() {
        var rest = Data(), piece = [UInt8](repeating: 0, count: 1 << 18)
        while true {
            let n = Darwin.read(output, &piece, piece.count)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { break }
            var from = 0
            while let end = piece[from..<n].firstIndex(of: 0) {
                rest.append(contentsOf: piece[from..<end])
                autoreleasepool { take(rest) }
                rest.removeAll(keepingCapacity: true)
                from = end + 1
            }
            rest.append(contentsOf: piece[from..<n])
        }
        finish()
        close(output)
        writing.async { [input] in close(input) }
    }

    private func take(_ line: Data) {
        guard let m = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
        let r = ChromeReply(fields: m)
        if let number = r.int("id") {
            return answer(number, r.fields["error"] == nil ? .success(r["result"]) : .failure(Failure.refused(r["error"].text("message") ?? "?")))
        }
        guard let name = r.text("method") else { return }
        if name == "Page.screencastFrame" { return picture(r["params"]) }
        if name == "Page.javascriptDialogOpening" { giveUp() }
        yield.yield(Event(name: name, session: r.text("sessionId"), fields: r["params"], at: BrowserScreen.now))
    }

    /// The page stands still until its dialog is answered, and so does everything that was asked of it.
    private func giveUp() {
        let left = lock.withLock { () -> [CheckedContinuation<ChromeReply, any Error>] in
            let numbers = waiting.filter { $0.value.method != "Page.handleJavaScriptDialog" && !$0.value.method.hasPrefix("Target.") }.map(\.key)
            return numbers.compactMap { waiting.removeValue(forKey: $0)?.reply }
        }
        left.forEach { $0.resume(throwing: Failure.dialog) }
    }
}
