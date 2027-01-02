import EraCore
import EraVoice
import Foundation

public struct WaitResult: Codable, Sendable, Equatable {
    /// `waiting`, `decided`, `expired`, `cancelled` or `resolvedLocally`.
    public var status: String
    public var outcome: Outcome?
}

public struct InboxMessage: Codable, Sendable, Equatable {
    public var id: String
    public var text: String
    public var requestId: String?
    /// Said in a call that still goes on: it does not wait for the end of the turn.
    public var isNow: Bool?
}

public struct InboxReply: Codable, Sendable, Equatable {
    public var messages: [InboxMessage] = []
    /// Messages handed out earlier that the user wants read before the present step is over.
    public var urgent: [String]?
    public var tuning: TuningOrder?
    var isEmpty: Bool { messages.isEmpty && urgent == nil && tuning == nil }
}

/// The one place that owns requests, sessions, chat and calls. Changes happen in synchronous steps on this actor;
/// slow work (uploads, speech, pushes) runs outside and comes back with the result.
public actor Service {
    let home: EraHome
    let deps: Dependencies
    let log: EraLog
    let policy: RingPolicy
    private let store: StateStore
    private let settings: SettingsStore

    var config = EraConfig()
    var secrets = EraSecrets()
    var state = ServiceState()
    var call: Call?
    var lastCallEndedAt: Millis = 0

    let speaker: (any SpeechMaker)?
    /// Sends the sound of the current sentence.
    var speech: Task<Void, Never>?

    /// What the user is saying right now.
    var recording: Recording?
    /// Guessing, dropping and hearing, one after the other.
    var ears: Task<Void, Never>?
    /// Listens to somebody who still talks. At most one at a time.
    var overhearing: Task<Void, Never>?
    /// How long the answers took, by the turn of the text that answers.
    var times: [Int: TurnTimes] = [:]
    /// Of the answer that is being worked on.
    var answerTimes: TurnTimes?
    /// The call that ended last, while its numbers are still open.
    var timesOf: String?
    /// Told once that its call is over.
    var refusedCall: String?

    var link: (any PhoneLink)?
    /// Being read now, so that the same question is not answered twice at once.
    var readingGit: Set<GitQuery> = []
    var readingFiles: Set<FileQuery> = []
    /// What the phone opened, by file and when it was changed.
    var sentFiles: [String: (at: Millis, file: Attachment)] = [:]
    /// Pictures behind steps that the relay has, so that a second tap does not send them again. By tool use.
    var stepPictures: [String: (at: Millis, pictures: [Attachment])] = [:]
    var channel: SecureChannel?
    /// Changes with every new pairing; work that belongs to an older link stops.
    var linkId = UUID()
    private var linkTasks: [Task<Void, Never>] = []
    private var outgoing: AsyncStream<(Message, TimeInterval)>.Continuation?
    private(set) var isLinkUp = false
    private(set) var isPhoneOnline = false
    private var isPairingRefused = false
    private var refusedSince: Millis?
    private var phoneOnlineSince: Millis = 0
    private var linkUpSince: Millis = 0
    private var linkDownSince: Millis
    private(set) var pusher: (any PushSender)?
    private var keyProblem: String?
    /// Kept apart: chat notifications can work while rings are refused.
    private var pushProblems: [Push.Kind: String] = [:]
    /// Notifications that could not reach Apple, by the id of their request or message.
    var unsentAlerts: [String: Push] = [:]
    private static let maxPushRounds = 3
    var pushProblem: String? { keyProblem ?? pushProblems[.voip] ?? pushProblems[.alert] }
    /// Why the last spoken answer could not be understood; a category, never what was said.
    var voiceProblem: String?
    private var uploading: Set<String> = []
    /// Files that are being converted. A restart of the service must not leave an ffmpeg behind.
    private var preparing: [UUID: @Sendable () -> Void] = [:]
    private var fetching: Set<String> = []
    /// Never the same number twice, so late work of one call cannot touch another.
    var generations = 0
    var showing: Showing?
    var showRuns = 0
    var actingRuns = 0
    /// The user spoke while these moved the screen.
    var cutActing: Set<Int> = []
    /// Reads the screen for the session, one order after the other.
    var gathering: Task<Void, Never>?
    /// Shows that are over and still let go of their simulator.
    var stoppingShow: Task<Void, Never>?
    /// Moves simulators for the sessions.
    let simulatorTool: SimulatorTool
    /// The conversation hears what can be shown.
    var telling: Task<Void, Never>?
    /// Calls that are over while their last words are still being understood.
    var leaving: [Int: Call] = [:]
    /// The last long talk that broke off with its call.
    var unfinished: Unfinished?
    /// When the session's latest turn began.
    var workingSince: [String: Millis] = [:]
    /// The session whose account for calls is being written, and when each is looked at next.
    var briefing: String?
    var briefNext: [String: Millis] = [:]
    /// What each session does now, see Presence.swift.
    var life: [String: Life] = [:]
    var window = WindowWatch()
    /// Of the last activity.
    var lastRev: Int64 = 0
    /// How it goes with the sessions that the phone has started since the service runs.
    var starts: [String: StartState] = [:]
    /// Sessions in the background that are being started or handed over.
    var waking: Set<String> = []
    var isStopping = false
    /// Voice messages that were written down before their chat was there, by the id of the message.
    var heard: [String: String] = [:]
    /// Messages the user wants read now, until the session has been told.
    private var urgent: Set<String> = []
    /// Orders that a session has got and not confirmed yet.
    var givenTunings: [String: String] = [:]
    var modelsReadAt: Millis?
    /// When the phone asked last, and when Claude Code answered last.
    var usageAskedAt, usageReadAt: Millis?
    var isReadingUsage = false
    /// What the widgets of the phone know, see Glances.swift.
    var glanceNews = GlanceNews()
    var glanceUsageAt: Millis?
    var modelReading: Task<ModelOptions?, Never>?
    /// Requests that are being made, by the id that the caller gave them.
    private var making: [String: (task: Task<String, any Error>, callers: Int)] = [:]
    /// When Claude last wrote to each chat, and when the phone last made a sound for it.
    private var replies: [String: (at: Millis, soundAt: Millis)] = [:]

    private struct Waiter { let id: UUID; let requestId: String; let deadline: Millis; let done: CheckedContinuation<WaitResult, Never> }
    private struct InboxWaiter { let id: UUID; let sessionId: String; let deadline: Millis; let done: CheckedContinuation<InboxReply, Never> }
    private var waiters: [Waiter] = []
    private var inboxWaiters: [InboxWaiter] = []
    /// Last sign of life per session.
    var contact: [String: Millis] = [:]
    private var namesCheckedAt: [String: Millis] = [:]
    private var nameLookups: [String: Task<Void, Never>] = [:]
    /// Sessions whose name came from Claude Code, which beats every other source.
    private var hasName: Set<String> = []

    private var timer: Task<Void, Never>?
    private(set) var lastTick: Millis
    let startedAt: Millis

    static let requestLife: Millis = 24 * 3_600_000
    /// What the user wrote or said waits this long for a session that is closed.
    static let inboxLife: Millis = 7 * 86_400_000
    /// A picture or a voice message on its way here. Later messages wait behind it, because "fix this" means nothing without its picture.
    static let fileLimit: Millis = 90_000
    /// Writing down a long voice message on a busy Mac.
    static let voiceLimit: Millis = 180_000
    static let offlineGrace: Millis = 60_000
    /// A plugin that says nothing for this long is gone, even if it never said goodbye.
    static let silenceLimit: Millis = 180_000
    static let handoutLimit: Millis = 120_000
    /// An answer older than this may have a newer one right behind it. The phone offers to change an answer 5 s after it was given;
    /// this has to stay below that, with room for clocks that differ a little, and above the time that Face ID and the way here take.
    static let staleDecision: Millis = 4_000
    static let holdTime: Millis = 2_000
    /// The relay client asks for a sign of life every 20 s and waits 8 s for it: until then a dead connection looks alive.
    static let deadLinkTime: Millis = 30_000

    public init(home: EraHome, dependencies: Dependencies, log: EraLog, policy: RingPolicy = RingPolicy()) throws {
        self.home = home; self.deps = dependencies; self.log = log; self.policy = policy
        simulatorTool = SimulatorTool(dependencies)
        store = StateStore(url: home.state)
        settings = SettingsStore(home: home)
        speaker = dependencies.makeSpeaker(home, log)
        startedAt = dependencies.now()
        lastTick = startedAt
        linkDownSince = startedAt
        (config, secrets) = try settings.load()
        let (loaded, damaged) = store.load()
        state = loaded
        if let damaged { log.write("state.json was damaged; kept as \(damaged), starting empty") }
    }

    var now: Millis { deps.now() }

    // MARK: Start and stop

    public func start() {
        for f in (try? FileManager.default.contentsOfDirectory(at: home.temp, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: f)
        }
        removeUnusedFiles()
        followLanguage()
        loadPusher()
        attachLink()
        if let id = state.currentCallId {
            log.write("call \(id) was cut by a restart")
            post(.callEnd(CallEnd(callId: id, reason: .failed)), ttl: 3_600)
            state.currentCallId = nil
        }
        for i in state.sessions.indices {
            let s = state.sessions[i]
            // What it does, its plugin says again as soon as it is back. Until then only its process tells whether it lives.
            state.sessions[i].info.isWorking = nil
            if let p = s.process { life[s.info.id] = Life(process: p, quietSince: now + Self.returnTime) }
            // Older versions did not say why.
            if s.hasPlugin { state.sessions[i].setAway(s.info.isOnline ? nil : s.away?.reason ?? .closed, at: s.offlineSince ?? now) }
        }
        // Sessions get time to come back after a restart of the service.
        for i in state.sessions.indices where state.sessions[i].offlineSince != nil { state.sessions[i].offlineSince = now }
        for i in state.requests.indices where state.requests[i].needsWaiter { state.requests[i].waiterGoneSince = now }
        if state.phone != nil { sendSnapshot() }
        resumeBackground()
        log.write("service started, \(state.requests.filter { $0.request.status.isOpen }.count) open requests")
        changed()
    }

    public func stop() async {
        timer?.cancel(); timer = nil
        isStopping = true
        let cut = (state.background ?? [:]).keys.filter(isAtWork)
        state.cut = cut.isEmpty ? nil : Dictionary(uniqueKeysWithValues: cut.map { ($0, now) })
        // While the service still answers, so that they can say goodbye.
        await deps.starter.stopAll()
        preparing.values.forEach { $0() }
        for c in leaving.values { settleTold(c) }
        saveWhatIsWritten()
        if let c = call {
            settleTold(c)
            finishCall(c.id, reason: .failed, tell: true)
        }
        waiters.forEach { $0.done.resume(returning: WaitResult(status: "waiting")) }
        waiters = []
        inboxWaiters.forEach { $0.done.resume(returning: InboxReply()) }
        inboxWaiters = []
        save()
        deps.keepAwake(false)
        // Lets the last messages reach the relay client, which keeps them on disk.
        try? await Task.sleep(for: .milliseconds(200))
        // The relay has deleted what arrived until now, so it has to be stored before the link is let go.
        await link?.stop()
        try? await Task.sleep(for: .milliseconds(50))
        await stoppingShow?.value
        await simulatorTool.stop()
        await detachLink()
        await deps.coolDown()
    }

    private func removeUnusedFiles() {
        let used = Set((state.requests.flatMap(\.files) + state.messages.flatMap(\.files)).flatMap(\.localNames))
        for f in (try? FileManager.default.contentsOfDirectory(atPath: home.files.path)) ?? [] where !used.contains(f) {
            try? FileManager.default.removeItem(at: home.files.appendingPathComponent(f))
        }
        briefs.keep(only: Set(state.sessions.map(\.info.id)))
        // A session may look at a picture again days later.
        let old = Date(timeIntervalSinceNow: -30 * 86_400)
        for f in (try? FileManager.default.contentsOfDirectory(at: home.inbox, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            if let at = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, at < old { try? FileManager.default.removeItem(at: f) }
        }
    }

    func save() {
        do { try store.save(state) } catch { log.write("state.json could not be written: \(error)") }
    }

    /// Call after every change: saves, keeps the Mac awake if needed, and plans the next timed step.
    func changed() {
        state.prune(now: now)
        followCard()
        save()
        followView()
        tellWork()
        tellGlance()
        deps.keepAwake(mustStayAwake())
        reschedule()
    }

    private func loadPusher() {
        pushProblems = [:]
        do { pusher = try deps.makePusher(config, secrets); keyProblem = nil }
        catch { pusher = nil; keyProblem = "\(error)"; log.write("APNs key is not usable") }
    }

    // MARK: Link

    private func attachLink() {
        guard let pairing = secrets.pairing else { return }
        do {
            let l = try deps.makeLink(pairing, home.relayState(room: pairing.room)) { [log] in log.write($0) }
            channel = try pairing.channel(role: .mac)
            let id = UUID()
            linkId = id; link = l
            let (stream, out) = AsyncStream.makeStream(of: (Message, TimeInterval).self)
            outgoing = out
            linkTasks = [
                Task { [log] in
                    for await (m, ttl) in stream {
                        do { try await l.send(m, ttl: ttl) } catch { log.write("message could not be sent: \(error)") }
                    }
                },
                Task { [weak self] in
                    for await e in l.events { await self?.handle(e, from: id) }
                },
            ]
            Task { await l.start() }
            for r in state.requests where r.request.status.isOpen && !r.isPublished { publish(r.request.id) }
            for m in state.messages where !m.isPublished { publish(m.message.id) }
            fetching = []
            for i in state.messages.indices where state.messages[i].isArriving == true {
                state.messages[i].arrivesBy = now + Self.fileLimit
                fetch(state.messages[i].message.id)
            }
        } catch { log.write("pairing data is not usable: \(error)") }
    }

    private func detachLink() async {
        let old = link
        link = nil; channel = nil; linkId = UUID()
        outgoing?.finish(); outgoing = nil
        linkTasks.forEach { $0.cancel() }
        linkTasks = []
        isLinkUp = false; isPhoneOnline = false; isPairingRefused = false; refusedSince = nil
        await old?.stop()
    }

    /// Messages leave in exactly the order of these calls.
    func post(_ m: Message, ttl: TimeInterval = 7 * 86_400) { outgoing?.yield((m, ttl)) }

    private func handle(_ e: RelayEvent, from id: UUID) {
        guard id == linkId else { return }
        switch e {
        case .connected:
            isLinkUp = true; linkUpSince = now; isPairingRefused = false; refusedSince = nil
            // Without the relay nothing could arrive.
            for i in state.messages.indices { state.messages[i].arrivesBy = state.messages[i].arrivesBy.map { max($0, now + Self.fileLimit) } }
            // A newer decision may have waited at the relay.
            for i in (state.heldDecisions ?? []).indices { state.heldDecisions![i].until = max(state.heldDecisions![i].until, now + policy.pauseAfterConnect) }
            log.write("relay connected")
            sendUnsentAlerts()
        case .disconnected:
            if isLinkUp { linkDownSince = now }
            isLinkUp = false; isPhoneOnline = false
            log.write("relay disconnected")
            callLost()
        case .peer(let online):
            if online, !isPhoneOnline { phoneOnlineSince = now }
            isPhoneOnline = online
            if online { callFound() } else { callLost() }
        case .unauthorized:
            if !isPairingRefused { log.write("relay refuses the pairing") }
            if isLinkUp { linkDownSince = now }
            isPairingRefused = true; isLinkUp = false
            refusedSince = now
            // Knocking every few seconds would only trip the relay's limit; `tick` tries again later.
            let l = link
            Task { await l?.stop() }
        case .message(let m):
            receive(m)
        case .stored: break
        case .refused(let envelope, let why): log.write("the relay will not deliver \(envelope): \(why)")
        }
        reschedule()
    }

    private func receive(_ m: Message) {
        if case .hello(let h) = m { return hello(h) }
        guard state.phone != nil else { return log.write("message before hello ignored") }
        state.phone?.lastSeenAt = now
        callFound()
        switch m {
        case .syncRequest: sendSnapshot()
        case .decision(let d): receive(d)
        case .chat(let c): receive(c)
        case .chatChange(let c): receive(c)
        case .chatUrgent(let u): readNow(u)
        case .callRequest(let r): phoneCalls(r)
        case .callAnswer(let r): phoneAnswered(r.callId)
        case .callUtterance(let u): phoneSpoke(u)
        case .callEnd(let e): phoneEnded(e)
        case .startQuery: Task { await self.tellStartOptions() }
        case .start(let r): start(r)
        case .startSettings(let s): change(s)
        case .openOnMac(let r): openOnMac(r.sessionId)
        case .stepQuery(let q): tellStep(q)
        case .gitQuery(let q): tellGit(q)
        case .fileQuery(let q): tellFiles(q)
        case .setTuning(let c): setTuning(c.tuning, of: c.sessionId)
        case .modelQuery: Task { await self.tellModels() }
        case .usageQuery: Task { await self.tellUsage() }
        case .setPermissions(let c): setPermissions(c.permissions, of: c.sessionId)
        case .cardTokens(let t): receive(t)
        case .hello, .snapshot, .session, .request, .callRing, .callSay, .callSpeech, .callHint, .callLive, .callWork, .receipt, .activity, .startOptions, .startState, .steps, .stepPreview, .stepDetail, .gitReport, .fileReport, .modelOptions, .usageReport, .glance: break
        case .callAudio(let v): phoneSpeaks(v)
        case .callStats(let s): phoneTells(s)
        case .callShow(let s): phoneShows(s)
        }
    }

    private func hello(_ h: PhoneHello) {
        if var p = state.phone {
            guard p.hello.tapKey == h.tapKey, p.hello.biometricKey == h.biometricKey, p.hello.bundleId == h.bundleId else {
                return log.write("WARNING: hello with other keys ignored")
            }
            if p.hello.voipToken != h.voipToken || p.hello.pushEnvironment != h.pushEnvironment { p.workingEnvironment = nil }
            var h = h
            // An app that a ring has just started does not know its alert token yet. Without both tokens the phone wants no pushes.
            if h.alertToken == nil, h.voipToken != nil { h.alertToken = p.hello.alertToken }
            if p.hello.voipToken != h.voipToken { pushProblems[.voip] = nil }
            if p.hello.alertToken != h.alertToken { pushProblems[.alert] = nil }
            if h.alertToken == nil, h.voipToken == nil { p.card = nil }
            p.hello = h; p.lastSeenAt = now
            state.phone = p
        } else {
            state.phone = PairedPhone(hello: h, pairedAt: now, lastSeenAt: now)
            log.write("phone paired")
        }
        followLanguage()
        callFound()
        sendSnapshot()
        changed()
    }

    /// The phone has the say. Without one it is the language of this Mac.
    /// A call ends in the language in which it was answered: what was asked, what is heard and what counts as a yes have to fit each other.
    func followLanguage() {
        // Tests give their own.
        guard Language.override == nil, call?.phase != .active else { return }
        let chosen = state.phone?.language
        Language.process = chosen ?? .system
        var manner = state.phone?.hello.manner ?? Manner()
        // Whoever left the name open is called as on their Mac.
        if manner.name == nil { manner = Manner(name: deps.ownName, style: manner.style) }
        Manner.process = manner
        if chosen != home.writtenLanguage { if let chosen { try? SafeFile.write(Data(chosen.rawValue.utf8), to: home.languageFile) } else { try? FileManager.default.removeItem(at: home.languageFile) } }
    }

    /// The relay takes 256 KB per envelope and base64 adds a third.
    static let maxMessageBytes = 170_000

    private func sendSnapshot() {
        let open = state.requests.filter { $0.isPublished && $0.request.status.isOpen }.map(\.request)
        var closed = state.requests.filter { $0.isPublished && !$0.request.status.isOpen }
            .sorted { ($0.closedAt ?? 0) > ($1.closedAt ?? 0) }.prefix(20).map(\.request)
        var messages = Array(state.messages.filter(\.isPublished).map(\.message).suffix(200))
        var s = Snapshot(macName: macName, sessions: state.sessions.map { wire($0, inSnapshot: true) }, requests: open + closed, messages: messages, voices: speaker?.voices, starts: startSettings)
        func fits() -> Bool { ((try? EraJSON.encode(Message.snapshot(s)).count) ?? .max) <= Self.maxMessageBytes }
        while !fits(), !closed.isEmpty || !messages.isEmpty {
            if messages.count > 20 || closed.isEmpty { messages.removeFirst(max(1, messages.count / 3)) } else { closed.removeLast() }
            s.requests = open + closed; s.messages = messages
        }
        if fits() { return post(.snapshot(s)) }
        // Many long open requests: send them one by one.
        s.requests = []
        post(.snapshot(s))
        open.forEach { post(.request($0)) }
    }

    var macName: String { config.macName ?? Host.current().localizedName ?? "Mac" }

    // MARK: Requests

    func index(_ id: String) -> Int? { state.requests.firstIndex { $0.request.id == id } }
    func openRequest(_ id: String) -> StoredRequest? {
        index(id).map { state.requests[$0] }.flatMap { $0.request.status.isOpen && $0.request.expiresAt > now ? $0 : nil }
    }

    /// - Parameter grace: overrides the time before the first ring.
    public func createRequest(_ i: RequestInput, fromPlugin: Bool, needsWaiter: Bool = false, grace: Millis? = nil) async throws -> String {
        guard let id = i.requestId else { return try await makeRequest(i, fromPlugin: fromPlugin, needsWaiter: needsWaiter, grace: grace) }
        try Self.check(id)
        // The caller did not get our first answer.
        if let r = index(id).map({ state.requests[$0].request }) {
            guard r.sessionId == i.sessionId else { throw EraFailure(tx("This id belongs to another chat.", tr: "Bu kimlik başka bir sohbete ait.")) }
            return id
        }
        let task = making[id]?.task ?? Task { try await makeRequest(i, fromPlugin: fromPlugin, needsWaiter: needsWaiter, grace: grace) }
        making[id] = (task, (making[id]?.callers ?? 0) + 1)
        return try await withTaskCancellationHandler {
            defer { making[id] = nil }
            return try await task.value
        } onCancel: { Task { await callerLeft(id) } }
    }

    /// Whoever asked twice may have given up only the first time.
    private func callerLeft(_ id: String) {
        guard let m = making[id] else { return }
        making[id]?.callers -= 1
        if m.callers <= 1 { m.task.cancel() }
    }

    /// Ids made by a caller become names in the chat and at the relay.
    private static func check(_ id: String) throws {
        guard id.wholeMatch(of: /[A-Za-z0-9-]{8,64}/) != nil else { throw EraFailure(tx("Invalid id.", tr: "Geçersiz kimlik.")) }
    }

    private func makeRequest(_ i: RequestInput, fromPlugin: Bool, needsWaiter: Bool, grace: Millis?) async throws -> String {
        guard !i.sessionId.isEmpty, i.kind != .talk else { throw EraFailure(tx("sessionId can't be empty.", tr: "sessionId boş olamaz.")) }
        guard (i.images ?? []).isEmpty else { throw EraFailure(Self.noPaths) }
        if i.live == true { try await checkLive(i.sessionId) }
        let handed = i.files ?? [], home = home
        let files = handed.isEmpty ? [] : try await prepare { try await Attachments.prepare(handed, home: home) }
        let wasOn = session(i.sessionId)?.info.isEnabled
        touch(i.sessionId, cwd: i.cwd, plugin: fromPlugin, name: nil)
        await refreshName(i.sessionId, wait: true)
        do {
            // Who asked may be gone by now. The phone must not ring for an answer that nobody waits for.
            try Task.checkCancellation()
            if fromPlugin, wasOn == true, session(i.sessionId)?.info.isEnabled == false { throw EraFailure(tx("Calls were turned off for this chat.", tr: "Bu sohbette aramalar kapatıldı.")) }
        } catch {
            Attachments.remove(files, home: home)
            throw error
        }
        let name = session(i.sessionId)?.info.name ?? Self.folder(i.cwd)

        let t = RequestTexts(i, sessionName: name)
        // Every question and every option counts: "No, delete all of it" is dangerous even below a harmless question.
        let asked = ([t.prompt] + (i.questions ?? []).map(\.id)).joined(separator: "\n")
        let yesLabel = (i.choices ?? []).isEmpty && (i.questions ?? []).isEmpty ? RequestTexts.yesLabel(i.yesLabel) : nil
        let options = ((i.choices ?? []) + (i.questions ?? []).flatMap { $0.choices ?? [] }).map { "\($0.label) \($0.detail ?? "")" } + [yesLabel].compactMap { $0 }
        var risk = deps.assessRisk(RiskInput(kind: i.kind, toolName: i.toolName, toolInput: i.toolInput, detail: i.detail ?? t.detail,
                                             prompt: asked, summary: ([t.summary] + options).joined(separator: "\n"), requested: i.risk))
        // Not for a question that asks for leave to nothing: `assessRisk` sees to that.
        // "I need to delete the tables" may stand in an earlier message of the same turn, above a mere "Should I go on?".
        if i.kind == .stopped, let words = lastWords(i.sessionId, since: workingSince[i.sessionId] ?? 0) {
            risk = max(risk, deps.assessRisk(RiskInput(kind: .stopped, detail: words + "\n\n" + (i.detail ?? ""), prompt: asked, summary: words)))
        }
        // Callers may raise it, never lower it. A cut detail hides something, so it is never "low".
        if let r = i.risk { risk = max(risk, r) }
        if (t.detail?.count ?? 0) > RequestTexts.maxDetail { risk = max(risk, .medium) }

        let at = now
        let questions = (i.questions ?? []).map {
            Question(id: $0.id, header: $0.header, choices: RequestInput.choices($0.choices), allowsMultiple: $0.allowsMultiple ?? false)
        }
        let request = EraRequest(id: i.requestId ?? UUID().uuidString.lowercased(), sessionId: i.sessionId, sessionName: name, kind: i.kind, risk: risk, title: t.title, summary: t.summary,
                                 prompt: t.prompt, detail: t.detail, newDetail: t.newDetail, toolName: i.toolName, choices: RequestInput.choices(i.choices),
                                 questions: questions, yesLabel: risk == .high ? nil : yesLabel, createdAt: at, expiresAt: at + Self.requestLife, isLive: i.live == true ? true : nil)
        guard ((try? EraJSON.encode(Message.request(request)).count) ?? .max) <= Self.maxMessageBytes else {
            Attachments.remove(files, home: home)
            throw EraFailure(tx("The question is too long. Shorten the summary or the options.", tr: "Soru çok uzun; özeti ya da seçenekleri kısalt."))
        }
        var r = StoredRequest(request: request, files: files, isFromPlugin: fromPlugin, needsWaiter: needsWaiter)
        r.waiterGoneSince = needsWaiter ? at : nil
        r.outlives = i.outlives
        r.shownAt = stamp(i.sessionId)
        let asks = i.kind != .stopped || [i.prompt, i.detail, i.summary].contains { $0.map(deps.needsAnswer) ?? false }
        r.ringAt = policy.firstRing(kind: i.kind, createdAt: at, asksSomething: asks).map { first in grace.map { at + $0 } ?? first }
        if i.kind == .stopped {
            if r.ringAt != nil, i.quiet == true || isPutOff(i.sessionId) { r.ringAt = nil; r.isPutOff = true }
            // The session moved on, so its older "I stopped" is history.
            for old in state.requests where old.request.sessionId == i.sessionId && old.request.kind == .stopped && old.request.status.isOpen {
                close(old.request.id, as: .cancelled)
            }
        }
        state.requests.append(r)
        log.write("request \(request.id) \(i.kind.rawValue) risk=\(risk.rawValue)")
        changed()
        publish(request.id)
        return request.id
    }

    static var noPaths: String { tx("The service doesn't open files itself. Use the era command.", tr: "Servis dosyaları kendisi açmaz; era komutunu kullan.") }

    public func message(sessionId: String, cwd: String, text: String, files handed: [HandedFile] = [], fromPlugin: Bool) async throws -> String {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty || !handed.isEmpty else { throw EraFailure(tx("The message can't be empty.", tr: "Mesaj boş olamaz.")) }
        let home = home
        let files = handed.isEmpty ? [] : try await prepare { try await Attachments.prepare(handed, home: home) }
        touch(sessionId, cwd: cwd, plugin: fromPlugin, name: nil)
        Task { await refreshName(sessionId, wait: false) }
        return add(body, files: files, session: sessionId, isQuiet: false)
    }

    /// `place`: among several that are added at once. The phone sorts by time.
    private func add(_ text: String, files: [LocalFile], session: String, isQuiet: Bool, place: Int = 0, id: String? = nil) -> String {
        let m = ChatMessage(id: id ?? UUID().uuidString.lowercased(), sessionId: session, author: .agent, text: RequestTexts.cut(text, ChatMessage.maxText), createdAt: stamp(session) + Millis(place))
        state.messages.append(StoredMessage(message: m, files: files, isPublished: false, isQuiet: isQuiet))
        changed()
        publish(m.id)
        return m.id
    }

    /// Off this actor: a video takes a minute. `outlivesCaller`: goes on when the client that asked is gone.
    private func prepare<T: Sendable>(outlivesCaller: Bool = false, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let id = UUID(), task = Task.detached(operation: work)
        preparing[id] = { task.cancel() }
        defer { preparing[id] = nil }
        if outlivesCaller { return try await task.value }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    struct FilesReply: Codable, Sendable, Equatable { var messageIds: [String]; var refused: [RefusedFile] }

    /// What Claude handed over in the session. `isHere`: the user reads on the phone now; otherwise it arrives without a sound.
    func files(_ handed: [HandedFile], sessionId: String, cwd: String, text: String?, isHere: Bool) async throws -> FilesReply {
        guard session(sessionId)?.info.isEnabled == true else { throw EraFailure(tx("Calls are off for this chat.", tr: "Bu sohbette aramalar kapalı.")) }
        guard !handed.isEmpty else { throw EraFailure(tx("No file was chosen.", tr: "Dosya seçilmedi.")) }
        touch(sessionId, cwd: cwd, plugin: true, name: nil)
        let home = home, phone = state.phone?.pairedAt
        // Handed over is handed over, also when the session ends right after it.
        let (files, refused) = try await prepare(outlivesCaller: true) { try await Attachments.take(handed, home: home) }
        Task { await refreshName(sessionId, wait: false) }
        do {
            guard !files.isEmpty else { throw Attachments.failure(refused) }
            // Much can happen during a minute.
            guard session(sessionId)?.info.isEnabled == true else { throw EraFailure(tx("Calls were turned off for this chat.", tr: "Bu sohbette aramalar kapatıldı.")) }
            guard state.phone?.pairedAt == phone else { throw EraFailure(tx("Another phone was paired in the meantime.", tr: "Telefonla eşleştirme bu sırada değişti.")) }
        } catch {
            Attachments.remove(files, home: home)
            throw error
        }
        updateSession(sessionId) { $0.info.lastActivityAt = now }
        let isQuiet = isHere ? !sounds(sessionId) : true
        var ids: [String] = []
        for start in stride(from: 0, to: files.count, by: Attachments.maxCount) {
            var some = Array(files[start..<min(start + Attachments.maxCount, files.count)])
            for i in some.indices { some[i].number = i + 1 }
            let words = start == 0 ? text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" : ""
            ids.append(add(words, files: some, session: sessionId, isQuiet: isQuiet || start > 0, place: start))
        }
        log.write("\(files.count) files for \(ids.count) messages, \(refused.count) refused")
        return FilesReply(messageIds: ids, refused: refused)
    }

    /// What Claude answered to someone who writes from the phone. A turn may end just after `/callme off`: then it stays on the Mac.
    /// The phone makes a sound for the first words of an answer, and for the end of a turn unless one was just heard.
    func reply(sessionId: String, cwd: String, text: String, isLast: Bool = false, id: String? = nil) async throws -> String {
        if let id, try isKnown(id, session: sessionId) { return id }
        guard session(sessionId)?.info.isEnabled == true else { throw EraFailure(tx("Calls are off for this chat.", tr: "Bu sohbette aramalar kapalı.")) }
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { throw EraFailure(tx("The message can't be empty.", tr: "Mesaj boş olamaz.")) }
        // Nothing may wait from here on: asked twice at the same time, there is still one bubble.
        touch(sessionId, cwd: cwd, plugin: true, name: nil)
        Task { await refreshName(sessionId, wait: false) }
        if isLast { turnEnds(with: body, session: sessionId, isNote: false) }
        return add(body, files: [], session: sessionId, isQuiet: !sounds(sessionId, isLast: isLast), id: id)
    }

    /// The caller did not get our first answer and says it again.
    private func isKnown(_ id: String, session: String) throws -> Bool {
        try Self.check(id)
        guard let m = state.messages.first(where: { $0.message.id == id })?.message else { return false }
        guard m.sessionId == session else { throw EraFailure(tx("This id belongs to another chat.", tr: "Bu kimlik başka bir sohbete ait.")) }
        return true
    }

    private func sounds(_ sessionId: String, isLast: Bool = false) -> Bool {
        let last = replies[sessionId] ?? (at: 0, soundAt: 0)
        let isFirst = last.at < workingSince[sessionId] ?? 0 || now - last.at >= Self.quietAfter
        let sounds = isFirst && now - last.soundAt >= Self.quietAfter || isLast && now - last.soundAt >= Self.endQuietAfter
        replies[sessionId] = (at: now, soundAt: sounds ? now : last.soundAt)
        return sounds
    }

    /// Something about the session that Claude did not write: "You've reached your usage limit." It asks nothing, but the user has to know.
    /// `isUrgent`: something on the Mac waits for them, so it is heard also right after other words.
    func note(sessionId: String, cwd: String, text: String, isUrgent: Bool = false, id given: String? = nil) async throws -> String {
        if let given, try isKnown(given, session: sessionId) { return given }
        guard session(sessionId)?.info.isEnabled == true else { throw EraFailure(tx("Calls are off for this chat.", tr: "Bu sohbette aramalar kapalı.")) }
        let body = RequestTexts.cut(text.trimmingCharacters(in: .whitespacesAndNewlines), 300)
        guard !body.isEmpty else { throw EraFailure(tx("The message can't be empty.", tr: "Mesaj boş olamaz.")) }
        touch(sessionId, cwd: cwd, plugin: true, name: nil)
        Task { await refreshName(sessionId, wait: false) }
        turnEnds(with: body, session: sessionId, isNote: true)
        let id = systemMessage(body, session: sessionId, id: given)
        // The last words of the turn may have made a sound a moment ago.
        let isHeard = now - (replies[sessionId]?.soundAt ?? 0) < 10_000
        alert(title: session(sessionId)?.info.name ?? "Messengera", body: body, sessionId: sessionId, collapseId: id, kind: .message, urgency: isUrgent ? .urgent : isHeard ? .quiet : .normal)
        changed()
        return id
    }
    private static let quietAfter: Millis = 60_000
    /// "Let me check" made a sound; the answer some seconds later has to make one too.
    private static let endQuietAfter: Millis = 8_000

    /// Uploads attachments, then tells the phone. Retries while the relay is away; works for requests and chat messages.
    private func publish(_ id: String) {
        guard link != nil, uploading.insert(id).inserted else { return }
        let lid = linkId
        Task { await self.runPublish(id, link: lid) }
    }

    private func pendingFiles(_ id: String) -> [LocalFile]? {
        if let i = index(id) { return state.requests[i].request.status.isOpen && !state.requests[i].isPublished ? state.requests[i].files : nil }
        return state.messages.first { $0.message.id == id && !$0.isPublished }?.files
    }
    private func setFiles(_ id: String, _ change: (inout [LocalFile]) -> Void) {
        if let i = index(id) { change(&state.requests[i].files) }
        else if let i = state.messages.firstIndex(where: { $0.message.id == id }) { change(&state.messages[i].files) }
    }

    /// True when the user has to know. Without its still picture a video is as good as before.
    private func drop(_ part: LocalFile.Part, _ id: String, _ f: LocalFile) -> Bool {
        guard part == .itself else {
            setFiles(id) { all in for i in all.indices where all[i].file == f.file { all[i].posterFile = nil } }
            if let poster = f.posterFile { try? FileManager.default.removeItem(at: home.files.appendingPathComponent(poster)) }
            return false
        }
        setFiles(id) { $0.removeAll { $0.file == f.file } }
        Attachments.remove([f], home: home)
        return true
    }

    private func runPublish(_ id: String, link lid: UUID) async {
        defer { if lid == linkId { uploading.remove(id) } }
        var wait = deps.uploadRetry, lost = 0
        while lid == linkId, let l = link, let next = pendingFiles(id)?.first(where: { $0.missing != nil }), let (part, file) = next.missing {
            guard let data = try? Data(contentsOf: home.files.appendingPathComponent(file)) else {
                if drop(part, id, next) { lost += 1 }
                continue
            }
            do {
                let blob = try await l.upload(data)
                guard lid == linkId else { return }
                setFiles(id) { f in
                    guard let i = f.firstIndex(where: { $0.file == next.file }) else { return }
                    if part == .itself { f[i].blobId = blob } else { f[i].posterBlobId = blob }
                }
                save()
            } catch RelayError.http(let code) where (400..<500).contains(code) && ![401, 408, 429].contains(code) || code == 507 {
                log.write("upload refused with \(code)")
                if drop(part, id, next) { lost += 1 }
            } catch {
                try? await Task.sleep(for: .seconds(wait))
                wait = min(wait * 2, 30)
            }
        }
        guard lid == linkId, let files = pendingFiles(id) else { return }
        let attachments = files.compactMap(\.attachment)
        let sid = index(id).map { state.requests[$0].request.sessionId } ?? state.messages.first { $0.message.id == id }?.message.sessionId
        let lostWords = lost == 1 ? tx("A file couldn't be sent. You can look at it on the Mac.", tr: "Bir dosya gönderilemedi; Mac'te bakabilirsin.")
            : tx("\(lost) files couldn't be sent. You can look at them on the Mac.", tr: "\(lost) dosya gönderilemedi; Mac'te bakabilirsin.")
        if let i = index(id) {
            state.requests[i].request.attachments = attachments
            state.requests[i].isPublished = true
            let r = state.requests[i].request
            // The request card shows the attachments; the chat line only refers to it.
            let m = ChatMessage(sessionId: r.sessionId, author: .agent, text: [r.summary, r.prompt].filter { !$0.isEmpty }.joined(separator: "\n\n"), requestId: r.id,
                                createdAt: state.requests[i].shownAt ?? r.createdAt)
            state.messages.append(StoredMessage(message: m))
            if let s = session(r.sessionId) { post(.session(wire(s))) }
            post(.request(r))
            post(.chat(m))
            alert(state.requests[i])
        } else if let i = state.messages.firstIndex(where: { $0.message.id == id }) {
            state.messages[i].message.attachments = attachments
            state.messages[i].isPublished = true
            Attachments.remove(state.messages[i].files, home: home)
            state.messages[i].files = []
            let isGone = state.messages[i].message.text.isEmpty && attachments.isEmpty
            let m = state.messages[i].message, s = session(m.sessionId), isQuiet = state.messages[i].isQuiet ?? false
            if let s { post(.session(wire(s))) }
            // An empty bubble would say nothing; the line below does.
            if isGone { state.messages.remove(at: i) } else { post(.chat(m)) }
            alert(title: s?.info.name ?? "Messengera", body: isGone ? lostWords : m.text.isEmpty ? attachments.summary : m.text, sessionId: m.sessionId, collapseId: m.id, kind: .message, urgency: isQuiet ? .quiet : .normal)
        }
        if lost > 0, let sid { systemMessage(lostWords, session: sid) }
        changed()
        tick()
    }

    /// The only way a request leaves `open`. `isProven`: Face ID signed the outcome.
    @discardableResult
    func close(_ id: String, as status: RequestStatus, outcome: Outcome? = nil, note: String? = nil, decisionId: String? = nil,
               spoken: Bool = false, isProven: Bool = false) -> Bool {
        guard let i = index(id), state.requests[i].request.status.isOpen, status != .open else { return false }
        // While their last words are being understood, everything told so far comes along with those.
        if !spoken, let c = call, c.requestId == id, c.ending == nil, !(c.isBusy && c.isListening), status == .decided || !isTalkingOn(c) {
            keep(c.aside, for: id)
            call?.aside = nil
        }
        var outcome = outcome
        // Words that came with a "no" or a note can still sound like an order to do the risky thing.
        if state.requests[i].request.risk == .high, !isProven, !spoken, state.requests[i].request.kind != .stopped, let o = outcome, o.verdict == .deny || o.verdict == .instruct,
           let t = o.text, !inEveryLanguage(ApprovalNote.text).contains(where: t.contains), RiskPolicy.isRiskyInstruction(t) {
            outcome?.text = t + " " + ApprovalNote.text
        }
        state.requests[i].request.status = status
        state.requests[i].request.outcome = outcome.map(RequestTexts.describe) ?? note
        state.requests[i].outcome = outcome
        state.requests[i].decisionId = decisionId
        state.requests[i].closedAt = now
        state.requests[i].ringAt = nil
        if status == .decided, !waiters.contains(where: { $0.requestId == id }) { state.requests[i].isUnheard = true }
        Attachments.remove(state.requests[i].files, home: home)
        state.requests[i].files = []
        let r = state.requests[i]
        log.write("request \(id) \(status.rawValue)\(outcome.map { " " + $0.verdict.rawValue } ?? "")")
        // They have turned up again. What was said in a call decides for itself.
        if !spoken, status == .decided || status == .resolvedLocally, let s = state.sessions.firstIndex(where: { $0.info.id == r.request.sessionId }) { state.sessions[s].putOffUntil = nil }
        changed()
        if r.isPublished { post(.request(r.request)) }
        // A stopped session gets an answer here as well. Settled any other way, it waits for nothing.
        if r.request.kind != .stopped || status == .decided {
            for n in state.inbox.indices where state.inbox[n].sessionId == r.request.sessionId && state.inbox[n].text != nil { state.inbox[n].heldUntil = now + Self.asidePause }
        }
        if let words = r.told {
            if let s = session(r.request.sessionId), s.hasPlugin, s.info.isEnabled { passAside(words, session: s.info.id) } else { couldNotPass(words, session: r.request.sessionId) }
        }
        let result = Self.result(r)!
        for w in waiters where w.requestId == id { w.done.resume(returning: result) }
        waiters.removeAll { $0.requestId == id }
        if !spoken { requestClosedDuringCall(r) }
        return true
    }

    /// The session has the answer in its hands.
    public func markApplied(_ id: String) {
        guard let i = index(id), state.requests[i].request.status == .decided else { return }
        state.requests[i].request.status = .applied
        life[state.requests[i].request.sessionId, default: Life()].isForPhone = true
        post(.request(state.requests[i].request))
        changed()
    }

    private static func result(_ r: StoredRequest) -> WaitResult? {
        switch r.request.status {
        case .open: nil
        case .decided, .applied: WaitResult(status: "decided", outcome: r.outcome)
        case .expired, .cancelled, .resolvedLocally: WaitResult(status: r.request.status.rawValue)
        }
    }

    public func wait(_ id: String, timeoutMs: Millis) async throws -> WaitResult {
        guard let i = index(id) else { throw EraFailure(tx("No such question: \(id)", tr: "Soru bulunamadı: \(id)")) }
        seen(state.requests[i].request.sessionId)
        if let r = Self.result(state.requests[i]) { return r }
        guard timeoutMs > 0 else { return WaitResult(status: "waiting") }
        state.requests[i].waiterGoneSince = nil
        let wid = UUID(), deadline = now + min(timeoutMs, 86_400_000)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                waiters.append(Waiter(id: wid, requestId: id, deadline: deadline, done: c))
                reschedule()
            }
        } onCancel: { Task { await self.endWait(wid) } }
    }

    private func endWait(_ wid: UUID) {
        guard let i = waiters.firstIndex(where: { $0.id == wid }) else { return }
        let w = waiters.remove(at: i)
        w.done.resume(returning: WaitResult(status: "waiting"))
        guard let r = index(w.requestId) else { return }
        contact[state.requests[r].request.sessionId] = now
        if state.requests[r].needsWaiter, !waiters.contains(where: { $0.requestId == w.requestId }) {
            state.requests[r].waiterGoneSince = now
        }
        reschedule()
    }

    /// `byChat`: the session took a chat message from the phone as the answer.
    public func cancel(requestId: String?, sessionId: String?, reason: RequestStatus, byChat: Bool = false) throws {
        guard reason == .cancelled || reason == .resolvedLocally else { throw EraFailure(tx("Invalid reason: \(reason.rawValue)", tr: "Geçersiz neden: \(reason.rawValue)")) }
        guard requestId != nil || sessionId != nil else { throw EraFailure(tx("requestId or sessionId is needed.", tr: "requestId ya da sessionId gerekli.")) }
        if let s = sessionId ?? requestId.flatMap(index).map({ state.requests[$0].request.sessionId }) { contact[s] = now }
        for r in state.requests where r.request.status.isOpen && (r.request.id == requestId || (requestId == nil && r.request.sessionId == sessionId)) {
            close(r.request.id, as: reason, note: byChat ? tx("You answered in the chat", tr: "Sohbetten cevapladın") : nil)
        }
    }

    struct TakenUp: Encodable, Sendable {
        var requestId, question: String?
        /// The service itself ended the last process in the middle of its work, and no answer makes the session go on.
        var wasCut: Bool?
    }
    /// After a longer time nobody expects that it goes on by itself.
    private static let cutCounts: Millis = 3_600_000

    /// A new process goes on with the session, and nothing that the last one asked can be heard there any more.
    /// Only the newest question that outlives its process still gets its answer, also one that came when nobody waited.
    func takeUp(_ sessionId: String) -> TakenUp {
        let asked = state.requests.filter { $0.isFromPlugin && $0.request.sessionId == sessionId }
        let kept = asked.last { $0.outlives == true && $0.request.expiresAt > now && ($0.request.status.isOpen || ($0.request.status == .decided && $0.isUnheard == true)) }
        for r in asked where r.request.status.isOpen && r.request.id != kept?.request.id {
            // Somebody still waits for this one: it was only the plugin that began anew.
            if !waiters.contains(where: { $0.requestId == r.request.id }) { close(r.request.id, as: .cancelled) }
        }
        let cutAt = state.cut?.removeValue(forKey: sessionId)
        let wasCut = kept == nil && cutAt.map { now - $0 < Self.cutCounts } == true
        if wasCut { log.write("session \(sessionId) was cut off at work and goes on") }
        return TakenUp(requestId: kept?.request.id, question: kept?.request.prompt, wasCut: wasCut ? true : nil)
    }

    /// `mayWait` is false when the decision has been held already.
    private func receive(_ d: Decision, mayWait: Bool = true) {
        guard let p = state.phone?.hello else { return }
        let r = index(d.requestId).map { state.requests[$0] }
        let receipt: DecisionReceipt
        if let r, r.decisionId == d.id, d.isSigned(by: d.channel == .biometric ? p.biometricKey : p.tapKey) {
            // The phone repeats a tap when it missed our receipt.
            receipt = DecisionReceipt(decisionId: d.id, requestId: d.requestId, result: .accepted, message: tx("Your answer had already arrived.", tr: "Cevabın zaten ulaşmıştı."))
        } else {
            switch DecisionCheck.check(d, for: r?.request, tapKey: p.tapKey, biometricKey: p.biometricKey, now: now) {
            case .accepted(let outcome):
                if mayWait, now - d.createdAt > Self.staleDecision { return hold(d) }
                replaceHeld(by: d)
                if let i = index(d.requestId) { state.requests[i].answeredAt = d.createdAt }
                let someoneWaits = waiters.contains { $0.requestId == d.requestId }
                close(d.requestId, as: .decided, outcome: outcome, decisionId: d.id, isProven: d.channel == .biometric)
                receipt = DecisionReceipt(decisionId: d.id, requestId: d.requestId, result: .accepted,
                                          message: someoneWaits ? tx("Claude has your answer.", tr: "Cevabın Claude'a iletildi.")
                                       : tx("Got your answer. Claude will see it when it's ready.", tr: "Cevabın alındı. Claude hazır olunca iletilecek."))
            case .refused(let result, let message):
                log.write("decision for \(d.requestId) refused: \(result.rawValue)")
                receipt = DecisionReceipt(decisionId: d.id, requestId: d.requestId, result: result, message: message)
                // The phone's card is out of date.
                if let r, r.isPublished { post(.request(r.request)) }
            }
        }
        post(.receipt(receipt), ttl: 86_400)
    }

    // The phone may have been offline, or this Mac asleep. The user may have changed their mind since, and then the
    // newer decision follows within moments. Only the last one may count.

    func isHeld(_ requestId: String) -> Bool { state.heldDecisions?.contains { $0.decision.requestId == requestId } ?? false }

    private func hold(_ d: Decision) {
        if let old = state.heldDecisions?.first(where: { $0.decision.requestId == d.requestId })?.decision, old.createdAt > d.createdAt { return replaced(d) }
        log.write("decision for \(d.requestId) is \((now - d.createdAt) / 1000) s old, waiting for a newer one")
        replaceHeld(by: d)
        state.heldDecisions = (state.heldDecisions ?? []) + [HeldDecision(decision: d, until: now + Self.holdTime)]
        changed()
    }

    private func replaceHeld(by d: Decision) {
        guard let old = state.heldDecisions?.first(where: { $0.decision.requestId == d.requestId })?.decision else { return }
        state.heldDecisions?.removeAll { $0.decision.requestId == d.requestId }
        if old.id != d.id { replaced(old) }
    }

    private func replaced(_ d: Decision) {
        post(.receipt(DecisionReceipt(decisionId: d.id, requestId: d.requestId, result: .alreadyDecided, message: tx("Your later answer counts instead.", tr: "Bunun yerine sonraki cevabın geçerli."))), ttl: 86_400)
    }

    private func settleHeld(_ t: Millis) {
        // This late means that the Mac slept. The connection may have died meanwhile, and a newer "no" could not arrive.
        for i in (state.heldDecisions ?? []).indices where t - state.heldDecisions![i].until > 10_000 { state.heldDecisions![i].until = t + Self.deadLinkTime }
        let due = (state.heldDecisions ?? []).filter { $0.until <= t }
        guard !due.isEmpty else { return }
        state.heldDecisions?.removeAll { $0.until <= t }
        due.forEach { receive($0.decision, mayWait: false) }
    }

    // MARK: Sessions

    func session(_ id: String) -> StoredSession? { state.sessions.first { $0.info.id == id } }

    static func folder(_ cwd: String) -> String {
        let n = (cwd as NSString).lastPathComponent
        return n.isEmpty || n == "/" ? "Claude" : n
    }

    func updateSession(_ id: String, _ change: (inout StoredSession) -> Void) {
        guard let i = state.sessions.firstIndex(where: { $0.info.id == id }) else { return }
        let before = state.sessions[i].info
        change(&state.sessions[i])
        var after = state.sessions[i].info
        after.lastActivityAt = before.lastActivityAt
        guard after != before else { return }
        post(.session(wire(state.sessions[i])))
        guard after.name != before.name else { return }
        for r in state.requests.indices where state.requests[r].request.sessionId == id && state.requests[r].request.status.isOpen {
            state.requests[r].request.sessionName = after.name
            if state.requests[r].isPublished { post(.request(state.requests[r].request)) }
        }
    }

    /// `isBack`: the plugin reports in. Anything else can be a late command of a session that has ended, and does not bring it back.
    func touch(_ id: String, cwd: String, plugin: Bool, name: String?, isBack: Bool = false) {
        contact[id] = now
        if session(id) == nil {
            let info = SessionInfo(id: id, name: name ?? Self.folder(cwd), project: Self.folder(cwd), isEnabled: plugin, isOnline: plugin, lastActivityAt: now)
            state.sessions.append(StoredSession(info: info, ownName: info.name, cwd: cwd, hasPlugin: plugin))
            post(.session(wire(state.sessions[state.sessions.count - 1])))
        }
        let isLate = plugin && !isBack && hasEnded(id)
        updateSession(id) {
            $0.info.lastActivityAt = now
            if plugin, !isLate { $0.hasPlugin = true; $0.info.isOnline = true; $0.offlineSince = nil; $0.setAway(nil, at: now) }
        }
        if plugin { seen(id) }
    }

    public struct SessionReply: Codable, Sendable, Equatable {
        public var enabled: Bool, phonePaired: Bool
        /// The plugin writes and speaks to the user in it as well.
        public var language = Language.current
    }

    /// `endReason`: `closed`, or `reload` when only the plugin starts again.
    public func updateSession(id: String, cwd: String, name: String?, enabled: Bool?, online: Bool, working: Bool = false, endReason: String? = nil, pid: Int32? = nil, isHere: Bool = false) async throws -> SessionReply {
        guard !id.isEmpty else { throw EraFailure(tx("sessionId can't be empty.", tr: "sessionId boş olamaz.")) }
        if !online, isSucceeded(id, pid: pid) {
            changed()
            return SessionReply(enabled: session(id)?.info.isEnabled ?? false, phonePaired: state.phone != nil)
        }
        let isOn = enabled ?? session(id)?.info.isEnabled ?? false
        if isOn || session(id) != nil {
            let given = name?.trimmingCharacters(in: .whitespacesAndNewlines)
            touch(id, cwd: cwd, plugin: true, name: given?.isEmpty == false ? given : nil, isBack: true)
            seen(id, pid: pid)
            let isLeaving = !online && endReason != "reload"
            updateSession(id) {
                // They write on the Mac, or have just asked for calls.
                if isHere || isOn && !$0.info.isEnabled { $0.putOffUntil = nil }
                $0.info.isEnabled = isOn
                if !isOn { $0.info.nextTuning = nil; $0.tuningOrder = nil }
                $0.setAway(nil, at: now)
                if let given, !given.isEmpty, !hasName.contains(id) { $0.setOwnName(given) }
            }
            // A new copy of the plugin does not know what the last one was told.
            givenTunings[id] = nil
            if isLeaving { goAway(id, .closed) } else if !isOn { rest(id) } else if online { updateWorking(id, working) }
            // The plugin has no time for a second command. After a reload it comes back, and if not, its silence tells.
            // One that this service runs comes back with it, and says then what of that still counts.
            if isLeaving, endReason != nil, !(isStopping && state.background?[id] != nil) { try cancel(requestId: nil, sessionId: id, reason: .cancelled) }
            if !online, !isLeaving { life[id]?.quietSince = now }
            if !isOn {
                refuseWaiting(id)
                for r in state.requests where r.isFromPlugin && r.request.sessionId == id { close(r.request.id, as: .cancelled) }
                for w in inboxWaiters where w.sessionId == id { endInboxWait(w.id) }
            }
            changed()
            if online, isOn { Task { await self.refreshName(id, wait: false) } }
        }
        return SessionReply(enabled: isOn, phonePaired: state.phone != nil)
    }

    /// Asks Claude Code for the session's name, at most every 30 seconds. With `wait`, only the first answer is waited for.
    private func refreshName(_ id: String, wait: Bool) async {
        if wait, let running = nameLookups[id], !hasName.contains(id) { return await running.value }
        if let t = namesCheckedAt[id], now - t <= 30_000 { return }
        guard nameLookups[id] == nil, !id.hasPrefix(Self.localPrefix) else { return }
        namesCheckedAt[id] = now
        let lookup = Task {
            let name = await deps.sessionName(id, config)
            nameLookups[id] = nil
            guard let name else { return }
            hasName.insert(id)
            updateSession(id) { $0.setOwnName(RequestTexts.cut(name, 80)) }
        }
        nameLookups[id] = lookup
        if wait, !hasName.contains(id) { await lookup.value }
    }

    /// Session ids made up by the CLI when it runs outside Claude Code.
    public static let localPrefix = "yerel:"

    // MARK: Chat

    func receive(_ c: ChatMessage) {
        if let old = state.messages.first(where: { $0.message.id == c.id }) { return post(.chat(old.message)) }
        var m = c
        m.author = .user
        m.isSpoken = false
        m.text = RequestTexts.cut(c.text.trimmingCharacters(in: .whitespacesAndNewlines), ChatMessage.maxText)
        m.quote?.text = RequestTexts.cut(c.quote?.text ?? "", 300)
        m.createdAt = min(c.createdAt, now + Self.clockSlack)
        if let v = c.voice, let sound = c.attachments.first, sound.mime == VoiceNote.mime, sound.size <= Self.maxAudio {
            m.attachments = [sound]
            m.text = ""
            m.voice = VoiceNote(durationMs: min(max(v.durationMs, 0), VoiceNote.maxDurationMs), levels: v.levels.prefix(60).map { min(max($0, 0), 100) })
        } else {
            m.voice = nil
            m.attachments = Array(c.attachments.filter { ($0.mime.hasPrefix("image/") || $0.kind == .video) && $0.size <= Self.maxFile }.prefix(Attachments.maxCount))
        }
        // Swiping a question to answer it means the question.
        if m.requestId == nil, let quoted = m.quote?.messageId, let id = state.messages.first(where: { $0.message.id == quoted })?.message.requestId, openRequest(id) != nil { m.requestId = id }
        let target = session(c.sessionId), isEmpty = m.text.isEmpty && m.attachments.isEmpty
        let canDeliver = target?.hasPlugin == true && target?.info.isEnabled == true && !isEmpty
        // Nobody reads the chat of such a session, but its `era call` waits for exactly this answer. Words never approve.
        let answered = canDeliver || m.text.isEmpty ? nil : m.requestId.flatMap(openRequest).flatMap { $0.request.sessionId == m.sessionId ? $0.request.id : nil }
        m.delivery = canDeliver ? .queued : answered != nil ? .delivered : .failed
        // Only the Mac knows these.
        m.failure = m.delivery != .failed ? nil : !isEmpty || target?.info.isEnabled != true ? .off : c.attachments.isEmpty ? .refused : .tooLarge
        m.stage = canDeliver && !m.attachments.isEmpty ? .file : nil
        var stored = StoredMessage(message: m)
        if m.stage != nil { stored.isArriving = true; stored.arrivesBy = now + Self.fileLimit }
        state.messages.append(stored)
        if canDeliver { state.inbox.append(InboxItem(messageId: m.id, sessionId: m.sessionId, receivedAt: now)) }
        // The user is here and talking: calls are welcome again, but not in the middle of typing.
        updateSession(m.sessionId) { $0.mutedUntil = nil; $0.putOffUntil = nil; $0.info.lastActivityAt = now }
        for i in state.requests.indices where state.requests[i].request.sessionId == m.sessionId {
            if let at = state.requests[i].ringAt { state.requests[i].ringAt = max(at, now + policy.pauseAfterChat) }
        }
        // "I'll watch it and let you know", written.
        if canDeliver, m.attachments.isEmpty, let kind = PutOff.written(m.text) { putOff(m.sessionId, kind) }
        post(.chat(m))
        if let answered {
            close(answered, as: .decided, outcome: Outcome(verdict: .instruct, text: forSession(stored, receivedAt: now), spoken: false))
        }
        if stored.isArriving == true { fetch(m.id) }
        feedInbox(m.sessionId)
        wake(m.sessionId)
        changed()
    }
    private static let maxFile = 14 << 20

    /// What the user set for a chat: its name, pins, mute. The Mac keeps it; the newest change wins.
    private func receive(_ c: ChatChange) {
        guard let s = session(c.sessionId) else { return }
        guard c.settings.changedAt > (s.info.settings?.changedAt ?? 0) else { return post(.session(s.info)) }
        var new = c.settings
        let name = RequestTexts.cut((new.name ?? "").components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces), ChatSettings.maxName)
        new.name = name.isEmpty ? nil : name
        new.pinnedMessages = Array(new.pinnedMessages.prefix(ChatSettings.maxPinnedMessages))
        updateSession(c.sessionId) {
            let own = $0.ownName ?? $0.info.name
            $0.info.settings = new
            $0.setOwnName(own)
        }
        changed()
    }

    /// Gets the pictures or the voice of a message, then hands it to the session. Later messages of the chat wait behind it.
    private func fetch(_ id: String) {
        guard link != nil, fetching.insert(id).inserted else { return }
        let lid = linkId
        Task {
            await self.runFetch(id, link: lid)
            if lid == self.linkId { self.fetching.remove(id) }
        }
    }

    private func runFetch(_ id: String, link lid: UUID) async {
        func stored() -> StoredMessage? { state.messages.first { $0.message.id == id && $0.isArriving == true } }
        guard let m = stored()?.message else { return }
        var parts: [Data] = []
        for a in m.attachments {
            var wait = deps.uploadRetry
            while parts.count <= m.attachments.firstIndex(of: a) ?? 0 {
                guard lid == linkId, let l = link else { return }
                do { parts.append(try await l.download(a.id)) } catch {
                    if case RelayError.http(404) = error { return fetched(id, nil) }
                    // `tick` ends it when it takes too long.
                    guard stored() != nil else { return }
                    try? await Task.sleep(for: .seconds(wait))
                    wait = min(wait * 2, 30)
                }
            }
        }
        guard lid == linkId, stored() != nil else { return }
        var result = Fetched()
        if m.voice != nil {
            if let i = state.messages.firstIndex(where: { $0.message.id == id }) {
                state.messages[i].message.stage = .transcribing
                state.messages[i].arrivesBy = now + Self.voiceLimit
                post(.chat(state.messages[i].message))
                changed()
            }
            let context = Array(state.messages.map(\.message).filter { $0.sessionId == m.sessionId && $0.id != id }.suffix(12))
            if let known = heard.removeValue(forKey: id) { result.text = known } else {
                guard let sound = parts.first, let text = await write(down: sound, name: session(m.sessionId)?.info.name ?? "", context: context) else { return fetched(id, nil) }
                result.text = text
            }
        } else {
            let home = home, files = Array(zip(m.attachments.map(\.kind), parts))
            result = await Task.detached {
                var made = Fetched()
                for (kind, data) in files {
                    if kind == .video {
                        if let video = try? await PhoneVideo.store(data, home: home) { made.videos.append(video) }
                    } else if let path = try? Pictures.store(data, id: UUID().uuidString.lowercased(), home: home) { made.pictures.append(path) }
                }
                return made
            }.value
            guard !result.pictures.isEmpty || !result.videos.isEmpty else { return fetched(id, nil) }
        }
        guard lid == linkId else { return }
        fetched(id, result)
        // The phone keeps its own copy.
        let l = link
        for blob in m.attachments.flatMap(\.blobs) { try? await l?.deleteBlob(blob) }
    }

    /// Nil when it could not be kept, empty when nobody understood it.
    func write(down sound: Data, name: String, context: [ChatMessage]) async -> String? {
        let file = home.temp.appendingPathComponent("\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: file) }
        guard (try? SafeFile.write(sound, to: file)) != nil else { return nil }
        return await deps.readVoice(file, name, context, config.voice(home: home)) ?? ""
    }

    private struct Fetched: Sendable {
        var text: String?
        var pictures: [String] = []
        var videos: [PhoneVideo] = []
    }

    /// `result` is nil when it could not be fetched; an empty text means that nobody understood the voice.
    private func fetched(_ id: String, _ result: Fetched?) {
        guard let i = state.messages.firstIndex(where: { $0.message.id == id && $0.isArriving == true }) else { return }
        state.messages[i].isArriving = nil
        state.messages[i].arrivesBy = nil
        state.messages[i].message.stage = nil
        let sid = state.messages[i].message.sessionId
        if let text = result?.text { state.messages[i].message.text = RequestTexts.cut(text, ChatMessage.maxText) }
        if result?.text == "" { state.messages[i].message.voice?.isUnclear = true }
        if result == nil || result?.text == "" {
            log.write("message \(id) \(result == nil ? "could not be fetched" : "was not understood")")
            state.inbox.removeAll { $0.messageId == id }
            setDelivery(id, .failed, result == nil ? .file : .unclear)
        } else {
            if let p = result?.pictures, !p.isEmpty { state.messages[i].pictures = p }
            if let v = result?.videos, !v.isEmpty { state.messages[i].videos = v }
            post(.chat(state.messages[i].message))
        }
        feedInbox(sid)
        changed()
    }

    /// A file that does not come, or a voice that nobody finishes writing down.
    private func dropLateFiles(_ t: Millis) {
        for m in state.messages where m.isArriving == true && (m.arrivesBy ?? .max) <= t {
            // Without the relay it could not arrive, and the phone could not be told.
            if m.message.stage == .transcribing { fetched(m.message.id, Fetched(text: "")) } else if isLinkUp { fetched(m.message.id, nil) }
        }
    }

    /// The session is switched off: nobody will read these.
    func refuseWaiting(_ sessionId: String) {
        let waiting = state.inbox.filter { $0.sessionId == sessionId }
        state.inbox.removeAll { $0.sessionId == sessionId }
        for item in waiting {
            if let text = item.text { couldNotPass(text, session: sessionId); continue }
            if let i = state.messages.firstIndex(where: { $0.message.id == item.messageId }) {
                state.messages[i].isArriving = nil
                state.messages[i].arrivesBy = nil
                state.messages[i].message.stage = nil
            }
            setDelivery(item.messageId, .failed, .off)
        }
    }

    /// The time of something new in a chat. The phone sorts by it, and its clock may be ahead of ours: an answer must not stand above what it answers.
    /// Bounded, so that one message with a wrong time cannot push the whole chat into the future.
    private func stamp(_ sessionId: String) -> Millis {
        let newest = max(state.messages.lazy.map(\.message).filter { $0.sessionId == sessionId }.map(\.createdAt).max() ?? 0,
                         state.requests.lazy.filter { $0.request.sessionId == sessionId }.flatMap { [$0.shownAt, $0.answeredAt] }.compactMap(\.self).max() ?? 0)
        return newest > now ? min(newest + 1, now + Self.clockSlack) : now
    }
    private static let clockSlack: Millis = 10 * 60_000

    @discardableResult
    func systemMessage(_ text: String, session: String, request: String? = nil, id: String? = nil) -> String {
        let m = ChatMessage(id: id ?? UUID().uuidString.lowercased(), sessionId: session, author: .system, text: text, requestId: request, createdAt: stamp(session))
        state.messages.append(StoredMessage(message: m))
        post(.chat(m))
        return m.id
    }

    func spokenMessage(_ text: String, session: String, request: String?) {
        let m = ChatMessage(sessionId: session, author: .user, text: text, requestId: request, isSpoken: true, createdAt: stamp(session))
        state.messages.append(StoredMessage(message: m))
        post(.chat(m))
    }

    /// Words from a call name no request. While the session is blocked in a dialog or a call, they would be taken for its answer.
    /// The same goes for a stopped session while the call is about its question.
    func isBlocked(_ sessionId: String) -> Bool {
        let discussed = call?.phase == .active && call?.ending == nil ? call?.requestId : nil
        return state.requests.contains { $0.request.sessionId == sessionId && $0.request.status.isOpen && ($0.request.kind != .stopped || $0.request.id == discussed) }
    }

    private func takeInbox(_ sessionId: String) -> [InboxMessage] {
        var out: [InboxMessage] = []
        let isBlocked = self.isBlocked(sessionId)
        for i in state.inbox.indices where state.inbox[i].sessionId == sessionId && state.inbox[i].handedOutAt == nil {
            let item = state.inbox[i]
            if let text = item.text {
                guard !isBlocked, (item.heldUntil ?? 0) <= now else { continue }
                out.append(InboxMessage(id: item.messageId, text: text, requestId: nil, isNow: item.isNow))
            } else {
                guard let m = state.messages.first(where: { $0.message.id == item.messageId }) else { continue }
                if m.isArriving == true {
                    if now - item.receivedAt < Self.fileLimit { break }
                    continue
                }
                out.append(InboxMessage(id: m.message.id, text: forSession(m, receivedAt: item.receivedAt), requestId: m.message.requestId))
            }
            state.inbox[i].handedOutAt = now
        }
        return out
    }

    /// The message as the session may read it.
    private func forSession(_ s: StoredMessage, receivedAt at: Millis) -> String {
        let m = s.message
        var parts: [String] = []
        if let q = m.quote { parts.append(q.author == .user ? tx("[Adding to my earlier message: “\(q.text)”]", tr: "[Daha önce yazdığım mesaja ek: “\(q.text)”]") : tx("[Reply to your message: “\(q.text)”]", tr: "[Şu mesajına cevap: “\(q.text)”]")) }
        if m.voice != nil { parts.append(tx("[Voice message, transcribed]", tr: "[Sesli mesaj, yazıya döküldü]") + " " + m.text) } else if !m.text.isEmpty { parts.append(m.text) }
        if let p = s.pictures, !p.isEmpty {
            let all = p.joined(separator: ", ")
            parts.append(tx("[I sent \(p.count == 1 ? "a picture" : "\(p.count) pictures") from the phone. Look here: \(all)]", tr: "[Telefondan \(p.count == 1 ? "bir görsel" : "\(p.count) görsel") gönderdim, dosyadan bak: \(all)]"))
        }
        parts += (s.videos ?? []).map(\.words)
        if isAboutHighRisk(m, receivedAt: at) { parts.append(ApprovalNote.text) }
        // One line for a plain message, as if it had been typed.
        return parts.joined(separator: parts.count == 2 && m.quote == nil && s.pictures == nil && s.videos == nil ? " " : "\n\n")
    }

    /// A dialog on the Mac waits for a button, and high risk needs Face ID there: words in the chat must not pass for it. That does not end with
    /// a "no", a note or a question of the user: the session's last question is still the risky one until it asks something else.
    /// A session that stopped to ask has no button at all. There the user's words are the answer, as if typed on the Mac.
    /// A harmless permission is no such question: Claude may need one just to look up what the user asked.
    private func isAboutHighRisk(_ m: ChatMessage, receivedAt at: Millis) -> Bool {
        let earlier = state.requests.filter { $0.request.sessionId == m.sessionId && $0.request.createdAt <= at }
        if earlier.contains(where: { $0.request.kind != .stopped && $0.request.risk == .high && ($0.closedAt ?? .max) >= at }) { return true }
        func isUnapproved(_ r: StoredRequest) -> Bool {
            guard r.request.risk == .high, r.request.kind != .stopped else { return false }
            switch r.request.status {
            case .cancelled, .expired: return true
            // Only an answer from the chat leaves a note; one given at the Mac settles the matter.
            case .resolvedLocally: return r.request.outcome != nil
            default: return r.outcome?.verdict == .deny || r.outcome?.verdict == .instruct
            }
        }
        if let r = m.requestId.flatMap(index).map({ state.requests[$0] }), isUnapproved(r) { return true }
        let questions = earlier.filter { $0.request.kind != .permission || $0.request.risk == .high }
        return questions.max { $0.request.createdAt < $1.request.createdAt }.map(isUnapproved) ?? false
    }

    /// The messages that Claude wrote in a row at the end of the chat. Nil when a question came after them: then that one counts.
    private func lastWords(_ sessionId: String, since: Millis) -> String? {
        var parts: [String] = []
        for m in state.messages.reversed().lazy.map(\.message) where m.sessionId == sessionId && m.author != .system {
            if m.author == .user {
                if parts.isEmpty { continue }
                break
            }
            guard m.createdAt >= since else { break }
            if let id = m.requestId {
                if let i = index(id), state.requests[i].request.kind == .permission { continue }
                break
            }
            parts.append(m.text)
        }
        return parts.isEmpty ? nil : parts.reversed().joined(separator: "\n\n")
    }

    /// What the session has to know now. Something urgent is only news once the message itself is there.
    private func takeReply(_ sessionId: String) -> InboxReply {
        let messages = takeInbox(sessionId)
        let hurried = state.inbox.filter { $0.sessionId == sessionId && $0.handedOutAt != nil && urgent.contains($0.messageId) }.map(\.messageId)
        urgent.subtract(hurried)
        return InboxReply(messages: messages, urgent: hurried.isEmpty ? nil : hurried, tuning: takeTuning(sessionId))
    }

    func feedInbox(_ sessionId: String) {
        // The newest reader: an older one may be left over from a listener that has stopped caring.
        guard let i = inboxWaiters.lastIndex(where: { $0.sessionId == sessionId }) else { return }
        let found = takeReply(sessionId)
        guard !found.isEmpty else { return }
        inboxWaiters.remove(at: i).done.resume(returning: found)
        contact[sessionId] = now
        stoppedWaiting(sessionId)
    }

    /// [Hemen okusun]: the running wait of the session ends at once.
    private func readNow(_ u: ChatUrgent) {
        guard state.inbox.contains(where: { $0.messageId == u.messageId && $0.sessionId == u.sessionId && $0.text == nil }) else { return }
        log.write("message \(u.messageId) is wanted now")
        urgent.insert(u.messageId)
        feedInbox(u.sessionId)
        changed()
    }

    public func inbox(_ sessionId: String, timeoutMs: Millis) async -> [InboxMessage] { await readInbox(sessionId, timeoutMs: timeoutMs).messages }

    func readInbox(_ sessionId: String, timeoutMs: Millis, pid: Int32? = nil) async -> InboxReply {
        seen(sessionId, pid: pid)
        let found = takeReply(sessionId)
        if !found.isEmpty { changed(); return found }
        guard timeoutMs > 0 else { return found }
        life[sessionId]?.quietSince = nil
        let wid = UUID(), deadline = now + min(timeoutMs, 86_400_000)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                inboxWaiters.append(InboxWaiter(id: wid, sessionId: sessionId, deadline: deadline, done: c))
                reschedule()
            }
        } onCancel: { Task { await self.endInboxWait(wid) } }
    }

    private func endInboxWait(_ wid: UUID) {
        guard let i = inboxWaiters.firstIndex(where: { $0.id == wid }) else { return }
        let w = inboxWaiters.remove(at: i)
        contact[w.sessionId] = now
        w.done.resume(returning: InboxReply())
        stoppedWaiting(w.sessionId)
        reschedule()
    }

    /// The plugin has to come back for more within moments.
    private func stoppedWaiting(_ sessionId: String) {
        if !inboxWaiters.contains(where: { $0.sessionId == sessionId }) { life[sessionId]?.quietSince = now }
    }

    /// The reader vanished before it got the messages: offer them again.
    public func returnToInbox(_ ids: [String], urgent hurried: [String] = []) {
        for i in state.inbox.indices where ids.contains(state.inbox[i].messageId) { state.inbox[i].handedOutAt = nil }
        urgent.formUnion(hurried)
        changed()
    }

    /// `delivered`: Claude has read it. Repeating it changes nothing. Words from a call leave no trace here, so an unknown id is no mistake.
    public func acknowledge(messageId: String, delivered: Bool) {
        urgent.remove(messageId)
        guard let i = state.inbox.firstIndex(where: { $0.messageId == messageId }) else {
            // The session was switched off while the message was already on its way into the conversation.
            if delivered, state.messages.contains(where: { $0.message.id == messageId && $0.message.failure == .off }) { setDelivery(messageId, .delivered); changed() }
            return
        }
        let item = state.inbox.remove(at: i)
        orderIsRead(messageId, delivered)
        seen(item.sessionId)
        if delivered, !hasEnded(item.sessionId) { life[item.sessionId, default: Life()].isForPhone = true }
        if !delivered, let text = item.text { couldNotPass(text, session: item.sessionId) }
        setDelivery(messageId, delivered ? .delivered : .failed, .refused)
        changed()
    }

    /// `failure` counts only for a message that failed.
    private func setDelivery(_ id: String, _ d: ChatMessage.Delivery, _ failure: ChatMessage.Failure? = nil) {
        guard let i = state.messages.firstIndex(where: { $0.message.id == id }) else { return }
        state.messages[i].message.delivery = d
        state.messages[i].message.failure = d == .failed ? failure : nil
        post(.chat(state.messages[i].message))
    }

    // MARK: Push

    /// What blocks Claude (a permission, a question, a plan) is heard at once, and rings when it stays open: the ring alone would come too late
    /// for somebody who is near. Everything else that will ring only appears in the list until then.
    /// `isMissed`: that ring is over. It takes the place of the first notification. `canRing` is false while the relay stays away.
    func alert(_ s: StoredRequest, isMissed: Bool = false, canRing: Bool = true) {
        let r = s.request, text = AlertText(r)
        let isDeclined = (session(r.sessionId)?.mutedUntil ?? 0) > now
        let willRing = canRing && s.ringAt != nil && !isDeclined && pusher != nil && state.phone?.hello.voipToken != nil
        let isQuiet = willRing && !isMissed && (r.kind == .call || r.kind == .stopped)
        let urgency: PushPayload.Urgency = isMissed ? .normal : isQuiet ? .quiet : r.kind == .stopped || isDeclined ? .normal : .urgent
        if let i = index(r.id) { state.requests[i].isAlertQuiet = isQuiet ? true : nil }
        alert(title: r.sessionName, body: isMissed ? tx("Missed voice call", tr: "Cevapsız sesli arama") + "\n\(text.body)" : text.body, sessionId: r.sessionId, request: r, collapseId: r.id,
              kind: isMissed ? .missedCall : text.kind, isWhole: text.isWhole, urgency: urgency)
    }

    /// The ring that was promised cannot come while the relay is away, so the question makes a sound after all.
    private func alertInsteadOfRing(_ t: Millis) {
        guard !isLinkUp, link != nil else { return }
        for c in candidates() where t - max(c.ringAt, linkDownSince) >= Self.deadLinkTime {
            if let i = index(c.id), state.requests[i].isAlertQuiet == true { alert(state.requests[i], canRing: false) }
        }
    }

    /// `collapseId`: a push that is sent twice, because Apple's answer got lost, replaces itself.
    func alert(title: String, body: String, sessionId: String, request r: EraRequest? = nil, collapseId: String, kind: AlertKind, isWhole: Bool = true, urgency: PushPayload.Urgency) {
        guard let p = state.phone, let token = p.hello.alertToken else { return }
        let urgency = (session(sessionId)?.info.settings?.mutedUntil ?? 0) > now ? .quiet : urgency
        // Apple takes 4 KB, encrypted and in base64.
        let shown = RequestTexts.cut(Redactor.redact(body), 400, bytes: 1_400), isComplete = isWhole && shown == body
        // What was cut or blacked out may be what matters.
        let kind = kind == .yesno && !isComplete ? .decide : kind
        let content = AlertContent(title: RequestTexts.cut(Redactor.redact(title), 80, bytes: 300), body: shown, sessionId: sessionId, requestId: r?.id, kind: kind, isComplete: isComplete,
                                   actionHash: kind == .yesno ? r?.actionHash : nil, yesTitle: kind == .yesno ? r.map(AlertText.yesTitle) : nil)
        let glance = glanceForAlert()
        push(.alert, token: token, collapseId: collapseId, expiresAt: now + Self.requestLife) { try PushPayload.alert(content, urgency: urgency, glance: glance, channel: $0) }
    }

    func push(_ ring: CallRing) {
        guard let token = state.phone?.hello.voipToken else { return }
        var r = ring
        r.callerName = Redactor.redact(ring.callerName)
        push(.voip, token: token, collapseId: nil, expiresAt: ring.expiresAt) { [r] in try PushPayload.voip(r, channel: $0) }
    }

    func push(_ kind: Push.Kind, token: String, collapseId: String?, expiresAt: Millis, isUrgent: Bool = true, payload: (SecureChannel) throws -> Data) {
        guard let channel, let p = state.phone, let data = try? payload(channel) else { return }
        let push = Push(kind: kind, token: token, bundleId: p.hello.bundleId, environment: p.workingEnvironment ?? p.hello.pushEnvironment,
                        payload: data, expiresAt: expiresAt, collapseId: collapseId, isUrgent: isUrgent)
        send(push)
    }

    private func send(_ push: Push) {
        guard let pusher else { return }
        Task { await self.pushed(push, pusher.send(push)) }
    }

    /// The internet is back. What is settled by now needs no notification, and what is about to ring for the first time keeps silent.
    private func sendUnsentAlerts() {
        let waiting = unsentAlerts
        unsentAlerts = [:]
        guard let token = state.phone?.hello.alertToken else { return }
        for (id, push) in waiting where push.expiresAt > now {
            if let i = index(id) {
                guard state.requests[i].request.status.isOpen else { continue }
                if state.requests[i].ringAt != nil, state.requests[i].attempts == 0 { alert(state.requests[i]); continue }
            }
            var again = push
            again.token = token
            send(again)
        }
    }

    private func pushed(_ p: Push, _ result: PushResult) {
        if p.kind == .liveactivity { cardPushed(p, result); return changed() }
        switch result {
        case .sent(let env):
            pushProblems[p.kind] = nil
            if env != state.phone?.hello.pushEnvironment { state.phone?.workingEnvironment = env }
        case .tokenGone:
            log.write("\(p.kind.rawValue) push token is no longer valid")
            pushProblems[p.kind] = tx("The phone's push address is no longer valid. Open Messengera on the phone once.", tr: "Telefonun bildirim adresi geçersiz; Messengera'yı telefonda bir kez aç.")
            if p.kind == .voip, state.phone?.hello.voipToken == p.token { state.phone?.hello.voipToken = nil }
            if p.kind != .voip, state.phone?.hello.alertToken == p.token { state.phone?.hello.alertToken = nil }
        case .failed(let why), .unreachable(let why):
            if case .unreachable = result, p.kind == .alert, let id = p.collapseId, state.phone != nil, p.rounds < Self.maxPushRounds {
                unsentAlerts[id] = p
                unsentAlerts[id]?.rounds += 1
            }
            log.write("\(p.kind.rawValue) push failed: \(why)")
            // A widget that is a little older is nothing to tell the user about.
            if p.kind == .background { return }
            pushProblems[p.kind] = p.kind == .voip ? tx("The call couldn't be pushed to the phone (\(why)).", tr: "Arama bildirimi gönderilemedi (\(why)).")
                : tx("The notification couldn't be sent (\(why)).", tr: "Bildirim gönderilemedi (\(why)).")
        }
        save()
    }

    /// The earliest time for the next ring; nil while none can reach the phone. Without the relay nobody could talk, even if a push arrives.
    private var canRingFrom: Millis? {
        guard isLinkUp, let p = state.phone else { return nil }
        let from = max(lastCallEndedAt + policy.pauseAfterCall, linkUpSince + policy.pauseAfterConnect)
        if pusher != nil, p.hello.voipToken != nil { return from }
        // Without push only the open app rings; leave a moment to read the request first.
        return isPhoneOnline ? max(from, phoneOnlineSince + policy.pauseAfterCall) : nil
    }

    // MARK: Pairing and settings

    public struct Offer: Codable, Sendable, Equatable { public var url: String; public var expiresAt: Millis }

    public func pair() async throws -> Offer {
        guard let relay = config.relay, let secret = secrets.relaySecret else {
            throw EraFailure(tx("No relay is set up. Run this first: era setup", tr: "Aktarıcı ayarlı değil. Önce 'era setup' çalıştır."))
        }
        let room: RelayClient.NewRoom
        do { room = try await deps.createRoom(relay, secret) } catch { throw Self.explain(error, relay: relay) }
        await leaveRoom()
        let pairing = RelayConfig(relay: relay, room: room.room, token: room.macToken, rootKey: SecureChannel.newRootKey().base64url)
        secrets.pairing = pairing
        try settings.save(secrets)
        attachLink()
        changed()
        log.write("new room created, waiting for a phone")
        return try offer(pairing, code: room.code)
    }

    public func renewOffer() async throws -> Offer {
        guard let p = secrets.pairing, state.phone == nil else { throw EraFailure(tx("No pairing is waiting.", tr: "Bekleyen bir eşleştirme yok.")) }
        do { return try offer(p, code: try await deps.newCode(p)) } catch { throw Self.explain(error, relay: p.relay) }
    }

    private func offer(_ p: RelayConfig, code: String) throws -> Offer {
        Offer(url: try PairingCode(relay: p.relay, room: p.room, code: code, key: p.rootKey, macName: macName).url.absoluteString,
              expiresAt: now + 10 * 60_000)
    }

    public func unpair() async throws {
        await leaveRoom()
        followLanguage()
        secrets.pairing = nil
        try settings.save(secrets)
        changed()
        log.write("unpaired")
    }

    /// Forgets the phone and deletes the old room at the relay, which revokes the phone's token. Open requests move on to the next phone.
    private func leaveRoom() async {
        if let c = call { finishCall(c.id, reason: .failed, tell: true) }
        let old = secrets.pairing
        await detachLink()
        state.phone = nil
        Attachments.remove(state.messages.flatMap(\.files), home: home)
        state.messages = []
        state.inbox = []
        state.heldDecisions = nil
        state.recentRings = nil
        unsentAlerts = [:]
        for c in leaving.values { Task { await c.conversation?.close() } }
        leaving = [:]
        pushProblems = [:]
        state.requests.removeAll { !$0.request.status.isOpen }
        for i in state.requests.indices {
            state.requests[i].isPublished = false
            state.requests[i].request.attachments = []
            for f in state.requests[i].files.indices { state.requests[i].files[f].blobId = nil; state.requests[i].files[f].posterBlobId = nil }
        }
        uploading = []
        if let old {
            try? FileManager.default.removeItem(at: home.relayState(room: old.room))
            let deleteRoom = deps.deleteRoom, log = log
            Task {
                do { try await deleteRoom(old) }
                catch { log.write("the old room could not be deleted at the relay; its keys are no longer accepted here") }
            }
        }
    }

    public func apply(_ change: SetupChange) async throws {
        var c = config, s = secrets
        change.apply(to: &c, &s)
        if let pem = s.apnsKey { _ = try APNsClient.parseKey(pem) }
        try settings.save(c)
        try settings.save(s)
        config = c; secrets = s
        loadPusher()
        log.write("settings changed")
        if state.phone != nil { sendSnapshot() }
    }

    static func explain(_ error: Error, relay: String) -> EraFailure {
        switch error {
        case RelayError.http(401): EraFailure(tx("The relay didn't accept the password. Enter it again with: era setup", tr: "Aktarıcı parolayı kabul etmedi. 'era setup' ile düzelt."))
        case RelayError.http(429): EraFailure(tx("The relay has seen too many attempts. Try again in a minute.", tr: "Aktarıcı çok fazla deneme gördü. Bir dakika sonra tekrar dene."))
        case RelayError.http(let c): EraFailure(tx("The relay answered with error \(c): \(relay)", tr: "Aktarıcı \(c) hatası verdi: \(relay)"))
        default: EraFailure(tx("The relay can't be reached: \(relay)", tr: "Aktarıcıya ulaşılamadı: \(relay)"))
        }
    }

    // MARK: Status

    public struct Status: Codable, Sendable {
        public struct Item: Codable, Sendable { public var id, session, kind, status, risk, title: String; public var outcome: String?; public var createdAt: Millis; public var ringAt: Millis? }
        public struct SessionItem: Codable, Sendable { public var id, name, project: String; public var enabled, online: Bool; public var mutedUntil: Millis?; public var absence: String? }
        public struct Phone: Codable, Sendable {
            public var name, appVersion: String
            public var lastSeenAt: Millis
            public var online, canBePushed: Bool
        }
        public var pid: Int32
        public var startedAt: Millis
        public var relay: String?
        /// `none`, `offline`, `connected` or `refused`.
        public var link: String
        public var phone: Phone?
        public var apns: Bool
        public var problem: String?
        /// Why the last spoken answer could not be understood.
        public var voiceProblem: String?
        public var inCall: Bool
        public var sessions: [SessionItem]
        public var requests: [Item]
    }

    public func status() -> Status {
        Status(pid: getpid(), startedAt: startedAt, relay: config.relay,
               link: link == nil ? "none" : isPairingRefused ? "refused" : isLinkUp ? "connected" : "offline",
               phone: state.phone.map { .init(name: $0.hello.deviceName, appVersion: $0.hello.appVersion, lastSeenAt: isPhoneOnline ? now : $0.lastSeenAt,
                                              online: isPhoneOnline, canBePushed: $0.hello.voipToken != nil) },
               apns: pusher != nil, problem: pushProblem, voiceProblem: voiceProblem, inCall: call != nil,
               sessions: state.sessions.map { .init(id: $0.info.id, name: $0.info.name, project: $0.info.project, enabled: $0.info.isEnabled,
                                                    online: $0.info.isOnline, mutedUntil: $0.quietUntil > now ? $0.quietUntil : nil, absence: $0.info.absence?.reason.rawValue) },
               requests: state.requests.map { .init(id: $0.request.id, session: $0.request.sessionName, kind: $0.request.kind.rawValue,
                                                    status: $0.request.status.rawValue, risk: $0.request.risk.rawValue, title: $0.request.title,
                                                    outcome: $0.request.outcome, createdAt: $0.request.createdAt,
                                                    ringAt: call?.requestId == $0.request.id ? nil : ringTime($0)) })
    }

    // MARK: Time

    /// The request's own schedule and the session's mute together; nil means chat only.
    private func ringTime(_ r: StoredRequest) -> Millis? {
        if r.request.kind == .stopped, isPutOff(r.request.sessionId) { return nil }
        return r.ringAt.map { max($0, session(r.request.sessionId)?.quietUntil ?? 0) }
    }

    func isPutOff(_ session: String) -> Bool { (self.session(session)?.putOffUntil ?? 0) > now }

    /// The session was closed; its requests are kept for a minute in case it comes back.
    func isGone(_ r: StoredRequest) -> Bool { r.isFromPlugin && session(r.request.sessionId).map { $0.offlineSince != nil && !isListening($0) } ?? false }

    /// Silent otherwise, but it still waits here for an answer.
    private func isListening(_ s: StoredSession) -> Bool { s.away?.reason == .silent && isConnected(s.info.id) }

    private func candidates() -> [RingPolicy.Candidate] {
        state.requests.compactMap { r in
            guard r.request.status.isOpen, r.isPublished, !isGone(r), !isHeld(r.request.id), let at = ringTime(r) else { return nil }
            return .init(id: r.request.id, risk: r.request.risk, createdAt: r.request.createdAt, ringAt: at)
        }
    }

    /// Does everything that is due. Safe to call at any time.
    public func tick() {
        let t = now
        // A gap means the Mac slept: nobody could report in, so nobody is late.
        if t - lastTick > 90_000 || t < lastTick { forgiveSilence() }
        lastTick = t

        // Without the relay a newer "no" could not arrive.
        if isLinkUp { settleHeld(t); sendUnsentAlerts() }
        for r in state.requests where r.request.status.isOpen && r.request.expiresAt <= t { close(r.request.id, as: .expired) }
        for w in waiters where w.deadline <= t { endWait(w.id) }
        for w in inboxWaiters where w.deadline <= t { endInboxWait(w.id) }
        checkSessions(t)
        lookForWindow(t)
        dropLateFiles(t)
        for i in state.inbox.indices {
            if let at = state.inbox[i].handedOutAt, t - at >= Self.handoutLimit { state.inbox[i].handedOutAt = nil }
        }
        Set(state.inbox.filter { $0.handedOutAt == nil }.map(\.sessionId)).forEach(feedInbox)
        dropStaleInbox(t)
        if let at = refusedSince, t - at >= 600_000, let l = link { refusedSince = t; Task { await l.start() } }
        checkCall(t)
        if call == nil, let from = canRingFrom, t >= from, let next = policy.next(candidates(), now: t) { ring(next.id) }
        alertInsteadOfRing(t)
        changed()
    }

    private func forgiveSilence() {
        for s in state.sessions { contact[s.info.id] = now; forgive(s.info.id) }
        for i in state.messages.indices { state.messages[i].arrivesBy = state.messages[i].arrivesBy.map { max($0, now + Self.fileLimit) } }
        for i in state.sessions.indices where state.sessions[i].offlineSince != nil { state.sessions[i].offlineSince = now }
        for i in state.requests.indices where state.requests[i].waiterGoneSince != nil { state.requests[i].waiterGoneSince = now }
    }

    func isConnected(_ sessionId: String) -> Bool {
        inboxWaiters.contains { $0.sessionId == sessionId } || waiters.contains { w in index(w.requestId).map { state.requests[$0].request.sessionId } == sessionId }
    }

    private func checkSessions(_ t: Millis) {
        checkLives(t)
        for s in state.sessions {
            guard let since = s.offlineSince, !isListening(s), t - since >= Self.offlineGrace else { continue }
            for r in state.requests where r.isFromPlugin && r.request.sessionId == s.info.id { close(r.request.id, as: .cancelled) }
        }
        for r in state.requests where r.request.status.isOpen && r.needsWaiter {
            if let since = r.waiterGoneSince, t - since >= Self.offlineGrace { close(r.request.id, as: .cancelled) }
        }
    }

    private func dropStaleInbox(_ t: Millis) {
        for item in state.inbox where t - item.receivedAt >= Self.inboxLife {
            state.inbox.removeAll { $0.messageId == item.messageId }
            if let text = item.text { couldNotPass(text, session: item.sessionId); continue }
            setDelivery(item.messageId, .failed, .expired)
            alert(title: session(item.sessionId)?.info.name ?? "Messengera", body: tx("Your message couldn't be read for 7 days.", tr: "Mesajın 7 gün boyunca okunamadı."), sessionId: item.sessionId,
                  collapseId: "eski-\(item.messageId)", kind: .message, urgency: .normal)
        }
    }

    /// The next moment something can become due; at most 30 seconds away, so sleep and clock changes are noticed.
    func nextWake() -> Millis {
        let t = now
        var times = [t + 30_000]
        for r in state.requests where r.request.status.isOpen {
            times.append(r.request.expiresAt)
            if let g = r.waiterGoneSince { times.append(g + Self.offlineGrace) }
        }
        times += waiters.map(\.deadline) + inboxWaiters.map(\.deadline)
        times += state.sessions.compactMap { s in
            s.offlineSince.flatMap { $0 + Self.offlineGrace > t ? $0 + Self.offlineGrace : nil }
        }
        times += state.inbox.compactMap { $0.handedOutAt.map { $0 + Self.handoutLimit } }
        times += state.inbox.compactMap(\.heldUntil).filter { $0 > t }
        times += state.inbox.map { $0.receivedAt + Self.inboxLife }
        if state.messages.contains(where: { $0.isArriving == true }) {
            times += (state.messages.compactMap(\.arrivesBy) + state.inbox.map { $0.receivedAt + Self.fileLimit }).filter { $0 > t }
        }
        times += livesWake(t) + cardWake()
        if let c = call {
            times += c.nextWake(policy) + (recording?.nextWake ?? [])
            // Its time has come, but they are talking.
            if let at = liveNewsTime(c) { times.append(at > t ? at : t + 500) }
            if let at = screenWake(c) { times.append(max(at, isAnswering(c) ? t + 500 : t)) }
        }
        else if let from = canRingFrom { times += candidates().map { max($0.ringAt, from) } }
        if isLinkUp { times += (state.heldDecisions ?? []).map(\.until) }
        return max(times.min()!, t + 20)
    }

    func reschedule() {
        guard deps.runsTimer else { return }
        timer?.cancel()
        let delay = nextWake() - now
        timer = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(delay))) != nil else { return }
            await self?.tick()
        }
    }
}
