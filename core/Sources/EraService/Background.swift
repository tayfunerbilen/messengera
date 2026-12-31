import EraCore
import Foundation

/// Sessions that were begun from the phone and that the Claude app has not taken over yet. Claude Code runs them as a child of this service.
/// Nothing goes in through its input: the plugin brings the messages in and takes answers and questions to the phone, as in every other session.
final class BackgroundSessions: @unchecked Sendable {
    static let shared = BackgroundSessions()

    private struct Child { var process: Process; var input: FileHandle }
    private let lock = NSLock()
    private var children: [String: Child] = [:]

    func isRunning(_ id: String) -> Bool { lock.withLock { children[id]?.process.isRunning == true } }

    func run(id: String, folder: String, claude: String, permissions: PermissionMode, tuning: Tuning, onEnd: @escaping @Sendable (Int32) -> Void) throws(StartProblem) {
        let p = Process(), input = Pipe()
        p.executableURL = URL(fileURLWithPath: claude)
        // What needs a permission is asked: by the plugin on the phone. Nobody else answers, so without the phone it waits.
        // The option with "allow" switches nothing off. Without it the user could not choose that later for a running chat.
        p.arguments = ["-p", "--resume", id, "--permission-mode", permissions.name, "--allow-dangerously-skip-permissions", "--permission-prompt-tool", "stdio",
                       "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]
            + (tuning.model.map { ["--model", $0] } ?? []) + (tuning.effort.map { ["--effort", $0] } ?? [])
        p.currentDirectoryURL = URL(fileURLWithPath: folder)
        p.environment = Tools.environment(for: claude)
        p.standardInput = input
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] p in
            self?.lock.withLock { if self?.children[id]?.process === p { self?.children[id] = nil } }
            onEnd(p.terminationStatus)
        }
        do {
            try lock.withLock {
                guard children[id] == nil else { return }
                try p.run()
                children[id] = Child(process: p, input: input.fileHandleForWriting)
            }
            try input.fileHandleForWriting.write(contentsOf: Data(#"{"type":"control_request","request_id":"1","request":{"subtype":"initialize"}}"#.utf8 + [10]))
        } catch { throw StartProblem(.other, "claude did not run: \((error as NSError).code)") }
    }

    func setPermissions(_ mode: PermissionMode, of id: String) -> Bool {
        tell(id, #"{"subtype":"set_permission_mode","mode":"\#(mode.name)"}"#)
    }

    /// What `/reload-plugins` does. A plugin cannot run that command itself.
    func reloadPlugins(of id: String) -> Bool { tell(id, #"{"subtype":"reload_plugins"}"#) }

    private func tell(_ id: String, _ request: String) -> Bool {
        guard let c = lock.withLock({ children[id] }), c.process.isRunning else { return false }
        let line = #"{"type":"control_request","request_id":"\#(UUID().uuidString)","request":\#(request)}"#
        return (try? c.input.write(contentsOf: Data(line.utf8 + [10]))) != nil
    }

    /// The end of its input tells it to go. The conversation is on the disk by then.
    func stop(_ id: String) async {
        guard let c = lock.withLock({ children[id] }) else { return }
        try? c.input.close()
        await wait(for: c.process, .seconds(3))
        if c.process.isRunning { c.process.terminate() }
        await wait(for: c.process, .seconds(3))
        if c.process.isRunning { kill(c.process.processIdentifier, SIGKILL) }
        await wait(for: c.process, .seconds(1))
    }

    func stopAll() async {
        await withTaskGroup(of: Void.self) { g in
            for id in lock.withLock({ Array(children.keys) }) { g.addTask { await self.stop(id) } }
        }
    }

    private func wait(for p: Process, _ time: Duration) async {
        let began = ContinuousClock.now
        while p.isRunning, began.duration(to: .now) < time { try? await Task.sleep(for: .milliseconds(50)) }
    }
}

private extension PermissionMode {
    /// As Claude Code calls it.
    var name: String {
        switch self {
        case .ask: "default"
        case .auto: "auto"
        case .bypass: "bypassPermissions"
        }
    }
}

extension Service {
    /// The user has chosen it on the phone. It counts for this chat alone and ends when the Claude app takes it over.
    func setPermissions(_ mode: PermissionMode, of id: String) {
        guard state.background?[id] != nil, let s = session(id), (s.info.permissions ?? .ask) != mode else { return }
        updateSession(id) { $0.info.permissions = mode == .ask ? nil : mode }
        log.write("session \(id): permissions \(mode.rawValue)")
        // One that does not run begins with it.
        if deps.starter.isRunning(id), !deps.starter.setPermissions(mode, of: id) { log.write("session \(id) did not take it") }
        changed()
    }

    /// Goes on until the app takes the session over, also after a restart of this service.
    func runInBackground(_ id: String) async throws(StartProblem) {
        guard let s = session(id), !deps.starter.isRunning(id) else { return }
        guard let claude = Tools.claude(configured: config.claudePath) else { throw StartProblem(.noClaude) }
        // After a crash of this service the older process may still be finishing its turn. Two would write into one conversation.
        while let p = session(id)?.process, deps.process(p.id) == p { try? await Task.sleep(for: .milliseconds(500)) }
        guard state.background?[id] != nil, !deps.starter.isRunning(id) else { return }
        try await deps.starter.run(id: id, folder: s.cwd, claude: claude, permissions: session(id)?.info.permissions ?? .ask, tuning: beginTuning(id)) { [weak self] status in
            Task { await self?.backgroundEnded(id, status) }
        }
    }

    private func backgroundEnded(_ id: String, _ status: Int32) {
        guard state.background?[id] != nil, !isStopping else { return }
        log.write("background session \(id) ended with \(status)")
    }

    func resumeBackground() {
        for id in (state.background ?? [:]).keys {
            if session(id) == nil { state.background?[id] = nil } else { wake(id) }
        }
    }

    /// Its process may have ended, for example because Claude Code crashed.
    func wake(_ id: String) {
        guard state.background?[id] != nil, !isStopping, !deps.starter.isRunning(id), !waking.contains(id) else { return }
        waking.insert(id)
        Task {
            do throws(StartProblem) { try await self.runInBackground(id) } catch { self.log.write("background session \(id) did not start: \(error.note)") }
            self.waking.remove(id)
        }
    }

    /// The user wants to go on at the Mac.
    func openOnMac(_ id: String) {
        guard let folder = state.background?[id], !waking.contains(id) else { return }
        guard !isAtWork(id) else {
            _ = systemMessage(tx("Claude is working right now. Try opening it on the Mac again when it's done.", tr: "Claude şu an çalışıyor. İşi bitince Mac'te açmayı yeniden dene."), session: id)
            return changed()
        }
        waking.insert(id)
        Task {
            state.background?[id] = nil
            let permissions = session(id)?.info.permissions
            updateSession(id) { $0.info.isInBackground = nil; $0.info.permissions = nil }
            await deps.starter.stop(id)
            do throws(StartProblem) {
                let all = await deps.starter.apps()
                try await deps.starter.open(id: id, in: all.first { $0.folder == folder })
                _ = systemMessage(tx("The chat is open in the Claude app on your Mac. Once you've written there, you can go on from here too.", tr: "Sohbet Mac'indeki Claude uygulamasında açıldı. Orada bir kez yazdıktan sonra buradan da devam edebilirsin."), session: id)
            } catch {
                log.write("session \(id) could not be opened in the app: \(error.failure.rawValue) \(error.note)")
                state.background = (state.background ?? [:]).merging([id: folder]) { $1 }
                updateSession(id) { $0.info.isInBackground = true; $0.info.permissions = permissions }
                _ = systemMessage(tx("The chat couldn't be opened in the Claude app on your Mac. You can go on from here.", tr: "Sohbet Mac'teki Claude uygulamasında açılamadı. Buradan devam edebilirsin."), session: id)
            }
            waking.remove(id)
            changed()
            wake(id)
        }
    }

    private func isAtWork(_ id: String) -> Bool {
        guard let phase = life[id]?.told?.phase else { return false }
        return ![.idle, .limited, .stopped].contains(phase)
    }
}
