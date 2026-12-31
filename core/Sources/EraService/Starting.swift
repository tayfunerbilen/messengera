import EraCore
import Foundation

/// New sessions, begun from the phone.
extension Service {
    /// macOS answers at once unless it asks the user first.
    static let askingTime: Duration = .milliseconds(1_500)
    /// How long the user has at the Mac.
    static let macPatience: Duration = .seconds(150)
    static let openingTime: Duration = .seconds(60)
    /// A session that may begin reads its first message well within this.
    static let readingTime: Duration = .seconds(8)
    /// The phone has given up by then.
    static let startLife: TimeInterval = 60

    func tellStartOptions() async {
        async let models = currentModels()
        let all = await deps.starter.apps(), projects = await deps.starter.projects(also: state.madeFolders ?? []), offered = Set(projects.map(\.id))
        let own = await deps.starter.ownAccount(claude: Tools.claude(configured: config.claudePath))
        var apps: [ClaudeApp] = []
        for a in all {
            // Also from a session that began before the plugin could name its account.
            if let account = await deps.starter.account(in: a) { learn(account, of: a) }
            apps.append(ClaudeApp(id: a.folder, name: accountName(a), chats: chats(in: a), projects: await deps.starter.used(in: a).filter(offered.contains),
                                  needsMac: needsMac(a, own) ? true : nil))
        }
        let options = StartOptions(projects: projects, apps: apps, newPlace: deps.starter.newPlace, models: await models)
        post(.startOptions(options), ttl: Self.startLife)
    }

    /// `own`: the account of `claude` itself.
    private func needsMac(_ a: ClaudeCopy, _ own: String?) -> Bool {
        guard let own else { return true }
        return state.accounts?[a.folder].map { $0 != own } ?? false
    }

    func accountName(_ a: ClaudeCopy) -> String { state.accounts?[a.folder] ?? (a.folder as NSString).lastPathComponent }

    private func chats(in a: ClaudeCopy) -> [String] {
        state.sessions.filter { $0.info.isEnabled && $0.info.isOnline }
            .filter { $0.process.flatMap { deps.starter.app(of: $0.id) }?.folder == a.folder }
            .sorted { $0.info.lastActivityAt > $1.info.lastActivityAt }.map(\.info.name)
    }

    /// A session has named the account that it uses.
    func learnAccount(_ account: String?, process: Int32?) {
        guard let account, let process, let a = deps.starter.app(of: process) else { return }
        learn(account, of: a)
    }

    private func learn(_ account: String, of a: ClaudeCopy) {
        guard !account.isEmpty, account.count <= 200, state.accounts?[a.folder] != account else { return }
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
        let project = r.projectId == nil ? nil : await deps.starter.projects(also: state.madeFolders ?? []).first { $0.id == r.projectId }?.id
        guard r.projectId == nil || project != nil else { throw StartProblem(.folder) }
        let app = try await chosenApp(r.appId), place = project ?? deps.starter.newFolderPlace
        guard try await atMac(r.id, { await self.deps.starter.canRead(place) }) else { throw StartProblem(.folderAccess) }
        // The Claude app lets a session from outside take no turn before somebody has written there at the Mac, so Claude Code runs it by itself.
        // That uses the account of `claude`; a chat for another account can only begin in the app.
        let own = await deps.starter.ownAccount(claude: Tools.claude(configured: config.claudePath))
        let usesApp = app.map { needsMac($0, own) } ?? (own == nil)
        if usesApp, let app { guard try await atMac(r.id, { await self.deps.starter.canOpen(in: app) }) else { throw StartProblem(.appAccess) } }

        let text = await words(of: r), made = project == nil ? try await deps.starter.makeFolder(r.projectName ?? "", or: text) : nil
        // The name that the user gave a new project is also what the chat is called.
        let given = project == nil ? (r.projectName ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : "", name = Self.title(given.isEmpty ? text : given)
        do throws(StartProblem) {
            try await deps.starter.create(id: r.id, name: name, folder: project ?? made ?? "", claude: Tools.claude(configured: config.claudePath))
            guard session(r.id)?.info.isEnabled == true else { throw StartProblem(.noPlugin, "the session did not report in") }
        } catch {
            if let made { deps.starter.removeIfEmpty(made) }
            heard[r.id] = nil
            throw error
        }
        // Claude tells a name only later, if at all. Until then every chat of a project would be called like its folder.
        if !text.isEmpty || !given.isEmpty { updateSession(r.id) { $0.setOwnName(name) } }
        if let made { state.madeFolders = Array(((state.madeFolders ?? []) + [made]).suffix(100)) }
        if let t = r.tuning { setTuning(t, of: r.id) }
        // From here on it is a chat like any other: the message waits until the session is open.
        if !text.isEmpty || r.attachments?.isEmpty == false {
            receive(ChatMessage(id: r.id, sessionId: r.id, author: .user, text: r.text, attachments: r.attachments ?? [], createdAt: now, voice: r.voice))
        }
        guard usesApp else {
            state.background = (state.background ?? [:]).merging([r.id: app?.folder ?? ""]) { $1 }
            updateSession(r.id) { $0.info.isInBackground = true; $0.info.permissions = r.permissions == .ask ? nil : r.permissions }
            do throws(StartProblem) {
                try await runInBackground(r.id)
                guard await isBack(r.id) else { throw StartProblem(.notOpened, "it did not come online") }
            } catch {
                state.background?[r.id] = nil
                updateSession(r.id) { $0.info.isInBackground = nil; $0.info.permissions = nil }
                await deps.starter.stop(r.id)
                throw error
            }
            return
        }
        try await deps.starter.open(id: r.id, in: app)
        guard await isBack(r.id) else { throw StartProblem(.notOpened, "it did not come online") }
        if let app, let p = session(r.id)?.process, let real = deps.starter.app(of: p.id), real.folder != app.folder {
            systemMessage(tx("This chat was opened in the account \(accountName(real)).", tr: "Bu sohbet \(accountName(real)) hesabında açıldı."), session: r.id)
        }
        Task { await self.tellIfHeld(r.id) }
    }

    /// The Claude app lets a session that was made outside of it take no turn before somebody has written there at the Mac. The message waits in line until then.
    private func tellIfHeld(_ id: String) async {
        try? await Task.sleep(for: Self.readingTime)
        guard state.inbox.contains(where: { $0.messageId == id }), session(id)?.info.isOnline == true else { return }
        systemMessage(tx("Your message is waiting. Claude only starts in a chat opened from the phone once something has been written in it on the Mac. Write something short in this chat on your Mac, and it'll read this message too.", tr: "Mesajın sırada bekliyor. Claude, telefondan açılan bir sohbete ancak Mac'inde bir kez yazılınca başlıyor. Mac'inde bu sohbete kısa bir şey yaz, sonra bu mesajı da okur."), session: id)
        changed()
    }

    /// What was said names the chat and its folder, so a voice message is written down first. Its message does not do that again.
    private func words(of r: StartRequest) async -> String {
        guard r.voice != nil, let sound = r.attachments?.first, sound.mime == VoiceNote.mime, sound.size <= Self.maxAudio else { return r.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let l = link, let data = try? await l.download(sound.id), let text = await write(down: data, name: "", context: []), !text.isEmpty else { return "" }
        heard[r.id] = text
        return text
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
        return title.isEmpty ? tx("New chat", tr: "Yeni sohbet") : title
    }

    // MARK: Sessions that begin on the Mac

    var startSettings: StartSettings { StartSettings(isAutomatic: state.startsAutomatically ?? false) }

    func change(_ s: StartSettings) {
        state.startsAutomatically = s.isAutomatic
        post(.startSettings(startSettings))
        changed()
    }
}
