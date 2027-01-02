import CryptoKit
import EraCore
import EraVoice
import Foundation
import Testing
@testable import EraService

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t: Millis = 1_800_000_000_000
    var now: Millis { lock.lock(); defer { lock.unlock() }; return t }
    func advance(_ seconds: Double) { lock.lock(); t += Millis(seconds * 1000); lock.unlock() }
}

/// Records what the Mac sends and lets a test play the phone.
actor FakeLink: PhoneLink {
    nonisolated let events: AsyncStream<RelayEvent>
    private nonisolated let yield: AsyncStream<RelayEvent>.Continuation
    private(set) var sent: [Message] = []
    private(set) var blobs: [String: Data] = [:]
    private(set) var deleted: [String] = []
    var uploadFailures: [any Error] = []
    private var refuses: @Sendable (Data) -> Bool = { _ in false }
    private var refusal: any Error = RelayError.http(413)
    init() { (events, yield) = AsyncStream.makeStream(of: RelayEvent.self) }

    func start() { yield.yield(.connected) }
    func stop() { if let last { yield.yield(.message(last)) } }
    func send(_ m: Message, ttl: TimeInterval) { sent.append(m) }
    func upload(_ d: Data) throws -> String {
        if !uploadFailures.isEmpty { throw uploadFailures.removeFirst() }
        if refuses(d) { throw refusal }
        let id = UUID().uuidString.lowercased()
        blobs[id] = d
        return id
    }
    private var isDownloadFailing = false
    func failDownloads(_ on: Bool) { isDownloadFailing = on }
    func download(_ id: String) throws -> Data {
        if isDownloadFailing { throw RelayError.offline }
        guard let d = blobs[id] else { throw RelayError.http(404) }
        return d
    }
    func deleteBlob(_ id: String) { blobs[id] = nil; deleted.append(id) }

    nonisolated func phone(_ m: Message) { yield.yield(.message(m)) }
    nonisolated func event(_ e: RelayEvent) { yield.yield(e) }
    private var last: Message?
    /// Received in the moment in which the service ends the connection.
    func deliverWhenStopped(_ m: Message) { last = m }
    func failUploads(_ e: [any Error]) { uploadFailures = e }
    func refuse(_ e: any Error = RelayError.http(413), _ which: @escaping @Sendable (Data) -> Bool) { refusal = e; refuses = which }
    func put(_ d: Data) -> String { let id = UUID().uuidString.lowercased(); blobs[id] = d; return id }
    func keep(_ d: Data, as id: String) { blobs[id] = d }
    func clear() { sent = [] }

    var says: [CallSay] { sent.compactMap { if case .callSay(let s) = $0 { s } else { nil } } }
    var rings: [CallRing] { sent.compactMap { if case .callRing(let r) = $0 { r } else { nil } } }
    var ends: [CallEnd] { sent.compactMap { if case .callEnd(let e) = $0 { e } else { nil } } }
    var receipts: [DecisionReceipt] { sent.compactMap { if case .receipt(let r) = $0 { r } else { nil } } }
    var requests: [EraRequest] { sent.compactMap { if case .request(let r) = $0 { r } else { nil } } }
    var chats: [ChatMessage] { sent.compactMap { if case .chat(let c) = $0 { c } else { nil } } }
    var snapshots: [Snapshot] { sent.compactMap { if case .snapshot(let s) = $0 { s } else { nil } } }
}

/// Connects only when the test says so.
actor QuietLink: PhoneLink {
    nonisolated let events: AsyncStream<RelayEvent>
    nonisolated let yield: AsyncStream<RelayEvent>.Continuation
    init() { (events, yield) = AsyncStream.makeStream(of: RelayEvent.self) }
    func start() {}
    func stop() {}
    func send(_ m: Message, ttl: TimeInterval) {}
    func upload(_ d: Data) throws -> String { throw RelayError.offline }
    func download(_ id: String) throws -> Data { throw RelayError.offline }
    func deleteBlob(_ id: String) {}
}

/// Plays back prepared steps, one per utterance.
actor FakeConversation: Conversation {
    let opening: Step
    var steps: [Step]
    /// `hear` waits until `release()`.
    var isHeld: Bool
    private(set) var isClosed = false
    private(set) var heard: [Data] = []
    private var gate: [CheckedContinuation<Void, Never>] = []
    init(opening: Step = Step(text: "Form hazır. Göndereyim mi?", expects: .reply), steps: [Step] = [], isHeld: Bool = false) {
        self.opening = opening; self.steps = steps; self.isHeld = isHeld
    }
    private(set) var views: [LiveView] = []
    func sees(_ live: LiveView) { views.append(live) }
    private(set) var greeted: Bool?
    func open(greets: Bool) async -> Step { greeted = greets; return opening }
    /// What the phone had said when it was interrupted.
    private(set) var over: [String] = []
    func hear(wav: URL, over spoken: String) async -> Step { over.append(spoken); return await hear(wav: wav) }
    func hear(wav: URL) async -> Step {
        heard.append((try? Data(contentsOf: wav)) ?? Data())
        if isHeld { await withCheckedContinuation { gate.append($0) } }
        // Closing ends the interpreter in the middle of its work.
        if isClosed { return Step(text: "Cevabını şu an yorumlayamıyorum.", expects: .reply) }
        return steps.isEmpty ? Step(text: "Anlayamadım.", expects: .reply) : steps.removeFirst()
    }
    func hold() { isHeld = true }
    func release() { isHeld = false; gate.forEach { $0.resume() }; gate = [] }
    func close() async { isClosed = true }
    /// What it does on the screen, one step per `act`. A held one ends when it is cancelled.
    private(set) var acts: [Step] = []
    private(set) var acted = 0, hadHands: [Bool] = []
    private var isActHeld = false
    func will(act steps: Step..., isHeld: Bool = false) { acts += steps; isActHeld = isHeld }
    func letAct() { isActHeld = false }
    func gets(_ hands: (any Hands)?) { hadHands.append(hands != nil) }
    func act() async -> Step {
        acted += 1
        let step = acts.isEmpty ? Step(text: "", expects: .reply) : acts.removeFirst()
        while isActHeld, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(2)) }
        return step
    }
}

final class Shared<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    var value: T { get { lock.lock(); defer { lock.unlock() }; return v } set { lock.lock(); v = newValue; lock.unlock() } }
}

actor FakePusher: PushSender {
    private(set) var sent: [Push] = []
    var result = PushResult.sent(.sandbox)
    func send(_ p: Push) async -> PushResult { sent.append(p); return result }
    func answer(_ r: PushResult) { result = r }
}

/// A Mac with one folder and as many copies of Claude as the test wants.
final class FakeStarter: SessionStarter, @unchecked Sendable {
    struct Opened: Equatable { var id: String; var folder: String? }
    let running = Shared<[ClaudeCopy]>([])
    /// Which copy a process belongs to.
    let homes = Shared<[Int32: String]>([:])
    let created = Shared<[String]>([])
    let opened = Shared<[Opened]>([])
    let mayRead = Shared(true), mayOpen = Shared(true), takes = Shared(Duration.zero)
    /// What Claude does when it is asked: the plugin of the new session reports in.
    let onCreate = Shared<(@Sendable (String) async throws -> Void)?>(nil)
    let onOpen = Shared<(@Sendable (String) async throws -> Void)?>(nil)
    let problem = Shared<StartProblem?>(nil)

    let usedFolders = Shared<[String: [String]]>([:]), accounts = Shared<[String: String]>([:])
    /// Folders in which sessions were created, and those that were taken away again.
    let folders = Shared<[String]>([]), removed = Shared<[String]>([])

    func projects(also: [String]) async -> [StartProject] { (["/tmp/proje"] + also).map { StartProject(id: $0, name: ($0 as NSString).lastPathComponent, place: "/tmp") } }
    func used(in app: ClaudeCopy) async -> [String] { usedFolders.value[app.folder] ?? [] }
    func account(in app: ClaudeCopy) async -> String? { accounts.value[app.folder] }
    var newFolderPlace: String { "/tmp" }
    var newPlace: String { "/tmp" }
    func makeFolder(_ name: String, or text: String) async throws(StartProblem) -> String { "/tmp/" + (name.isEmpty ? ClaudeDesktop.folderName(from: text) : name) }
    func removeIfEmpty(_ folder: String) { removed.value.append(folder) }
    func apps() async -> [ClaudeCopy] { running.value }
    func app(of process: Int32) -> ClaudeCopy? { homes.value[process].flatMap { f in running.value.first { $0.folder == f } } }
    func canRead(_ folder: String) async -> Bool { try? await Task.sleep(for: takes.value); return mayRead.value }
    func canOpen(in app: ClaudeCopy) async -> Bool { mayOpen.value }
    func create(id: String, name: String, folder: String, claude: String?) async throws(StartProblem) {
        created.value.append(name)
        folders.value.append(folder)
        try? await onCreate.value?(id)
    }
    func open(id: String, in app: ClaudeCopy?) async throws(StartProblem) {
        if let p = problem.value { throw p }
        opened.value.append(Opened(id: id, folder: app?.folder))
        try? await onOpen.value?(id)
    }
    /// Nil: every session goes to the app.
    let own = Shared<String?>(nil), live = Shared<[String]>([]), onRun = Shared<(@Sendable (String) async throws -> Void)?>(nil)
    func ownAccount(claude: String?) async -> String? { own.value }
    func run(id: String, folder: String, claude: String, permissions: PermissionMode, tuning: Tuning, onEnd: @escaping @Sendable (Int32) -> Void) async throws(StartProblem) {
        tunings.value.append(tuning)
        modes.value.append(permissions)
        live.value.append(id)
        try? await onRun.value?(id)
    }
    let modes = Shared<[PermissionMode]>([]), tunings = Shared<[Tuning]>([]), offered = Shared<ModelOptions?>(nil)
    func models(claude: String) async -> ModelOptions? { offered.value }
    let used = Shared<AccountUsage?>(nil)
    func usage(claude: String) async -> AccountUsage? { used.value }
    func reloadPlugins(of id: String) -> Bool { false }
    func setPermissions(_ mode: PermissionMode, of id: String) -> Bool { modes.value.append(mode); return true }
    func isRunning(_ id: String) -> Bool { live.value.contains(id) }
    func stop(_ id: String) async { live.value.removeAll { $0 == id } }
    /// What their plugins still say when they are told to go.
    let onStop = Shared<(@Sendable () async throws -> Void)?>(nil)
    func stopAll() async { try? await onStop.value?(); live.value = [] }
    func run(_ folders: String...) { running.value = folders.enumerated().map { ClaudeCopy(process: ProcessMark(id: Int32(900 + $0), startedAt: UInt64($0 + 1)), folder: $1) } }
}

struct Phone: Sendable {
    var clock = TestClock()
    let tap = P256.Signing.PrivateKey(), bio = P256.Signing.PrivateKey()
    var hello: PhoneHello {
        PhoneHello(deviceName: "Test iPhone", appVersion: "1", bundleId: "com.example.era", voipToken: "aa11", alertToken: "bb22", pushEnvironment: .sandbox,
                   tapKey: tap.publicKey.x963Representation.base64EncodedString(), biometricKey: bio.publicKey.x963Representation.base64EncodedString())
    }
    func decide(_ r: EraRequest, _ verdict: Decision.Verdict, choice: String? = nil, answers: [String: [String]] = [:], text: String? = nil,
                channel: Decision.Channel = .tap, change: (inout Decision) -> Void = { _ in }) -> Decision {
        var d = Decision(requestId: r.id, actionHash: r.actionHash, verdict: verdict, choiceId: choice, answers: answers, text: text, channel: channel, createdAt: clock.now)
        change(&d)
        d.signature = try! (channel == .biometric ? bio : tap).signature(for: d.signingPayload).derRepresentation.base64EncodedString()
        return d
    }
}

let wav = Wave.data([Int16](repeating: 0, count: 3200))

/// As the `era` of the session does it: it reads the files and hands over copies.
extension Attachments {
    static func take(paths: [String], cwd: String?, home: EraHome, ffmpeg: String? = Tools.ffmpeg()) async throws -> (files: [LocalFile], refused: [RefusedFile]) {
        try await take(HandedFile.hand(paths, cwd: cwd, home: home, isStrict: false), home: home, ffmpeg: ffmpeg)
    }
    static func prepare(paths: [String], cwd: String?, home: EraHome) async throws -> [LocalFile] {
        try await prepare(HandedFile.hand(paths, cwd: cwd, home: home, isStrict: true), home: home)
    }
}

func tempHome() throws -> EraHome {
    let h = EraHome(root: FileManager.default.temporaryDirectory.appendingPathComponent("era-test-\(UUID().uuidString.prefix(8))"))
    try h.prepare()
    return h
}

/// Polls until `check` gives a value; work inside the service runs in tasks.
func eventually<T>(_ what: String = "", _ location: SourceLocation = #_sourceLocation, _ check: () async throws -> T?) async throws -> T {
    for _ in 0..<600 {
        if let v = try await check() { return v }
        try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("timed out: \(what)", sourceLocation: location)
    throw EraFailure("timed out: \(what)")
}

/// A service with a paired phone, an injected clock and no timer of its own.
struct Bench {
    let home: EraHome
    let clock = TestClock()
    let link = FakeLink()
    let pusher = FakePusher()
    let phone: Phone
    let service: Service
    let conversations = Shared<[FakeConversation]>([])
    let awake = Shared(false)
    let isOnMains = Shared(false)
    /// The processes of the sessions that run, by number: when they began.
    let processes = Shared<[Int32: UInt64]>([:])
    /// macOS asks for a permission.
    let asksPermission = Shared(false)
    let starter = FakeStarter()

    init(home: EraHome? = nil, paired: Bool = true, risk: Risk = .low, asks: Bool = true, push: Bool = true, name: String? = "Ödeme sayfası",
         adjust: (inout Dependencies) -> Void = { _ in }) async throws {
        let home = try home ?? tempHome()
        self.home = home
        phone = Phone(clock: clock)
        let clock = clock, link = link, pusher = pusher, conversations = conversations, awake = awake, isOnMains = isOnMains, processes = processes, asksPermission = asksPermission
        var d = Dependencies(makeConversation: { _, _, _, _ in
            var all = conversations.value
            let next = all.isEmpty ? FakeConversation() : all.removeFirst()
            conversations.value = all
            return next
        }, assessRisk: { max($0.requested ?? .low, risk) }, needsAnswer: { _ in asks })
        d.now = { clock.now }
        d.sessionName = { _, _ in name }
        d.starter = starter
        d.makeLink = { _, _, _ in link }
        d.makePusher = { _, _ in push ? pusher : nil }
        d.createRoom = { _, _ in try EraJSON.decode(RelayClient.NewRoom.self, from: Data(#"{"room":"r2","macToken":"t2","code":"c2"}"#.utf8)) }
        d.newCode = { _ in "c3" }
        d.deleteRoom = { _ in }
        d.keepAwake = { awake.value = $0 }
        d.isOnMains = { isOnMains.value }
        d.process = { id in processes.value[id].map { ProcessMark(id: id, startedAt: $0) } }
        d.permissionWindow = { asksPermission.value }
        d.uploadRetry = 0.01
        d.runsTimer = false
        adjust(&d)
        if !FileManager.default.fileExists(atPath: home.secrets.path) {
            var s = EraSecrets(), c = EraConfig()
            s.pairing = RelayConfig(relay: "http://localhost:1", room: "r1", token: "t", rootKey: SecureChannel.newRootKey().base64url)
            s.relaySecret = String(repeating: "x", count: 32)
            c.relay = "http://localhost:1"; c.macName = "Test Mac"
            try SettingsStore(home: home).save(s)
            try SettingsStore(home: home).save(c)
        }
        service = try Service(home: home, dependencies: d, log: EraLog(url: home.log))
        await service.start()
        if paired {
            link.event(.peer(online: true))
            link.phone(.hello(phone.hello))
            let service = service
            _ = try await eventually("pairing") { await service.state.phone }
        }
    }

    func input(_ kind: RequestKind = .call, session: String = "s1", images: [String] = [], risk: Risk? = nil) -> RequestInput {
        var i = RequestInput(sessionId: session, cwd: "/tmp/proje", kind: kind)
        i.summary = "Form hazır."; i.prompt = "Göndereyim mi?"; i.files = HandedFile.hand(images, cwd: i.cwd, home: home, isStrict: true); i.risk = risk
        return i
    }

    /// Creates a request and waits until the phone has it.
    func request(_ kind: RequestKind = .call, session: String = "s1", images: [String] = [], risk: Risk? = nil) async throws -> EraRequest {
        let id = try await service.createRequest(input(kind, session: session, images: images, risk: risk), fromPlugin: true)
        return try await eventually("request on the phone") { await link.requests.last { $0.id == id } }
    }

    func pass(_ seconds: Double) async { clock.advance(seconds); await service.tick() }

    func ring(_ index: Int = 0) async throws -> CallRing {
        try await eventually("ring \(index)") { let r = await link.rings; return r.count > index ? r[index] : nil }
    }
    func say(_ turn: Int, call: String? = nil) async throws -> CallSay {
        try await eventually("turn \(turn)") { await link.says.last { $0.turn == turn && (call == nil || $0.callId == call) } }
    }
    func status(_ id: String) async -> RequestStatus? { await service.state.requests.first { $0.request.id == id }?.request.status }

    /// Rings and answers; returns the call after the first sentence.
    func answeredCall(_ conversation: FakeConversation = FakeConversation(), after seconds: Double = 6) async throws -> CallRing {
        conversations.value.append(conversation)
        let before = await link.rings.count
        await pass(seconds)
        let r = try await ring(before)
        link.phone(.callAnswer(CallRef(callId: r.callId)))
        _ = try await say(1, call: r.callId)
        return r
    }
    @discardableResult
    func speak(_ call: CallRing, turn: Int) async -> String {
        let blob = await link.put(wav)
        link.phone(.callUtterance(CallUtterance(callId: call.callId, turn: turn, audioBlobId: blob, durationMs: 900)))
        return blob
    }
    func hangUp(_ call: String, _ reason: CallEnd.Reason = .hungUp) async throws {
        link.phone(.callEnd(CallEnd(callId: call, reason: reason)))
        _ = try await eventually("the call is over") { await service.call == nil ? true : nil }
    }
    /// The next words for the session, as its plugin reads them.
    func inbox(_ session: String = "s1") async throws -> InboxMessage {
        try await eventually("inbox") { await service.inbox(session, timeoutMs: 0).first }
    }
    func online(_ session: String = "s1", working: Bool = false) async throws {
        _ = try await service.updateSession(id: session, cwd: "/tmp/proje", name: nil, enabled: true, online: true, working: working)
    }
    /// Lets queued tasks run, to check that something did NOT happen.
    func settle() async throws { try await Task.sleep(for: .milliseconds(60)) }
}
