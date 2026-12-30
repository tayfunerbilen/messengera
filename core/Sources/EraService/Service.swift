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
    /// How long the answers took, by the turn of the text that answers.
    var times: [Int: TurnTimes] = [:]
    /// Of the answer that is being worked on.
    var answerTimes: TurnTimes?
    /// The call that ended last, while its numbers are still open.
    var timesOf: String?
    /// Told once that its call is over.
    var refusedCall: String?

    var link: (any PhoneLink)?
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
    private var pusher: (any PushSender)?
    private var keyProblem: String?
    /// Kept apart: chat notifications can work while rings are refused.
    private var pushProblems: [Push.Kind: String] = [:]
    /// Notifications that could not reach Apple, by the id of their request or message.
    private var unsentAlerts: [String: Push] = [:]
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
    /// Calls that are over while their last words are still being understood.
    var leaving: [Int: Call] = [:]
    /// When the session's latest turn began.
    private var workingSince: [String: Millis] = [:]
    /// When Claude last wrote to each chat, and when the phone last made a sound for it.
    private var replies: [String: (at: Millis, soundAt: Millis)] = [:]

    private struct Waiter { let id: UUID; let requestId: String; let deadline: Millis; let done: CheckedContinuation<WaitResult, Never> }
    private struct InboxWaiter { let id: UUID; let sessionId: String; let deadline: Millis; let done: CheckedContinuation<[InboxMessage], Never> }
    private var waiters: [Waiter] = []
    private var inboxWaiters: [InboxWaiter] = []
    /// Last sign of life per session.
    private var contact: [String: Millis] = [:]
    private var namesCheckedAt: [String: Millis] = [:]
    private var nameLookups: [String: Task<Void, Never>] = [:]
    /// Sessions whose name came from Claude Code, which beats every other source.
    private var hasName: Set<String> = []

    private var timer: Task<Void, Never>?
    private var lastTick: Millis
    private let startedAt: Millis

    static let requestLife: Millis = 24 * 3_600_000
    /// What the user said in a call waits this long for a session that is closed.
    static let asideLife: Millis = 7 * 86_400_000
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
        loadPusher()
        attachLink()
        if let id = state.currentCallId {
            log.write("call \(id) was cut by a restart")
            post(.callEnd(CallEnd(callId: id, reason: .failed)), ttl: 3_600)
            state.currentCallId = nil
        }
        // Its plugin says so again as soon as it is back.
        for i in state.sessions.indices { state.sessions[i].info.isWorking = false }
        // Sessions get time to come back after a restart of the service.
        for i in state.sessions.indices where state.sessions[i].offlineSince != nil { state.sessions[i].offlineSince = now }
        for i in state.requests.indices where state.requests[i].needsWaiter { state.requests[i].waiterGoneSince = now }
        if state.phone != nil { sendSnapshot() }
        log.write("service started, \(state.requests.filter { $0.request.status.isOpen }.count) open requests")
        changed()
    }

    public func stop() async {
        timer?.cancel(); timer = nil
        preparing.values.forEach { $0() }
        for c in leaving.values { settleTold(c) }
        if let c = call {
            settleTold(c)
            finishCall(c.id, reason: .failed, tell: true)
        }
        waiters.forEach { $0.done.resume(returning: WaitResult(status: "waiting")) }
        waiters = []
        inboxWaiters.forEach { $0.done.resume(returning: []) }
        inboxWaiters = []
        save()
        deps.keepAwake(false)
        // Lets the last messages reach the relay client, which keeps them on disk.
        try? await Task.sleep(for: .milliseconds(200))
        // The relay has deleted what arrived until now, so it has to be stored before the link is let go.
        await link?.stop()
        try? await Task.sleep(for: .milliseconds(50))
        await detachLink()
        await deps.coolDown()
    }

    private func removeUnusedFiles() {
        let used = Set((state.requests.flatMap(\.files) + state.messages.flatMap(\.files)).flatMap(\.localNames))
        for f in (try? FileManager.default.contentsOfDirectory(atPath: home.files.path)) ?? [] where !used.contains(f) {
            try? FileManager.default.removeItem(at: home.files.appendingPathComponent(f))
        }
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
        save()
        deps.keepAwake(state.phone != nil && state.requests.contains { $0.request.status.isOpen })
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
            for m in state.messages where m.isArriving == true { fetch(m.message.id) }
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
        case .callRequest(let r): phoneCalls(r)
        case .callAnswer(let r): phoneAnswered(r.callId)
        case .callUtterance(let u): phoneSpoke(u)
        case .callEnd(let e): phoneEnded(e)
        case .hello, .snapshot, .session, .request, .callRing, .callSay, .callSpeech, .callHint, .receipt: break
        case .callAudio(let v): phoneSpeaks(v)
        case .callStats(let s): phoneTells(s)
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
            p.hello = h; p.lastSeenAt = now
            state.phone = p
        } else {
            state.phone = PairedPhone(hello: h, pairedAt: now, lastSeenAt: now)
            log.write("phone paired")
        }
        callFound()
        sendSnapshot()
        changed()
    }

    /// The relay takes 256 KB per envelope and base64 adds a third.
    static let maxMessageBytes = 170_000

    private func sendSnapshot() {
        let open = state.requests.filter { $0.isPublished && $0.request.status.isOpen }.map(\.request)
        var closed = state.requests.filter { $0.isPublished && !$0.request.status.isOpen }
            .sorted { ($0.closedAt ?? 0) > ($1.closedAt ?? 0) }.prefix(20).map(\.request)
        var messages = Array(state.messages.filter(\.isPublished).map(\.message).suffix(200))
        var s = Snapshot(macName: macName, sessions: state.sessions.map(\.info), requests: open + closed, messages: messages, voices: speaker?.voices)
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
        guard !i.sessionId.isEmpty, i.kind != .talk else { throw EraFailure("sessionId boş olamaz.") }
        let paths = i.images ?? [], home = home
        let files = paths.isEmpty ? [] : try await prepare { try await Attachments.prepare(paths: paths, cwd: i.cwd, home: home) }
        let wasOn = session(i.sessionId)?.info.isEnabled
        touch(i.sessionId, cwd: i.cwd, plugin: fromPlugin, name: nil)
        await refreshName(i.sessionId, wait: true)
        if fromPlugin, wasOn == true, session(i.sessionId)?.info.isEnabled == false {
            Attachments.remove(files, home: home)
            throw EraFailure("Bu sohbette aramalar kapatıldı.")
        }
        let name = session(i.sessionId)?.info.name ?? Self.folder(i.cwd)

        let t = RequestTexts(i, sessionName: name)
        // Every question and every option counts: "Hayır, hepsini sil" is dangerous even below a harmless question.
        let asked = ([t.prompt] + (i.questions ?? []).map(\.id)).joined(separator: "\n")
        let yesLabel = (i.choices ?? []).isEmpty && (i.questions ?? []).isEmpty ? RequestTexts.yesLabel(i.yesLabel) : nil
        let options = ((i.choices ?? []) + (i.questions ?? []).flatMap { $0.choices ?? [] }).map { "\($0.label) \($0.detail ?? "")" } + [yesLabel].compactMap { $0 }
        var risk = deps.assessRisk(RiskInput(kind: i.kind, toolName: i.toolName, toolInput: i.toolInput, detail: i.detail ?? t.detail,
                                             prompt: asked, summary: ([t.summary] + options).joined(separator: "\n"), requested: i.risk))
        // Not for a question that asks for leave to nothing: `assessRisk` sees to that.
        // "Tabloları silmem gerekiyor" may stand in an earlier message of the same turn, above a mere "Devam edeyim mi?".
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
        let request = EraRequest(sessionId: i.sessionId, sessionName: name, kind: i.kind, risk: risk, title: t.title, summary: t.summary,
                                 prompt: t.prompt, detail: t.detail, newDetail: t.newDetail, toolName: i.toolName, choices: RequestInput.choices(i.choices),
                                 questions: questions, yesLabel: risk == .high ? nil : yesLabel, createdAt: at, expiresAt: at + Self.requestLife)
        guard ((try? EraJSON.encode(Message.request(request)).count) ?? .max) <= Self.maxMessageBytes else {
            Attachments.remove(files, home: home)
            throw EraFailure("Soru çok uzun; özeti ya da seçenekleri kısalt.")
        }
        var r = StoredRequest(request: request, files: files, isFromPlugin: fromPlugin, needsWaiter: needsWaiter)
        r.waiterGoneSince = needsWaiter ? at : nil
        r.shownAt = stamp(i.sessionId)
        let asks = i.kind != .stopped || [i.prompt, i.detail, i.summary].contains { $0.map(deps.needsAnswer) ?? false }
        r.ringAt = policy.firstRing(kind: i.kind, createdAt: at, asksSomething: asks).map { first in grace.map { at + $0 } ?? first }
        if i.kind == .stopped {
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

    public func message(sessionId: String, cwd: String, text: String, images: [String], fromPlugin: Bool, isQuiet: Bool = false) async throws -> String {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty || !images.isEmpty else { throw EraFailure("Mesaj boş olamaz.") }
        let home = home
        let files = images.isEmpty ? [] : try await prepare { try await Attachments.prepare(paths: images, cwd: cwd, home: home) }
        touch(sessionId, cwd: cwd, plugin: fromPlugin, name: nil)
        await refreshName(sessionId, wait: true)
        return add(body, files: files, session: sessionId, isQuiet: isQuiet)
    }

    /// `place`: among several that are added at once. The phone sorts by time.
    private func add(_ text: String, files: [LocalFile], session: String, isQuiet: Bool, place: Int = 0) -> String {
        let m = ChatMessage(sessionId: session, author: .agent, text: RequestTexts.cut(text, ChatMessage.maxText), createdAt: stamp(session) + Millis(place))
        state.messages.append(StoredMessage(message: m, files: files, isPublished: false, isQuiet: isQuiet))
        changed()
        publish(m.id)
        return m.id
    }

    /// Off this actor: a video takes a minute.
    private func prepare<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let id = UUID(), task = Task.detached(operation: work)
        preparing[id] = { task.cancel() }
        defer { preparing[id] = nil }
        return try await task.value
    }

    struct FilesReply: Codable, Sendable, Equatable { var messageIds: [String]; var refused: [RefusedFile] }

    /// What Claude handed over in the session. `isHere`: the user reads on the phone now; otherwise it arrives without a sound.
    func files(_ paths: [String], sessionId: String, cwd: String, text: String?, isHere: Bool) async throws -> FilesReply {
        guard session(sessionId)?.info.isEnabled == true else { throw EraFailure("Bu sohbette aramalar kapalı.") }
        guard !paths.isEmpty else { throw EraFailure("Dosya seçilmedi.") }
        touch(sessionId, cwd: cwd, plugin: true, name: nil)
        let home = home, phone = state.phone?.pairedAt
        let (files, refused) = try await prepare { try await Attachments.take(paths: paths, cwd: cwd, home: home) }
        await refreshName(sessionId, wait: true)
        do {
            guard !files.isEmpty else { throw Attachments.failure(refused) }
            // Much can happen during a minute.
            guard session(sessionId)?.info.isEnabled == true else { throw EraFailure("Bu sohbette aramalar kapatıldı.") }
            guard state.phone?.pairedAt == phone else { throw EraFailure("Telefonla eşleştirme bu sırada değişti.") }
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
    /// The phone makes a sound for the first message after a silence, and for the end of a turn that took a while.
    func reply(sessionId: String, cwd: String, text: String, isLast: Bool = false) async throws -> String {
        guard session(sessionId)?.info.isEnabled == true else { throw EraFailure("Bu sohbette aramalar kapalı.") }
        return try await message(sessionId: sessionId, cwd: cwd, text: text, images: [], fromPlugin: true, isQuiet: !sounds(sessionId, isLast: isLast))
    }

    private func sounds(_ sessionId: String, isLast: Bool = false) -> Bool {
        let last = replies[sessionId] ?? (at: 0, soundAt: 0)
        let sounds = now - last.at >= Self.quietAfter || isLast && now - last.soundAt >= Self.quietAfter
        replies[sessionId] = (at: now, soundAt: sounds ? now : last.soundAt)
        return sounds
    }

    /// Something about the session that Claude did not write: "Kullanım sınırına ulaşıldı." It asks nothing, but the user has to know.
    func note(sessionId: String, cwd: String, text: String) async throws -> String {
        guard session(sessionId)?.info.isEnabled == true else { throw EraFailure("Bu sohbette aramalar kapalı.") }
        let body = RequestTexts.cut(text.trimmingCharacters(in: .whitespacesAndNewlines), 300)
        guard !body.isEmpty else { throw EraFailure("Mesaj boş olamaz.") }
        touch(sessionId, cwd: cwd, plugin: true, name: nil)
        await refreshName(sessionId, wait: true)
        let id = systemMessage(body, session: sessionId)
        // The last words of the turn may have made a sound a moment ago.
        let isHeard = now - (replies[sessionId]?.soundAt ?? 0) < 10_000
        alert(title: session(sessionId)?.info.name ?? "Messengera", body: body, sessionId: sessionId, collapseId: id, kind: .message, urgency: isHeard ? .quiet : .normal)
        changed()
        return id
    }
    private static let quietAfter: Millis = 60_000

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
        let lostWords = lost == 1 ? "Bir dosya gönderilemedi; Mac'te bakabilirsin." : "\(lost) dosya gönderilemedi; Mac'te bakabilirsin."
        if let i = index(id) {
            state.requests[i].request.attachments = attachments
            state.requests[i].isPublished = true
            let r = state.requests[i].request
            // The request card shows the attachments; the chat line only refers to it.
            let m = ChatMessage(sessionId: r.sessionId, author: .agent, text: [r.summary, r.prompt].filter { !$0.isEmpty }.joined(separator: "\n\n"), requestId: r.id,
                                createdAt: state.requests[i].shownAt ?? r.createdAt)
            state.messages.append(StoredMessage(message: m))
            if let s = session(r.sessionId) { post(.session(s.info)) }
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
            if let s { post(.session(s.info)) }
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
        if !spoken, let c = call, c.requestId == id, c.ending == nil, !(c.isBusy && c.isListening) {
            keep(c.aside, for: id)
            call?.aside = nil
        }
        var outcome = outcome
        // Words that came with a "no" or a note can still sound like an order to do the risky thing.
        if state.requests[i].request.risk == .high, !isProven, !spoken, state.requests[i].request.kind != .stopped, let o = outcome, o.verdict == .deny || o.verdict == .instruct,
           let t = o.text, !t.contains(ApprovalNote.text), RiskPolicy.isRiskyInstruction(t) {
            outcome?.text = t + " " + ApprovalNote.text
        }
        state.requests[i].request.status = status
        state.requests[i].request.outcome = outcome.map(RequestTexts.describe) ?? note
        state.requests[i].outcome = outcome
        state.requests[i].decisionId = decisionId
        state.requests[i].closedAt = now
        state.requests[i].ringAt = nil
        Attachments.remove(state.requests[i].files, home: home)
        state.requests[i].files = []
        let r = state.requests[i]
        log.write("request \(id) \(status.rawValue)\(outcome.map { " " + $0.verdict.rawValue } ?? "")")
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
        guard let i = index(id) else { throw EraFailure("Soru bulunamadı: \(id)") }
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
        guard reason == .cancelled || reason == .resolvedLocally else { throw EraFailure("Geçersiz neden: \(reason.rawValue)") }
        guard requestId != nil || sessionId != nil else { throw EraFailure("requestId ya da sessionId gerekli.") }
        if let s = sessionId ?? requestId.flatMap(index).map({ state.requests[$0].request.sessionId }) { contact[s] = now }
        for r in state.requests where r.request.status.isOpen && (r.request.id == requestId || (requestId == nil && r.request.sessionId == sessionId)) {
            close(r.request.id, as: reason, note: byChat ? "Sohbetten cevapladın" : nil)
        }
    }

    /// `mayWait` is false when the decision has been held already.
    private func receive(_ d: Decision, mayWait: Bool = true) {
        guard let p = state.phone?.hello else { return }
        let r = index(d.requestId).map { state.requests[$0] }
        let receipt: DecisionReceipt
        if let r, r.decisionId == d.id, d.isSigned(by: d.channel == .biometric ? p.biometricKey : p.tapKey) {
            // The phone repeats a tap when it missed our receipt.
            receipt = DecisionReceipt(decisionId: d.id, requestId: d.requestId, result: .accepted, message: "Cevabın zaten ulaşmıştı.")
        } else {
            switch DecisionCheck.check(d, for: r?.request, tapKey: p.tapKey, biometricKey: p.biometricKey, now: now) {
            case .accepted(let outcome):
                if mayWait, now - d.createdAt > Self.staleDecision { return hold(d) }
                replaceHeld(by: d)
                if let i = index(d.requestId) { state.requests[i].answeredAt = d.createdAt }
                let someoneWaits = waiters.contains { $0.requestId == d.requestId }
                close(d.requestId, as: .decided, outcome: outcome, decisionId: d.id, isProven: d.channel == .biometric)
                receipt = DecisionReceipt(decisionId: d.id, requestId: d.requestId, result: .accepted,
                                          message: someoneWaits ? "Cevabın iletildi, Claude devam ediyor." : "Cevabın alındı. Claude hazır olunca iletilecek.")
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
        post(.receipt(DecisionReceipt(decisionId: d.id, requestId: d.requestId, result: .alreadyDecided, message: "Bunun yerine sonraki cevabın geçerli.")), ttl: 86_400)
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

    private func updateSession(_ id: String, _ change: (inout StoredSession) -> Void) {
        guard let i = state.sessions.firstIndex(where: { $0.info.id == id }) else { return }
        let before = state.sessions[i].info
        change(&state.sessions[i])
        var after = state.sessions[i].info
        after.lastActivityAt = before.lastActivityAt
        guard after != before else { return }
        post(.session(state.sessions[i].info))
        guard after.name != before.name else { return }
        for r in state.requests.indices where state.requests[r].request.sessionId == id && state.requests[r].request.status.isOpen {
            state.requests[r].request.sessionName = after.name
            if state.requests[r].isPublished { post(.request(state.requests[r].request)) }
        }
    }

    /// The plugin asked for something, so its session is alive, whatever we thought before.
    private func seen(_ id: String) {
        contact[id] = now
        if let s = session(id), s.hasPlugin, !s.info.isOnline { updateSession(id) { $0.info.isOnline = true; $0.offlineSince = nil } }
    }

    private func touch(_ id: String, cwd: String, plugin: Bool, name: String?) {
        contact[id] = now
        if session(id) == nil {
            let info = SessionInfo(id: id, name: name ?? Self.folder(cwd), project: Self.folder(cwd), isEnabled: plugin, isOnline: plugin, lastActivityAt: now)
            state.sessions.append(StoredSession(info: info, ownName: info.name, cwd: cwd, hasPlugin: plugin))
            post(.session(info))
        }
        updateSession(id) {
            $0.info.lastActivityAt = now
            if plugin { $0.hasPlugin = true; $0.info.isOnline = true; $0.offlineSince = nil }
        }
    }

    public struct SessionReply: Codable, Sendable, Equatable { public var enabled: Bool; public var phonePaired: Bool }

    public func updateSession(id: String, cwd: String, name: String?, enabled: Bool?, online: Bool, working: Bool = false) async throws -> SessionReply {
        guard !id.isEmpty else { throw EraFailure("sessionId boş olamaz.") }
        let isOn = enabled ?? session(id)?.info.isEnabled ?? false
        if isOn || session(id) != nil {
            let given = name?.trimmingCharacters(in: .whitespacesAndNewlines)
            touch(id, cwd: cwd, plugin: true, name: given?.isEmpty == false ? given : nil)
            if working, session(id)?.info.isWorking != true { workingSince[id] = now }
            updateSession(id) {
                $0.info.isEnabled = isOn
                $0.info.isOnline = online
                $0.info.isWorking = isOn && online && working
                $0.offlineSince = online ? nil : now
                if let given, !given.isEmpty, !hasName.contains(id) { $0.setOwnName(given) }
            }
            if !isOn {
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

    private func receive(_ c: ChatMessage) {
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
            m.attachments = Array(c.attachments.filter { $0.mime.hasPrefix("image/") && $0.size <= Self.maxPicture }.prefix(Attachments.maxCount))
        }
        // Swiping a question to answer it means the question.
        if m.requestId == nil, let quoted = m.quote?.messageId, let id = state.messages.first(where: { $0.message.id == quoted })?.message.requestId, openRequest(id) != nil { m.requestId = id }
        let target = session(c.sessionId), isEmpty = m.text.isEmpty && m.attachments.isEmpty
        let canDeliver = target?.hasPlugin == true && target?.info.isEnabled == true && !isEmpty
        // Nobody reads the chat of such a session, but its `era call` waits for exactly this answer. Words never approve.
        let answered = canDeliver || m.text.isEmpty ? nil : m.requestId.flatMap(openRequest).flatMap { $0.request.sessionId == m.sessionId ? $0.request.id : nil }
        m.delivery = canDeliver ? .queued : answered != nil ? .delivered : .failed
        var stored = StoredMessage(message: m)
        if canDeliver, !m.attachments.isEmpty { stored.isArriving = true }
        state.messages.append(stored)
        if canDeliver { state.inbox.append(InboxItem(messageId: m.id, sessionId: m.sessionId, receivedAt: now)) }
        // The user is here and talking: calls are welcome again, but not in the middle of typing.
        updateSession(m.sessionId) { $0.mutedUntil = nil; $0.info.lastActivityAt = now }
        for i in state.requests.indices where state.requests[i].request.sessionId == m.sessionId {
            if let at = state.requests[i].ringAt { state.requests[i].ringAt = max(at, now + policy.pauseAfterChat) }
        }
        post(.chat(m))
        if let answered {
            close(answered, as: .decided, outcome: Outcome(verdict: .instruct, text: forSession(stored, receivedAt: now), spoken: false))
        }
        if stored.isArriving == true { fetch(m.id) }
        feedInbox(m.sessionId)
        changed()
    }
    private static let maxPicture = 14 << 20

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
            var wait = deps.uploadRetry, tries = 0
            while parts.count <= m.attachments.firstIndex(of: a) ?? 0 {
                guard lid == linkId, let l = link else { return }
                do { parts.append(try await l.download(a.id)) } catch {
                    tries += 1
                    if case RelayError.http(404) = error { return fetched(id, nil) }
                    guard tries < 10 else { return fetched(id, nil) }
                    try? await Task.sleep(for: .seconds(wait))
                    wait = min(wait * 2, 30)
                }
            }
        }
        guard lid == linkId else { return }
        var result: (text: String?, pictures: [String]) = (nil, [])
        if m.voice != nil {
            let file = home.temp.appendingPathComponent("\(UUID().uuidString).m4a")
            defer { try? FileManager.default.removeItem(at: file) }
            let context = Array(state.messages.map(\.message).filter { $0.sessionId == m.sessionId && $0.id != id }.suffix(12))
            guard let sound = parts.first, (try? SafeFile.write(sound, to: file)) != nil else { return fetched(id, nil) }
            result.text = await deps.readVoice(file, session(m.sessionId)?.info.name ?? "", context, config.voice(home: home)) ?? ""
        } else {
            let home = home, ids = m.attachments.map { _ in UUID().uuidString.lowercased() }
            let paths = await Task.detached { zip(parts, ids).compactMap { try? Pictures.store($0, id: $1, home: home) } }.value
            guard !paths.isEmpty else { return fetched(id, nil) }
            result.pictures = paths
        }
        guard lid == linkId else { return }
        fetched(id, result)
        // The phone keeps its own copy.
        let l = link
        for a in m.attachments { try? await l?.deleteBlob(a.id) }
    }

    /// `result` is nil when it could not be fetched; an empty text means that nobody understood the voice.
    private func fetched(_ id: String, _ result: (text: String?, pictures: [String])?) {
        guard let i = state.messages.firstIndex(where: { $0.message.id == id && $0.isArriving == true }) else { return }
        state.messages[i].isArriving = nil
        let sid = state.messages[i].message.sessionId
        if let text = result?.text { state.messages[i].message.text = RequestTexts.cut(text, ChatMessage.maxText) }
        if result?.text == "" { state.messages[i].message.voice?.isUnclear = true }
        if result == nil || result?.text == "" {
            log.write("message \(id) \(result == nil ? "could not be fetched" : "was not understood")")
            state.inbox.removeAll { $0.messageId == id }
            setDelivery(id, .failed)
        } else {
            if let p = result?.pictures, !p.isEmpty { state.messages[i].pictures = p }
            post(.chat(state.messages[i].message))
        }
        feedInbox(sid)
        changed()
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
    func systemMessage(_ text: String, session: String, request: String? = nil) -> String {
        let m = ChatMessage(sessionId: session, author: .system, text: text, requestId: request, createdAt: stamp(session))
        state.messages.append(StoredMessage(message: m))
        post(.chat(m))
        return m.id
    }

    func spokenMessage(_ text: String, session: String, request: String?) {
        let m = ChatMessage(sessionId: session, author: .user, text: text, requestId: request, isSpoken: true, createdAt: stamp(session))
        state.messages.append(StoredMessage(message: m))
        post(.chat(m))
    }

    private func takeInbox(_ sessionId: String) -> [InboxMessage] {
        var out: [InboxMessage] = []
        // Words from a call name no request. While the session is blocked in a dialog or a call, they would be taken for its answer.
        // The same goes for a stopped session while the call is about its question.
        let discussed = call?.phase == .active && call?.ending == nil ? call?.requestId : nil
        let isBlocked = state.requests.contains { $0.request.sessionId == sessionId && $0.request.status.isOpen && ($0.request.kind != .stopped || $0.request.id == discussed) }
        for i in state.inbox.indices where state.inbox[i].sessionId == sessionId && state.inbox[i].handedOutAt == nil {
            let item = state.inbox[i]
            if let text = item.text {
                guard !isBlocked, (item.heldUntil ?? 0) <= now else { continue }
                out.append(InboxMessage(id: item.messageId, text: text, requestId: nil))
            } else {
                guard let m = state.messages.first(where: { $0.message.id == item.messageId }) else { continue }
                if m.isArriving == true { break }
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
        if let q = m.quote { parts.append(q.author == .user ? "[Daha önce yazdığım mesaja ek: “\(q.text)”]" : "[Şu mesajına cevap: “\(q.text)”]") }
        if m.voice != nil { parts.append("[Sesli mesaj, yazıya döküldü] \(m.text)") } else if !m.text.isEmpty { parts.append(m.text) }
        if let p = s.pictures, !p.isEmpty { parts.append("[Telefondan \(p.count == 1 ? "bir görsel" : "\(p.count) görsel") gönderdim, dosyadan bak: \(p.joined(separator: ", "))]") }
        if isAboutHighRisk(m, receivedAt: at) { parts.append(ApprovalNote.text) }
        // One line for a plain message, as if it had been typed.
        return parts.joined(separator: parts.count == 2 && m.quote == nil && s.pictures == nil ? " " : "\n\n")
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

    func feedInbox(_ sessionId: String) {
        // The newest reader: an older one may be left over from a listener that has stopped caring.
        guard let i = inboxWaiters.lastIndex(where: { $0.sessionId == sessionId }) else { return }
        let found = takeInbox(sessionId)
        guard !found.isEmpty else { return }
        inboxWaiters.remove(at: i).done.resume(returning: found)
        contact[sessionId] = now
    }

    public func inbox(_ sessionId: String, timeoutMs: Millis) async -> [InboxMessage] {
        seen(sessionId)
        let found = takeInbox(sessionId)
        if !found.isEmpty { changed(); return found }
        guard timeoutMs > 0 else { return [] }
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
        w.done.resume(returning: [])
    }

    /// The reader vanished before it got the messages: offer them again.
    public func returnToInbox(_ ids: [String]) {
        for i in state.inbox.indices where ids.contains(state.inbox[i].messageId) { state.inbox[i].handedOutAt = nil }
        changed()
    }

    /// Repeating it changes nothing. Words from a call leave no trace here, so an unknown id is no mistake.
    public func acknowledge(messageId: String, delivered: Bool) {
        guard let i = state.inbox.firstIndex(where: { $0.messageId == messageId }) else { return }
        let item = state.inbox.remove(at: i)
        seen(item.sessionId)
        if !delivered, let text = item.text { couldNotPass(text, session: item.sessionId) }
        setDelivery(messageId, delivered ? .delivered : .failed)
        changed()
    }

    private func setDelivery(_ id: String, _ d: ChatMessage.Delivery) {
        guard let i = state.messages.firstIndex(where: { $0.message.id == id }) else { return }
        state.messages[i].message.delivery = d
        post(.chat(state.messages[i].message))
    }

    // MARK: Push

    /// One question, one interruption: a request that will ring only appears in the list, and makes a sound when nobody answers the ring.
    /// `isMissed`: that ring is over. It takes the place of the first notification. `canRing` is false while the relay stays away.
    func alert(_ s: StoredRequest, isMissed: Bool = false, canRing: Bool = true) {
        let r = s.request, text = AlertText(r)
        let isDeclined = (session(r.sessionId)?.mutedUntil ?? 0) > now
        let willRing = canRing && s.ringAt != nil && !isDeclined && pusher != nil && state.phone?.hello.voipToken != nil
        let urgency: PushPayload.Urgency = isMissed ? .normal : willRing ? .quiet : r.kind == .stopped || isDeclined ? .normal : .urgent
        if let i = index(r.id) { state.requests[i].isAlertQuiet = willRing && !isMissed ? true : nil }
        alert(title: r.sessionName, body: isMissed ? "Cevapsız sesli arama\n\(text.body)" : text.body, sessionId: r.sessionId, request: r, collapseId: r.id,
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
    private func alert(title: String, body: String, sessionId: String, request r: EraRequest? = nil, collapseId: String, kind: AlertKind, isWhole: Bool = true, urgency: PushPayload.Urgency) {
        guard let p = state.phone, let token = p.hello.alertToken else { return }
        let urgency = (session(sessionId)?.info.settings?.mutedUntil ?? 0) > now ? .quiet : urgency
        // Apple takes 4 KB, encrypted and in base64.
        let shown = RequestTexts.cut(Redactor.redact(body), 400, bytes: 1_400), isComplete = isWhole && shown == body
        // What was cut or blacked out may be what matters.
        let kind = kind == .yesno && !isComplete ? .decide : kind
        let content = AlertContent(title: RequestTexts.cut(Redactor.redact(title), 80, bytes: 300), body: shown, sessionId: sessionId, requestId: r?.id, kind: kind, isComplete: isComplete,
                                   actionHash: kind == .yesno ? r?.actionHash : nil, yesTitle: kind == .yesno ? r.map(AlertText.yesTitle) : nil)
        push(.alert, token: token, collapseId: collapseId, expiresAt: now + Self.requestLife) { try PushPayload.alert(content, urgency: urgency, channel: $0) }
    }

    func push(_ ring: CallRing) {
        guard let token = state.phone?.hello.voipToken else { return }
        var r = ring
        r.callerName = Redactor.redact(ring.callerName)
        push(.voip, token: token, collapseId: nil, expiresAt: ring.expiresAt) { [r] in try PushPayload.voip(r, channel: $0) }
    }

    private func push(_ kind: Push.Kind, token: String, collapseId: String?, expiresAt: Millis, payload: (SecureChannel) throws -> Data) {
        guard let channel, let p = state.phone, let data = try? payload(channel) else { return }
        let push = Push(kind: kind, token: token, bundleId: p.hello.bundleId, environment: p.workingEnvironment ?? p.hello.pushEnvironment,
                        payload: data, expiresAt: expiresAt, collapseId: collapseId)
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
        switch result {
        case .sent(let env):
            pushProblems[p.kind] = nil
            if env != state.phone?.hello.pushEnvironment { state.phone?.workingEnvironment = env }
        case .tokenGone:
            log.write("\(p.kind.rawValue) push token is no longer valid")
            pushProblems[p.kind] = "Telefonun bildirim adresi geçersiz; Messengera'yı telefonda bir kez aç."
            if p.kind == .voip, state.phone?.hello.voipToken == p.token { state.phone?.hello.voipToken = nil }
            if p.kind == .alert, state.phone?.hello.alertToken == p.token { state.phone?.hello.alertToken = nil }
        case .failed(let why), .unreachable(let why):
            if case .unreachable = result, p.kind == .alert, let id = p.collapseId, state.phone != nil, p.rounds < Self.maxPushRounds {
                unsentAlerts[id] = p
                unsentAlerts[id]?.rounds += 1
            }
            log.write("\(p.kind.rawValue) push failed: \(why)")
            pushProblems[p.kind] = p.kind == .voip ? "Arama bildirimi gönderilemedi (\(why))." : "Bildirim gönderilemedi (\(why))."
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
            throw EraFailure("Aktarıcı ayarlı değil. Önce 'era setup' çalıştır.")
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
        guard let p = secrets.pairing, state.phone == nil else { throw EraFailure("Bekleyen bir eşleştirme yok.") }
        do { return try offer(p, code: try await deps.newCode(p)) } catch { throw Self.explain(error, relay: p.relay) }
    }

    private func offer(_ p: RelayConfig, code: String) throws -> Offer {
        Offer(url: try PairingCode(relay: p.relay, room: p.room, code: code, key: p.rootKey, macName: macName).url.absoluteString,
              expiresAt: now + 10 * 60_000)
    }

    public func unpair() async throws {
        await leaveRoom()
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
        case RelayError.http(401): EraFailure("Aktarıcı parolayı kabul etmedi. 'era setup' ile düzelt.")
        case RelayError.http(429): EraFailure("Aktarıcı çok fazla deneme gördü. Bir dakika sonra tekrar dene.")
        case RelayError.http(let c): EraFailure("Aktarıcı \(c) hatası verdi: \(relay)")
        default: EraFailure("Aktarıcıya ulaşılamadı: \(relay)")
        }
    }

    // MARK: Status

    public struct Status: Codable, Sendable {
        public struct Item: Codable, Sendable { public var id, session, kind, status, risk, title: String; public var outcome: String?; public var createdAt: Millis; public var ringAt: Millis? }
        public struct SessionItem: Codable, Sendable { public var id, name, project: String; public var enabled, online: Bool; public var mutedUntil: Millis? }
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
                                                    online: $0.info.isOnline, mutedUntil: $0.quietUntil > now ? $0.quietUntil : nil) },
               requests: state.requests.map { .init(id: $0.request.id, session: $0.request.sessionName, kind: $0.request.kind.rawValue,
                                                    status: $0.request.status.rawValue, risk: $0.request.risk.rawValue, title: $0.request.title,
                                                    outcome: $0.request.outcome, createdAt: $0.request.createdAt,
                                                    ringAt: call?.requestId == $0.request.id ? nil : ringTime($0)) })
    }

    // MARK: Time

    /// The request's own schedule and the session's mute together; nil means chat only.
    private func ringTime(_ r: StoredRequest) -> Millis? { r.ringAt.map { max($0, session(r.request.sessionId)?.quietUntil ?? 0) } }

    /// The session was closed; its requests are kept for a minute in case it comes back.
    func isGone(_ r: StoredRequest) -> Bool { r.isFromPlugin && session(r.request.sessionId)?.offlineSince != nil }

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
        for s in state.sessions { contact[s.info.id] = now }
        for i in state.sessions.indices where state.sessions[i].offlineSince != nil { state.sessions[i].offlineSince = now }
        for i in state.requests.indices where state.requests[i].waiterGoneSince != nil { state.requests[i].waiterGoneSince = now }
    }

    private func isConnected(_ sessionId: String) -> Bool {
        inboxWaiters.contains { $0.sessionId == sessionId } || waiters.contains { w in index(w.requestId).map { state.requests[$0].request.sessionId } == sessionId }
    }

    private func checkSessions(_ t: Millis) {
        for s in state.sessions where s.hasPlugin && s.info.isOnline && !isConnected(s.info.id) && t - (contact[s.info.id] ?? startedAt) >= Self.silenceLimit {
            updateSession(s.info.id) { $0.info.isOnline = false; $0.info.isWorking = false; $0.offlineSince = t }
        }
        for s in state.sessions {
            guard let since = s.offlineSince, t - since >= Self.offlineGrace else { continue }
            for r in state.requests where r.isFromPlugin && r.request.sessionId == s.info.id { close(r.request.id, as: .cancelled) }
        }
        for r in state.requests where r.request.status.isOpen && r.needsWaiter {
            if let since = r.waiterGoneSince, t - since >= Self.offlineGrace { close(r.request.id, as: .cancelled) }
        }
    }

    private func dropStaleInbox(_ t: Millis) {
        for item in state.inbox where t - item.receivedAt >= (item.text == nil ? Self.requestLife : Self.asideLife) {
            state.inbox.removeAll { $0.messageId == item.messageId }
            if let text = item.text { couldNotPass(text, session: item.sessionId) }
            setDelivery(item.messageId, .failed)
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
        if let c = call { times += c.nextWake(policy) + (recording?.nextWake ?? []) }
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
