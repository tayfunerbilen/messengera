import EraCore
import Foundation

/// New sessions, begun from the phone.
extension Service {
    /// macOS answers at once unless it asks the user first.
    static let askingTime: Duration = .milliseconds(1_500)
    /// How long the user has at the Mac.
    static let macPatience: Duration = .seconds(150)
    static let openingTime: Duration = .seconds(60)
    /// The phone has given up by then.
    static let startLife: TimeInterval = 60

    func tellStartOptions() async {
        async let projects = deps.starter.projects()
        let all = await deps.starter.apps()
        let options = StartOptions(projects: await projects, apps: all.map { a in ClaudeApp(id: a.folder, name: accountName(a), chats: chats(in: a)) })
        post(.startOptions(options), ttl: Self.startLife)
    }

    func accountName(_ a: ClaudeCopy) -> String { state.accounts?[a.folder] ?? (a.folder as NSString).lastPathComponent }

    private func chats(in a: ClaudeCopy) -> [String] {
        state.sessions.filter { $0.info.isEnabled && $0.info.isOnline }
            .filter { $0.process.flatMap { deps.starter.app(of: $0.id) }?.folder == a.folder }
            .sorted { $0.info.lastActivityAt > $1.info.lastActivityAt }.map(\.info.name)
    }

    /// A session has named the account that it uses.
    func learnAccount(_ account: String?, process: Int32?) {
        guard let account, !account.isEmpty, account.count <= 200, let process, let a = deps.starter.app(of: process), state.accounts?[a.folder] != account else { return }
        state.accounts = (state.accounts ?? [:]).merging([a.folder: account]) { $1 }
    }

    func start(_ r: StartRequest) {
        guard let id = UUID(uuidString: r.id)?.uuidString.lowercased(), id == r.id else { return log.write("start with a bad id ignored") }
        // The relay may bring it twice.
        if let known = starts[id] { return post(.startState(known), ttl: Self.startLife) }
        guard session(id) == nil else { return post(.startState(StartState(id: id, phase: .started)), ttl: Self.startLife) }
        tellStart(StartState(id: id, phase: .opening))
        Task {
            do throws(StartProblem) {
                try await self.begin(r)
                self.tellStart(StartState(id: id, phase: .started))
                self.log.write("session \(id) was started from the phone")
            } catch {
                self.log.write("session \(id) could not be started: \(error.failure.rawValue) \(error.note)")
                self.refuseWaiting(id)
                self.tellStart(StartState(id: id, phase: .failed, failure: error.failure))
                self.changed()
            }
        }
    }

    private func tellStart(_ s: StartState) {
        starts[s.id] = s
        post(.startState(s), ttl: Self.startLife)
    }

    private func begin(_ r: StartRequest) async throws(StartProblem) {
        let text = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let project = await deps.starter.projects().first(where: { $0.id == r.projectId }) else { throw StartProblem(.folder) }
        let app = try await chosenApp(r.appId)
        guard try await atMac(r.id, { await self.deps.starter.canRead(project.id) }) else { throw StartProblem(.folderAccess) }
        if let app { guard try await atMac(r.id, { await self.deps.starter.canOpen(in: app) }) else { throw StartProblem(.appAccess) } }

        try await deps.starter.create(id: r.id, name: Self.title(text), folder: project.id, claude: Tools.claude(configured: config.claudePath))
        guard session(r.id)?.info.isEnabled == true else { throw StartProblem(.noPlugin, "the session did not report in") }
        // From here on it is a chat like any other: the message waits until the session is open.
        if !text.isEmpty { receive(ChatMessage(id: r.id, sessionId: r.id, author: .user, text: text, createdAt: now)) }
        try await deps.starter.open(id: r.id, in: app)
        guard await isBack(r.id) else { throw StartProblem(.notOpened, "it did not come online") }
        if let app, let p = session(r.id)?.process, let real = deps.starter.app(of: p.id), real.folder != app.folder {
            systemMessage("Bu sohbet \(accountName(real)) hesabında açıldı.", session: r.id)
        }
    }

    private func chosenApp(_ id: String?) async throws(StartProblem) -> ClaudeCopy? {
        let all = await deps.starter.apps()
        guard let id else {
            // With several, the user has to say which one.
            guard all.count < 2 else { throw StartProblem(.appClosed, "none was chosen") }
            return all.first
        }
        guard let app = all.first(where: { $0.folder == id }) else { throw StartProblem(.appClosed) }
        return app
    }

    /// Does what macOS may ask the user about, and tells the phone while a window waits on the Mac.
    private func atMac(_ id: String, _ work: @escaping @Sendable () async -> Bool) async throws(StartProblem) -> Bool {
        let answer = Box<Bool?>(nil)
        Task { let r = await work(); answer.value = r }
        let began = ContinuousClock.now
        var isTold = false
        while answer.value == nil, began.duration(to: .now) < Self.macPatience {
            if !isTold, began.duration(to: .now) >= Self.askingTime {
                isTold = true
                tellStart(StartState(id: id, phase: .waitsForMac))
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        if isTold, answer.value == true { tellStart(StartState(id: id, phase: .opening)) }
        return answer.value ?? false
    }

    private func isBack(_ id: String) async -> Bool {
        let began = ContinuousClock.now
        while began.duration(to: .now) < Self.openingTime {
            if session(id)?.info.isOnline == true { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    /// The first words, up to a length that fits a list.
    static func title(_ text: String) -> String {
        let line = text.components(separatedBy: .newlines).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? text
        let words = line.split(whereSeparator: \.isWhitespace)
        var title = ""
        for w in words {
            guard title.isEmpty || title.count + w.count < 40 else { return title + "…" }
            title += (title.isEmpty ? "" : " ") + w
        }
        // An option of the command would begin with a dash.
        title = String(title.drop { $0 == "-" || $0 == "/" }.prefix(60))
        return title.isEmpty ? "Yeni sohbet" : title
    }

    // MARK: Sessions that begin on the Mac

    var startSettings: StartSettings { StartSettings(isAutomatic: state.startsAutomatically ?? false) }

    func change(_ s: StartSettings) {
        state.startsAutomatically = s.isAutomatic
        post(.startSettings(startSettings))
        changed()
    }
}
