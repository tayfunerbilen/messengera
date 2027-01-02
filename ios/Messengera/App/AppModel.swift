import AVFoundation
import EraCore
import Intents
import Observation
import UIKit
import UserNotifications
import WidgetKit

enum Tab: String, Codable { case chats, calls, settings }

/// Where the user was when the app left the screen.
private struct Place: Codable {
    var tab: Tab
    var chat: String?
    var at: Millis
    static let kept: Millis = 3_600_000
}

/// Ties pairing, connection, chats and calls together. One instance for the life of the process.
@MainActor @Observable
final class AppModel {
    private(set) var pairing: Pairing?
    let link: RelayLink
    let store: ChatStore
    let calls: CallController
    @ObservationIgnored let images: ImageStore
    @ObservationIgnored let avatars: AvatarStore
    @ObservationIgnored private let previews: AvatarStore
    let starts: SessionStarts
    let recorder = VoiceRecorder()
    let player = VoicePlayer()
    let video = VideoPlayer()
    let permissions: Permissions

    var tab = Tab.chats { didSet { followScreen() } }
    /// Counts taps on the tab that is already open: its list goes back to the top.
    private(set) var tabTaps = 0
    /// Moves on at midnight, so that "21:27" becomes "Yesterday" on a screen that stayed open.
    var today = Date.now
    /// The open chat. Kept while the window changes between one and two columns.
    var chat: String? { didSet { followScreen() } }
    /// Counts how often a chat was asked for, also the one that is open already: what lies over it closes.
    private(set) var chatRequests = 0
    /// Also for a moment after the call, while `calls.ended` is set.
    var isCallShown = false { didSet { watchCall() } }
    /// Photos and videos fill the screen.
    var isViewerOpen = false
    /// Also on a phone that is not wide: a film is seen best sideways. A call stays upright unless it shows a live picture.
    var canTurn: Bool { isCallShown && callStage != nil ? calls.live?.size != nil : isViewerOpen }
    /// The user wants to call or to record, and iOS does not let the app hear them: "Microphone is off".
    var needsMicrophone = false
    /// A pairing link opened from outside waits for a confirmation.
    var offeredPairing: PairingCode?
    /// Without a token the phone rings only while the app is open.
    private(set) var hasVoIPToken = false
    /// The request the current call is about.
    private(set) var callRequestId: String?

    @ObservationIgnored private var keys: DeviceKeys?
    @ObservationIgnored private var push: PushRegistration?
    /// Kept between launches, because Apple hands it out a moment after the first hello.
    @ObservationIgnored private var alertToken: String? { didSet { defaults.set(alertToken, forKey: Self.alertTokenKey) } }
    @ObservationIgnored private var lastHello: PhoneHello?
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let secrets: () throws -> (Pairing, DeviceKeys)?
    @ObservationIgnored private var isActive = false { didSet { followScreen(); watchCall() } }
    @ObservationIgnored private var flush = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var unlocked: NSObjectProtocol?
    @ObservationIgnored private let isLive: Bool
    @ObservationIgnored private var shownCall: UUID?
    /// The chat that was open last, also while the app is not on the screen.
    @ObservationIgnored private var lastPlace: String?
    /// Uploads the files of messages, one message after the other.
    @ObservationIgnored private var sender: Task<Void, Never>?
    /// The message before. The next one waits until its files are written, or it would overtake it.
    @ObservationIgnored private var adding: Task<Task<RelayLink.Sent, Never>?, Error>?
    /// Messages that are being sent again: a second tap must not send them twice.
    @ObservationIgnored private var resending: Set<String> = []
    /// Answers from notifications that are still on their way.
    @ObservationIgnored private var answering = 0
    /// Answers that are being signed and sent; the relay may have them before the chat shows them.
    @ObservationIgnored private var deciding: Set<String> = []
    @ObservationIgnored private var flushing: Task<Void, Never>?

    /// How much the Claude accounts have used, as the Mac said it last.
    private(set) var usage: UsageReport? { didSet { if usage != oldValue { defaults.set(try? JSONEncoder().encode(usage), forKey: Self.usageKey) } } }
    /// As the Mac named them last. Kept, so that the choices are there at once.
    private(set) var models: ModelOptions? { didSet { if models != oldValue { defaults.set(try? JSONEncoder().encode(models), forKey: Self.modelsKey) } } }

    @ObservationIgnored private let cards = WorkCards()
    /// What the Mac heard of them since the phone connected.
    @ObservationIgnored private var toldCards: CardTokens?
    @ObservationIgnored private var hasWidget: Bool { get { defaults.bool(forKey: "hasWidget") } set { defaults.set(newValue, forKey: "hasWidget") } }
    private static let alertTokenKey = "push.alertToken", placeKey = "place", modelsKey = "models", usageKey = "usage"

    var isPaired: Bool { pairing != nil }

    /// `audio`, `kit`, `defaults` and `secrets` are replaced in automated runs; `demo` opens no connection and touches no keychain.
    init(folder: URL? = nil, audio: CallAudio? = nil, useCallKit: Bool = true, defaults: UserDefaults = .standard,
         secrets: @escaping () throws -> (Pairing, DeviceKeys)? = AppModel.keychainSecrets, demo: ChatState? = nil,
         demoImages: (@Sendable (String) async throws -> Data)? = nil, permissions: Permissions = Permissions(), demoStatus: RelayLink.Status = .connected, demoIsMacOnline: Bool = true, demoHasNetwork: Bool = true, liveLine: ((String) -> (any LiveLine)?)? = nil) {
        var dir = folder ?? URL.applicationSupportDirectory.appending(path: "Era")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // The chats are readable in here. They stay on this phone, as its keys do.
        dir.excludeFromBackup()
        self.folder = dir
        self.defaults = defaults
        self.secrets = secrets
        self.permissions = permissions
        usage = defaults.data(forKey: Self.usageKey).flatMap { try? JSONDecoder().decode(UsageReport.self, from: $0) }
        models = defaults.data(forKey: Self.modelsKey).flatMap { try? JSONDecoder().decode(ModelOptions.self, from: $0) }
        isLive = demo == nil
        let link = demo == nil ? RelayLink() : RelayLink(status: demoStatus, isMacOnline: demoStatus == .connected && demoIsMacOnline, hasNetwork: demoHasNetwork)
        self.link = link
        store = ChatStore(url: demo == nil ? dir.appending(path: "chats.json") : nil, state: demo)
        store.problem = link.problem
        calls = CallController(link: link, audio: audio ?? EngineCallAudio(), kit: useCallKit && demo == nil ? CallKitAdapter() : nil, defaults: defaults, liveLine: liveLine)
        let cache = URL.cachesDirectory.appending(path: demo == nil ? "images" : "demo-images-\(Language.current)")
        avatars = AvatarStore(folder: demo == nil ? dir.appending(path: "avatars") : URL.cachesDirectory.appending(path: "demo-avatars"))
        previews = AvatarStore(folder: demo == nil ? dir.appending(path: "previews") : URL.cachesDirectory.appending(path: "demo-previews"))
        images = ImageStore(folder: cache, outgoing: demo == nil ? dir.appending(path: "outgoing") : nil) { [weak link] id in
            if let demoImages { return try await demoImages(id) }
            guard let link else { throw RelayError.offline }
            return try await link.download(id)
        }
        starts = SessionStarts(defaults: defaults) { [weak link, images] m, files in
            var m = m
            for f in files { try await images.keep(f.data, as: f.id) }
            for f in files {
                guard let link else { throw RelayError.offline }
                let blob = try await link.upload(f.data)
                await images.uploaded(f.id, as: blob)
                for i in m.attachments.indices {
                    if m.attachments[i].id == f.id { m.attachments[i].id = blob }
                    if m.attachments[i].poster == f.id { m.attachments[i].poster = blob }
                }
                await images.forget(waiting: f.id)
            }
            return m
        } send: { [weak link] in link?.send($0, ttl: $1) }
        calls.onStarted = { [weak self] in self?.followCall() }
        calls.onEnded = { [weak self] in self?.callEnded($0) }
        calls.onMissed = { [weak self] r in self?.store.update { $0.add(CallRecord(missed: r)) } }
        calls.onSay = { [weak self] in self?.spoken($0) }
        store.onRefresh = { [weak self] in self?.listsChanged() }
        SoundSession.isInCall = { [weak self] in self?.calls.call != nil }
        guard isLive else { return }

        link.onChange = { [weak self] in
            guard let self else { return }
            store.problem = self.link.problem
            updateBadge()
        }
        link.onMessage = { [weak self] in self?.receive($0) }
        link.onStored = { [weak self] in self?.stored($0) }
        link.onRefused = { [weak self] in self?.refused($0, $1) }
        link.onMacReachable = { [weak self] in self?.calls.macReached() }
        link.onConnected = { [weak self] in
            self?.sendHello(force: true)
            self?.toldCards = nil
            self?.tellCards()
            self?.starts.connected()
            self?.sendWaiting()
        }
        let isReadable = loadPairing()
        cards.onChange = { [weak self] in self?.tellCards() }
        cards.follow()
        push = PushRegistration(
            // A launch before the first unlock can only come from a push, which must reach CallKit.
            isEnabled: isPaired || !isReadable,
            onToken: { [weak self] in self?.hasVoIPToken = $0 != nil; self?.sendHello() },
            onPush: { [weak self] payload, must in
                self?.loadPairing()
                self?.calls.ring(PushPayload.ring(payload, pairing: self?.pairing), mustReport: must)
                self?.followCall()
            })
        hasVoIPToken = push?.token != nil
        if let summary = calls.recoverAfterCrash() { callEnded(summary) }
        unlocked = NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.phoneUnlocked() }
        }
    }

    // MARK: Pairing at launch

    nonisolated static func keychainSecrets() throws -> (Pairing, DeviceKeys)? {
        guard let p = try Pairing.read(), let k = try DeviceKeys.read() else { return nil }
        return (p, k)
    }

    /// Repeated until the keychain could be read: a push may launch the app after a restart, before the first unlock.
    /// Returns false while that is so.
    @discardableResult
    private func loadPairing() -> Bool {
        guard isLive, pairing == nil else { return true }
        let found: (Pairing, DeviceKeys)?
        do { found = try secrets() } catch { return false }
        store.loadIfNeeded()
        guard let (p, k) = found else { return true }
        guard RelayLink.hasState(room: p.config.room, folder: folder) else {
            Pairing.clear()
            DeviceKeys.delete()
            return true
        }
        alertToken = defaults.string(forKey: Self.alertTokenKey)
        keys = k
        pairing = p
        try? link.configure(p.config, folder: folder)
        let files = Set((store.state.messages.values.joined().flatMap(\.attachments) + store.state.requests.values.flatMap(\.attachments)).flatMap(\.blobs))
        Task { [images] in await images.sweep(keeping: files) }
        previews.sweep(keeping: Set(store.state.stepGroups.values.joined().flatMap(\.steps).compactMap(\.toolUse)))
        if let d = defaults.data(forKey: Self.placeKey), let place = try? EraJSON.decode(Place.self, from: d), .now - place.at < Place.kept {
            tab = place.tab
            if let chat = place.chat, store.rows.contains(where: { $0.id == chat }) { self.chat = chat }
        }
        return true
    }

    private func phoneUnlocked() {
        guard !isPaired else { return }
        let isReadable = loadPairing()
        push?.setEnabled(isPaired || !isReadable)
        registerForAlerts()
    }

    func registerForAlerts() {
        if isLive, isPaired { UIApplication.shared.registerForRemoteNotifications() }
    }

    // MARK: Life cycle

    func becameActive() {
        isActive = true
        Biometry.refresh()
        guard isLive else { return }
        Task { await permissions.refresh() }
        Task { await lookForWidgets() }
        phoneUnlocked()
        guard isPaired else { return }
        registerForAlerts()
        store.look()
        // The extension may have counted messages that were read here since.
        updateBadge()
        shareAvatars()
        Task { await link.start() }
        followCall()
    }

    func enteredBackground() {
        // The extension has also counted what was read here.
        if isPaired { updateBadge() }
        isActive = false
        player.leftScreen()
        video.stop()
        recorder.interrupt()
        store.flush()
        UIApplication.shared.shortcutItems = isPaired ? QuickActions.items(store.rows.listed) : []
        MessengeraShortcuts.updateAppShortcutParameters()
        if isLive, isPaired { defaults.set(try? EraJSON.encode(Place(tab: tab, chat: chat, at: .now)), forKey: Self.placeKey) }
        guard isLive, calls.call == nil else { return }
        // A few seconds to deliver what was just written, more for pictures and voice messages, then let pushes take over.
        endFlush()
        flush = UIApplication.shared.beginBackgroundTask { [weak self] in MainActor.assumeIsolated { self?.endFlush() } }
        flushing?.cancel()
        flushing = Task {
            try? await Task.sleep(for: .seconds(4))
            await waitUntilSent(seconds: 20)
            // The user was back meanwhile and has left again.
            if Task.isCancelled { return }
            await disconnectIfIdle()
            endFlush()
        }
    }

    /// Also what still has to be uploaded.
    @discardableResult
    private func waitUntilSent(seconds: Double) async -> Bool {
        let end = ContinuousClock.now + .seconds(seconds)
        while store.state.nextUnsent != nil, ContinuousClock.now < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
        return await link.waitUntilSent(seconds: max(1, Double((end - .now).components.seconds))) && store.state.nextUnsent == nil
    }

    private func endFlush() {
        if flush != .invalid { UIApplication.shared.endBackgroundTask(flush) }
        flush = .invalid
    }

    private func disconnectIfIdle() async {
        if !isActive, calls.call == nil, answering == 0 { await link.stop() }
    }

    /// The address of a new card may come while the app runs in the background only for that. The Mac has to know it, or the card stays when the work is over.
    private func tellCards() {
        guard isLive, isPaired, let t = cards.tokens, t != toldCards else { return }
        toldCards = t
        link.send(.cardTokens(t), ttl: 86_400, group: "cards")
        guard !isActive, link.status != .connected else { return }
        Task { _ = await inBackground { await link.waitUntilSent(seconds: 15) } }
    }

    func received(alertToken token: Data) { alertToken = token.hex; sendHello() }

    // MARK: Messages

    private func receive(_ m: Message) {
        switch m {
        case .callRing, .callSay, .callSpeech, .callHint, .callLive, .callWork, .callEnd:
            calls.receive(m)
            followCall()
        case .receipt(let r):
            store.update { $0.apply(m) }
            if r.requestId == callRequestId { calls.receive(m) }
        case .stepPreview(let p):
            // It becomes the name of a file.
            guard p.toolUse.wholeMatch(of: /[A-Za-z0-9_\-]{8,100}/) != nil, p.data.count < 100_000 else { return }
            previews.keep(p.data, as: p.toolUse)
            newPreviews += 1
        case .stepDetail(let d):
            // Only for looking at; a few are enough.
            if stepDetails.count > 20 { stepDetails = [:] }
            stepDetails[d.toolUse] = d
        case .gitReport(let g): store.setGit(g.git, of: g.sessionId)
        case .fileReport(let r):
            // The trees are wanted again, the files hardly ever.
            if fileReports.count > 20 { fileReports = fileReports.filter { $0.key.path == nil } }
            fileReports[r.query] = r
        case .modelOptions(let o): models = o
        case .usageReport(let u): usage = u
        case .glance(let g): AppGroup.keep(g)
        case .startOptions, .startState, .startSettings:
            starts.receive(m)
            if case .startOptions(let o) = m, let new = o.models { models = new }
            if let new = starts.started {
                starts.started = nil
                // Whoever is busy elsewhere finds it at the top of the list.
                if chat == Self.newChat { open(session: new) }
            }
        default:
            if case .snapshot(let s) = m { starts.receive(s) }
            if case .snapshot(let s) = m { Voices.keep(s.voices ?? [], defaults) }
            store.receive(m)
            // The Mac may have been set up anew, or a change was too long on its way.
            if case .snapshot(let s) = m { sendLost(notIn: s) }
            if case .snapshot = m { for (id, c) in store.state.changes where store.state.sessions[id] != nil { link.send(.chatChange(ChatChange(sessionId: id, settings: c))) } }
            followCall()
            clearClosed(m)
            // Ready when the user looks, and kept after the relay has deleted them.
            let ids = switch m {
            case .chat(let c): c.attachments.flatMap(\.blobs)
            case .request(let r) where r.status == .open: r.attachments.flatMap(\.blobs)
            default: [String]()
            }
            if !ids.isEmpty { Task { [images] in await images.prefetch(ids) } }
        }
        updateBadge()
    }

    // MARK: On its way

    /// Every try needs an envelope of its own: the relay takes the same one only once. The first carries the id of the message.
    private static func envelope(_ message: String) -> String { "\(message)-\(Millis.now)" }
    /// Of the message, or of the answer, that is in this envelope.
    private static func content(of envelope: String) -> String { String(envelope.prefix(36)) }

    private func stored(_ envelope: String) {
        let id = Self.content(of: envelope)
        if deciding.contains(id) || store.state.onItsWay(id) != nil { store.update { $0.markLeft(id) } }
    }

    private func refused(_ envelope: String, _ reason: String) {
        guard let m = store.state.onItsWay(Self.content(of: envelope)) else { return }
        store.update { $0.markFailed(m.id, in: m.sessionId, reason == "too_large" ? .tooLarge : reason == "expired" ? .expired : .refused) }
    }

    /// The Mac knows each message by its id, so nothing arrives twice.
    private func sendLost(notIn s: Snapshot) {
        for m in store.state.lost(notIn: Set(s.messages.map(\.id))) { link.send(.chat(m), id: Self.envelope(m.id)) }
    }

    private func sendHello(force: Bool = false) {
        guard isLive, isPaired, force || link.status == .connected, let h = hello() else { return }
        guard force || h != lastHello else { return }
        lastHello = h
        if force { link.greet(.hello(h)) } else { link.send(.hello(h), ttl: 86_400) }
    }

    /// Without tokens it tells the Mac that this phone no longer takes calls.
    func hello(hasTokens: Bool = true) -> PhoneHello? {
        guard let keys else { return nil }
        var h = PhoneHello(deviceName: UIDevice.current.name, appVersion: Self.version, bundleId: Bundle.main.bundleIdentifier ?? "",
                          voipToken: hasTokens ? push?.token : nil, alertToken: hasTokens ? alertToken : nil, pushEnvironment: PushEnvironment.current,
                          tapKey: keys.tapKey, biometricKey: keys.biometricKey, voice: Voices.chosenMacVoice(defaults), language: .current, manner: .chosen(defaults))
        h.showsLive = true
        h.showsWork = true
        h.showsGlance = hasWidget
        return h
    }

    /// Without a widget the Mac needs to send nothing for it.
    private func lookForWidgets() async {
        let has = await withCheckedContinuation { c in WidgetCenter.shared.getCurrentConfigurations { c.resume(returning: (try? $0.get().isEmpty) == false) } }
        guard has != hasWidget else { return }
        hasWidget = has
        sendHello()
    }

    /// The Mac reads with the new voice from the next sentence on.
    func voiceChanged() { sendHello() }
    func mannerChanged() { sendHello() }

    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"

    /// Returns a text for the user when the message cannot be sent like this.
    func send(_ text: String, photos: [OutgoingPhoto] = [], to session: String) async -> String? {
        guard !text.trimmed.isEmpty || !photos.isEmpty else { return nil }
        guard session == Self.newChat || store.canSend(session) else { return Self.closed }
        var m = message(to: session)
        m.text = text.trimmed
        m.attachments = photos.enumerated().map { i, p in
            if let v = p.video {
                Attachment(id: p.id, number: i + 1, name: "video-\(i + 1).mp4", mime: "video/mp4", size: v.data.count, width: p.width, height: p.height, durationMs: v.durationMs, poster: v.poster)
            } else {
                Attachment(id: p.id, number: i + 1, name: String(localized: "photo-\(i + 1).jpg"), mime: "image/jpeg", size: p.data.count, width: p.width, height: p.height)
            }
        }
        if session == Self.newChat {
            let problem = await start(m, files: photos.flatMap(\.files))
            if problem == nil { startedPhotos = photos }
            return problem
        }
        return await send(m, files: photos.flatMap(\.files)).map { refused(m, $0) }
    }

    func send(_ r: VoiceRecorder.Recording, to session: String) async -> String? {
        guard session == Self.newChat || store.canSend(session) else { return Self.closed }
        var m = message(to: session)
        m.voice = r.note
        m.attachments = [Attachment(id: UUID().uuidString.lowercased(), number: 1, name: String(localized: "voice-message.m4a"), mime: VoiceNote.mime, size: r.data.count)]
        if session == Self.newChat {
            startedPhotos = []
            return await start(m, files: [(m.attachments[0].id, r.data)])
        }
        return await send(m, files: [(m.attachments[0].id, r.data)]).map { refused(m, $0) }
    }

    // MARK: A new chat

    /// Stands for the chat that is being begun, wherever the id of a chat is asked for. Its draft and its pictures are kept like those of the others.
    static let newChat = "new"
    @ObservationIgnored private var startedPhotos: [OutgoingPhoto] = []

    private func start(_ message: ChatMessage, files: [SessionStarts.File]) async -> String? {
        var m = message
        m.sessionId = m.id
        guard m.text.count <= ChatMessage.maxText, RelayClient.fits(.chat(m)) else { return Self.tooLong }
        do { for f in files { try await images.keep(f.data, as: f.id) } } catch { return Self.noRoom }
        starts.start(m, files: files)
        return nil
    }

    /// Puts the message that did not get through back into the field.
    func editNewChat() {
        guard let m = starts.takeBack() else { return }
        store.setDraft(m.text, in: Self.newChat)
        store.thread(Self.newChat).photos = startedPhotos
        startedPhotos = []
        Task { [images] in for file in m.attachments.flatMap(\.blobs) { await images.forget(waiting: file) } }
    }

    /// Takes the quote along that stands above the message field.
    private func message(to session: String) -> ChatMessage {
        let thread = store.thread(session), quote = thread.reply
        thread.reply = nil
        store.forgetUnread(session)
        return ChatMessage(sessionId: session, author: .user, text: "", requestId: store.state.requestInQuestion(session, quote: quote), delivery: .sending,
                           createdAt: store.state.nextTime(session), quote: quote)
    }

    /// The message goes back to the field, so its quote does too.
    private func refused(_ m: ChatMessage, _ problem: String) -> String {
        let thread = store.thread(m.sessionId)
        if thread.reply == nil { thread.reply = m.quote }
        return problem
    }

    /// `files` belong to its attachments; empty when they are kept already.
    private func send(_ m: ChatMessage, files: [(id: String, data: Data)] = [], replacing old: String? = nil) async -> String? {
        guard m.text.count <= ChatMessage.maxText, RelayClient.fits(.chat(m)) else { return Self.tooLong }
        let before = adding
        let mine = Task {
            _ = await before?.result
            for f in files { try await images.keep(f.data, as: f.id) }
            return add(m, replacing: old)
        }
        adding = mine
        do {
            if let sent = try await mine.value?.value, sent != .queued { store.update { $0.markFailed(m.id, in: m.sessionId, sent.failure) } }
            return nil
        } catch { return Self.noRoom }
    }

    /// Shows the message and gives it to the connection. Nil when it waits in line instead.
    private func add(_ m: ChatMessage, replacing old: String?) -> Task<RelayLink.Sent, Never>? {
        // Nothing overtakes a message that still waits for its pictures.
        let waits = !m.attachments.isEmpty || store.state.nextUnsent != nil
        store.update {
            if let old { $0.removeMessage(old, in: m.sessionId) }
            if waits { $0.addUnsent(m) } else { $0.add(m) }
        }
        if waits {
            // Its files are on disk, and only this tells whose they are.
            store.flush()
            sendWaiting()
            return nil
        }
        return isLive ? link.send(.chat(m), id: m.id) : nil
    }

    /// Goes on until nothing waits or the connection is gone; then it begins again with the next one.
    private func sendWaiting() {
        guard isLive, isPaired, sender == nil else { return }
        sender = Task {
            var tries = 0
            while let m = store.state.nextUnsent {
                do {
                    try await sendFiles(of: m)
                    tries = 0
                } catch RelayError.http(413) {
                    store.update { $0.markFailed(m.id, in: m.sessionId, .tooLarge) }
                } catch {
                    tries += 1
                    if tries > 5 { store.update { $0.markFailed(m.id, in: m.sessionId, .file) }; tries = 0; continue }
                    guard link.status == .connected else { break }
                    try? await Task.sleep(for: .seconds(2 * tries))
                }
            }
            sender = nil
        }
    }

    private func sendFiles(of old: ChatMessage) async throws {
        for file in old.attachments.flatMap(\.blobs) {
            guard store.state.nextUnsent?.id == old.id else { return }
            guard let data = await images.waiting(file) else { continue }
            let blob = try await link.upload(data)
            await images.uploaded(file, as: blob)
            store.update { $0.replaceAttachment(file, with: blob, of: old.id, in: old.sessionId) }
            // Only once the new id is on disk, or a crash here would lose the file.
            store.flush()
            await images.forget(waiting: file)
        }
        // The user may have deleted the chat meanwhile.
        guard let m = store.state.message(old.id, in: old.sessionId), store.state.nextUnsent?.id == m.id else { return }
        let sent = await link.send(.chat(m), id: m.id).value
        store.update { sent == .queued ? $0.markSent(m.id) : $0.markFailed(m.id, in: m.sessionId, sent.failure) }
    }

    /// It stays an answer to the request it was written for, not to a newer one.
    /// The old one stays until the new one can take its place: getting its files back may take a while, and a crash must not lose them.
    func resend(_ m: ChatMessage) {
        guard store.state.message(m.id, in: m.sessionId) != nil, store.canSend(m.sessionId), resending.insert(m.id).inserted else { return }
        Task {
            defer { resending.remove(m.id) }
            var again = ChatMessage(sessionId: m.sessionId, author: .user, text: m.voice == nil ? m.text : "", attachments: m.attachments, requestId: m.requestId, delivery: .sending,
                                    quote: m.quote, voice: m.voice)
            again.voice?.isUnclear = nil
            var copied: [String] = []
            for i in again.attachments.indices {
                // The relay may have deleted it by now.
                for old in again.attachments[i].blobs {
                    let id = UUID().uuidString.lowercased()
                    guard let data = try? await images.data(old), (try? await images.keep(data, as: id)) != nil else { continue }
                    copied.append(old)
                    if again.attachments[i].id == old { again.attachments[i].id = id } else { again.attachments[i].poster = id }
                }
            }
            again.createdAt = store.state.nextTime(m.sessionId)
            // The chat may have been deleted meanwhile. One that is refused leaves the old one where it is.
            var isReplaced = store.state.message(m.id, in: m.sessionId) != nil
            if isReplaced { isReplaced = await send(again, replacing: m.id) == nil }
            for id in isReplaced ? copied : again.attachments.flatMap(\.blobs) { await images.forget(waiting: id) }
        }
    }

    /// [Hemen okusun], after the user has agreed to break off the present step.
    func readNow(_ message: String, in session: String) {
        store.hurry(message, in: session)
        // Later the step is over anyway.
        if isLive { link.send(.chatUrgent(ChatUrgent(sessionId: session, messageId: message)), ttl: 120) }
    }

    /// The small picture of a step.
    func preview(_ toolUse: String?) -> UIImage? {
        _ = newPreviews
        return toolUse.flatMap(previews.image)
    }
    private var newPreviews = 0

    /// By tool use, as long as the app runs.
    private(set) var stepDetails: [String: StepDetail] = [:]
    #if DEBUG
    func showDemoStep() { for d in [Demo.stepDetail, Demo.stepPicture] + Demo.taskDetails { stepDetails[d.toolUse] = d } }
    func showDemoGit(_ chat: String, _ path: String) { stepDetails[GitQuery(sessionId: chat, path: path).detailId] = Demo.stepDetail }
    func showDemoPreview(_ data: Data, _ toolUse: String) { previews.keep(data, as: toolUse) }
    #endif
    #if DEBUG
    func showDemoModels() { models = Demo.models }
    func showDemoUsage(_ u: UsageReport) { usage = u }
    #endif
    /// What the Mac told about the files of a project, as long as the app runs.
    private(set) var fileReports: [FileQuery: FileReport] = [:]
    func forgetFile(_ q: FileQuery) { fileReports[q] = nil }
    func askFiles(_ q: FileQuery) {
        #if DEBUG
        if !isLive { Task { fileReports[q] = await ProjectDemo.answer(q, images: images) }; return }
        #endif
        link.send(.fileQuery(q), ttl: 15)
    }
    func askGit(_ q: GitQuery) { link.send(.gitQuery(q), ttl: 15) }
    func askStep(_ toolUse: String, in session: String) { link.send(.stepQuery(StepQuery(sessionId: session, toolUse: toolUse)), ttl: 15) }

    /// The Claude app on the Mac takes the chat over.
    func openOnMac(_ session: String) { link.send(.openOnMac(SessionRef(sessionId: session)), ttl: 60) }

    func setPermissions(_ mode: PermissionMode, of session: String) { link.send(.setPermissions(PermissionChange(sessionId: session, permissions: mode)), ttl: 60) }

    /// The Mac asks Claude Code each time, so that a new model is there without an update of this app.
    func askUsage() { link.send(.usageQuery, ttl: 10) }
    func askModels() { link.send(.modelQuery, ttl: 15) }
    func tune(_ wish: Tuning, of session: String) { link.send(.setTuning(TuningChange(sessionId: session, tuning: wish)), ttl: 60) }

    static let tooLong = String(localized: "Message too long")
    static let closed = String(localized: "Message not sent")
    static let noRoom = String(localized: "Couldn't save because there's no space left")

    /// A message that did not get through.
    func delete(_ m: ChatMessage) {
        store.update { $0.removeMessage(m.id, in: m.sessionId) }
        Task { [images] in for file in m.attachments.flatMap(\.blobs) { await images.forget(waiting: file) } }
    }

    // MARK: Notifications

    /// Written in a notification or told to Siri. Returns when the relay has it, because iOS stops the app right after that, or after a while:
    /// then it waits in line and goes out by itself. False only when it does not, so that nobody writes it twice.
    /// `request`: the question in the notification; the phone may not have received it yet.
    @discardableResult
    func answerNotification(_ text: String, in session: String, about request: String? = nil) async -> Bool {
        guard !session.isEmpty, !text.trimmed.isEmpty else { return false }
        let isSent = await inBackground {
            var m = ChatMessage(sessionId: session, author: .user, text: text.trimmed, requestId: store.state.requestInQuestion(session), delivery: .sending, createdAt: store.state.nextTime(session))
            if let request, store.card(request)?.phase.isActionable ?? true { m.requestId = request }
            // Without a connection it is not put in line: the user learns now that it did not go out, and sends it again themselves.
            guard await reachedRelay(), store.canSend(session) else {
                m.delivery = .failed
                m.failure = store.state.sessions[session]?.isEnabled == false ? .off : nil
                store.update { $0.add(m) }
                return false
            }
            guard await send(m) == nil else { return false }
            store.update { $0.markRead(session) }
            await waitUntilSent(seconds: 12)
            return store.state.message(m.id, in: session)?.delivery != .failed
        }
        updateBadge(seen: session)
        return isSent
    }

    /// Yes or no below a notification, signed like a tap in the chat. Returns a text for the user when it does not count.
    func answerNotification(_ yes: Bool, to alert: AlertContent) async -> String? {
        guard let id = alert.requestId, AlertCategory(alert).takesYesNo else { return KeyError.failed.message }
        var problem: String? = KeyError.failed.message
        _ = await inBackground {
            guard await reachedRelay() else { return false }
            // The question itself comes from the relay; the notification holds only its words.
            for _ in 0..<80 where store.state.requests[id] == nil { try? await Task.sleep(for: .milliseconds(100)) }
            guard let r = store.state.requests[id] else { return false }
            guard r.actionHash == alert.actionHash, r.risk < .high, r.takesYesNo else {
                problem = String(localized: "The question has changed. Read it again before you answer.")
                return false
            }
            problem = await decide(yes ? .allow : .deny, on: r)
            // Signed and in line it counts, also when the relay takes longer to confirm it.
            if problem == nil { await link.waitUntilSent(seconds: 8) }
            return problem == nil
        }
        updateBadge(seen: alert.sessionId)
        return problem
    }

    private func inBackground(_ work: () async -> Bool) async -> Bool {
        loadPairing()
        guard isPaired else { return false }
        let task = UIApplication.shared.beginBackgroundTask()
        answering += 1
        await link.start()
        let isDone = await work()
        store.flush()
        answering -= 1
        await disconnectIfIdle()
        UIApplication.shared.endBackgroundTask(task)
        return isDone
    }

    private func reachedRelay() async -> Bool {
        for _ in 0..<100 where link.status != .connected && link.status != .refused { try? await Task.sleep(for: .milliseconds(100)) }
        return link.status == .connected
    }

    /// "Read". What was shown may not have reached the app itself.
    func markRead(_ session: String, upTo: Date) {
        loadPairing()
        store.update { $0.markRead(session, upTo: Millis(upTo.timeIntervalSince1970 * 1000)) }
        store.flush()
        updateBadge(seen: session)
        DeliveredAlerts.remove { s, _ in s == session }
    }

    /// Opens a chat from outside the app, also when a call covers it.
    func show(_ session: String) {
        if calls.call == nil { closeEndedCall() } else { isCallShown = false }
        open(session: session)
    }

    /// The chat of a notification may be new to this phone; then it is opened and called once the Mac has told about it.
    func callBack(_ session: String, about request: String?) async {
        loadPairing()
        if !store.rows.contains(where: { $0.id == session }) {
            show(session)
            for _ in 0..<50 where !store.rows.contains(where: { $0.id == session }) { try? await Task.sleep(for: .milliseconds(100)) }
        }
        call(session, about: request)
    }

    /// How a notification appears while the app is open.
    func presentation(of session: String?, isQuiet: Bool) -> UNNotificationPresentationOptions {
        if tab == .chats, let session, session == chat { return [] }
        if isCallShown || isQuiet { return .list }
        return tab == .chats && chat == nil ? [.list, .sound] : [.banner, .list, .sound]
    }

    /// Something went wrong while the app was not on the screen.
    func notify(_ text: String, in session: String, name: String? = nil) {
        let c = UNMutableNotificationContent()
        c.title = name ?? store.thread(session).name
        c.body = text
        c.sound = .default
        c.threadIdentifier = session
        c.userInfo = ["sessionId": session]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c.fromChat(session), trigger: nil))
    }

    /// A question that no longer waits needs no notification.
    private func clearClosed(_ m: Message) {
        let closed: Set<String> = switch m {
        case .request(let r) where !r.status.isOpen: [r.id]
        case .snapshot: Set(store.state.requests.values.filter { !$0.status.isOpen }.map(\.id))
        default: []
        }
        if !closed.isEmpty { DeliveredAlerts.remove { _, request in request.map(closed.contains) ?? false } }
    }

    // MARK: Changes to a chat

    private func change(_ session: String, _ edit: (inout ChatSettings) -> Void) {
        var new: ChatSettings?
        store.update { new = $0.change(session, edit) }
        if isLive, let new { link.send(.chatChange(ChatChange(sessionId: session, settings: new))) }
    }

    /// An empty name brings back the one of the session.
    func rename(_ session: String, to name: String) {
        let name = String(name.oneLine.prefix(ChatSettings.maxName)).trimmed
        guard name != store.thread(session).name else { return }
        change(session) { $0.name = name.isEmpty ? nil : name }
    }

    func setPinned(_ pinned: Bool, chat session: String) { change(session) { $0.isPinned = pinned } }

    /// A pin would have no meaning there.
    func setArchived(_ archived: Bool, chat session: String) {
        change(session) {
            $0.isArchived = archived ? true : nil
            if archived { $0.isPinned = false }
        }
    }

    /// Nil: sounds again.
    func mute(_ session: String, until: Date?) { change(session) { $0.mutedUntil = until.map { Millis($0.timeIntervalSince1970 * 1000) } } }

    func setPinned(_ pinned: Bool, message id: String, in session: String) {
        change(session) {
            $0.pinnedMessages.removeAll { $0 == id }
            if pinned { $0.pinnedMessages = ($0.pinnedMessages + [id]).suffix(ChatSettings.maxPinnedMessages) }
        }
    }

    func setAvatar(_ avatar: ChatAvatar, of session: String) {
        let old = store.state.avatars[session]?.photo
        store.update { $0.setAvatar(avatar, of: session) }
        if let old, old != avatar.photo { avatars.remove(old) }
    }

    /// Returns false when the picture could not be read or kept.
    func setAvatar(photo: UIImage, of session: String) -> Bool {
        guard let name = avatars.save(photo) else { return false }
        setAvatar(ChatAvatar(photo: name), of: session)
        return true
    }

    func reply(to m: ChatMessage) {
        store.thread(m.sessionId).reply = Quote(messageId: m.id, author: m.author, text: m.author == .user && !m.text.isEmpty ? m.text : m.summary)
    }

    // MARK: Decisions

    /// Signs and sends. Returns a text for the user when it did not work, and nothing when they cancelled it themselves.
    func decide(_ answer: Answer, on shown: EraRequest) async -> String? {
        guard let card = store.card(shown.id), card.phase.isActionable else { return String(localized: "This question is closed.") }
        // The user must decide about exactly what was on the screen, and the screen must show what the hash covers.
        guard card.request.actionHash == shown.actionHash else { return String(localized: "The question has changed. Read it again before you answer.") }
        guard shown.computeActionHash() == shown.actionHash else { return String(localized: "Couldn't verify the question. Answer it on your Mac.") }
        guard isLive else {
            store.update { $0.decided(shown.decision(answer)) }
            return nil
        }
        guard let keys else { return KeyError.failed.message }
        let d: Decision
        do {
            d = try await keys.sign(shown.decision(answer), reason: shown.title)
        } catch .cancelled {
            return nil
        } catch {
            return error.message
        }
        let ttl = max(60, Double(shown.expiresAt - .now) / 1000)
        deciding.insert(d.id)
        switch await link.send(.decision(d), ttl: ttl, id: d.id).value {
        case .queued: break
        case .tooLong, .failed: return KeyError.failed.message
        }
        store.update { $0.decided(d) }
        if shown.id == callRequestId { calls.tapped() }
        updateBadge()
        return nil
    }

    /// The signed answer cannot be called back; only a newer one can replace it.
    func changeDecision(on requestId: String) { store.update { $0.changeDecision(on: requestId) }; updateBadge() }

    // MARK: Calls

    /// Calls a session. What waits for an answer there comes up first; then the user may give it work. `request` when the user tapped the entry of a certain call.
    /// During a call it leads back to that one. `isVideo`: they want to see what the chat is building.
    func call(_ session: String, about request: String? = nil, isVideo: Bool = false) {
        guard calls.call == nil else {
            isCallShown = calls.call?.phase != .ringing
            // Whoever has switched the picture off wants it back.
            if isVideo, calls.call?.live != nil { calls.showLive(true) }
            return
        }
        switch permissions.microphone {
        case .granted: break
        case .denied: return needsMicrophone = true
        case .unknown:
            Task { if await permissions.askMicrophone() { call(session, about: request, isVideo: isVideo) } }
            return
        }
        let r = store.openRequest(in: session, preferred: request), canTalk = store.state.canCall(session)
        player.stop()
        video.stop()
        recorder.interrupt()
        // Known beforehand; without a connection of its own the phone cannot know, so it tries.
        let isHopeless = r == nil && !canTalk || [.refused, .noNetwork, .macOffline].contains(link.problem)
        calls.dial(CallRing(callId: UUID().uuidString.lowercased(), requestId: r?.id ?? "", sessionId: session, callerName: store.thread(session).name,
                            hasImages: isVideo || r?.attachments.contains { $0.kind == .image } ?? false, expiresAt: .max), talks: canTalk, isHopeless: isHopeless, isVideo: isVideo)
        followCall()
    }

    /// Tapped outside of the app: an entry in the phone's Recents, or the video button on the system's screen of a call.
    func call(tapped session: String?, isVideo: Bool) {
        // During a call it does not matter which one.
        if let session = session ?? calls.call?.ring.sessionId { call(session, isVideo: isVideo) }
    }

    /// "Call again" on the screen of a call that was not answered.
    func callAgain() {
        guard let ended = calls.ended else { return }
        closeEndedCall()
        call(ended.ring.sessionId, about: ended.ring.requestId, isVideo: ended.isVideo)
    }

    /// Takes the screen of a call away that is over.
    func closeEndedCall() {
        guard calls.call == nil else { return }
        calls.forgetEnded()
        isCallShown = false
    }

    /// What the call screen shows in place of the clock, and what moves on it.
    var callStage: CallStage? {
        if let call = calls.call { return CallStage(call, isLinked: link.isMacReachable) }
        return calls.ended.map { .ended($0.outcome) }
    }

    /// The call goes on; a green bar leads back to it.
    func showChatDuringCall() {
        guard let call = calls.call else { return }
        open(session: callRequestId.flatMap { store.state.requests[$0]?.sessionId } ?? call.ring.sessionId)
        isCallShown = false
    }

    private func followCall() {
        guard let call = calls.call else { return }
        // The screen of the call before; this one is still shown by the system.
        if call.phase == .ringing { isCallShown = false }
        if call.isAnswered { player.stop() }
        // Its picture would go on in silence below the screen of the call.
        video.stop()
        // The phone rings; what was said until now is kept.
        recorder.interrupt()
        if callRequestId == nil, call.say == nil, !call.ring.requestId.isEmpty { callRequestId = call.ring.requestId }
        // Once per call: afterwards the user may prefer to read the chat.
        if call.isAnswered || call.isOutgoing, isActive, call.uuid != shownCall {
            shownCall = call.uuid
            isCallShown = true
        }
    }

    /// The buttons follow the request the voice talks about.
    private func spoken(_ say: CallSay) { callRequestId = say.requestId.isEmpty ? nil : say.requestId }

    private func callEnded(_ s: CallMachine.Summary) {
        callRequestId = nil
        store.update { $0.add(CallRecord(s)) }
        if !isCallShown {
            calls.forgetEnded()
        } else if let ended = calls.ended, ended.outcome != .unreachable {
            Task {
                try? await Task.sleep(for: .seconds(s.reason == .hungUp ? 0.5 : 1.2))
                if calls.ended == ended { closeEndedCall() }
            }
        } else if calls.ended == nil {
            isCallShown = false
        }
        if !isActive, s.notice != nil, !s.isOutgoing || s.seconds != nil { notify(String(localized: "Call dropped"), in: s.ring.sessionId, name: s.ring.callerName) }
        Task {
            try? await Task.sleep(for: .seconds(6))
            await calls.goodbye?.value
            await link.waitUntilSent(seconds: 2)
            await disconnectIfIdle()
        }
    }

    func select(_ new: Tab) {
        if new == tab { tabTaps += 1 } else { tab = new }
    }

    /// A tap on a widget.
    func open(_ link: WidgetLink) {
        loadPairing()
        switch link {
        // Any app can open such an address, so only what is there already.
        case .chat(let id): if store.rows.contains(where: { $0.id == id }) { show(id) }
        case .usage:
            if calls.call == nil { closeEndedCall() } else { isCallShown = false }
            tab = .settings
            settingsPage = .usage
        }
    }
    /// The page of the settings that is wanted, until it has opened.
    var settingsPage: SettingsPage?

    func open(session: String, at message: String? = nil) {
        guard !session.isEmpty else { return }
        tab = .chats
        chat = session
        chatRequests += 1
        if let message { store.thread(session).target = message }
    }

    /// Messages count as read only while the user can see them.
    /// A live picture that nobody sees is not fetched.
    private func watchCall() { calls.isWatched = isActive && isCallShown }

    private func followScreen() {
        let place = tab == .chats ? chat : nil
        // Not when the app leaves the screen and comes back: a song goes on.
        if place != lastPlace { player.stop() }
        lastPlace = place
        let visible = isActive && tab == .chats ? chat : nil
        guard visible != store.visible else { return }
        store.visible = visible
        if let visible { DeliveredAlerts.remove { session, _ in session == visible } }
        // Also one that is about to begin.
        recorder.interrupt()
    }

    func delete(chat id: String) {
        if chat == id { chat = nil }
        player.stop()
        if recorder.chat == id { recorder.cancel() }
        store.thread(id).photos = []
        let files = store.state.messages[id]?.flatMap(\.attachments).flatMap(\.blobs) ?? []
        let photo = store.state.avatars[id]?.photo
        store.update { $0.delete(id) }
        if let photo { avatars.remove(photo) }
        DeliveredAlerts.remove { session, _ in session == id }
        INInteraction.delete(with: id, completion: nil)
        Task { [images] in await images.remove(files) }
    }

    @ObservationIgnored private var badge: Set<String>?
    private func listsChanged() {
        // Before the first unlock the lists are empty, and only look as if everything had been read.
        guard isPaired else { return }
        if store.unreadChats != badge { updateBadge() }
        shareAvatars()
    }

    /// `seen`: the chat the user has just dealt with.
    private func updateBadge(seen: String? = nil) {
        guard isLive else { return }
        var unread = store.unreadChats
        // The app may not have heard of what the extension has shown and counted. What it did know about, the user has read by now.
        if !link.isUpToDate {
            unread.formUnion(AppGroup.unreadChats.subtracting(badge ?? []).subtracting([seen, store.visible].compactMap(\.self)))
        }
        badge = store.unreadChats
        AppGroup.unreadChats = unread
        UNUserNotificationCenter.current().setBadgeCount(unread.count)
    }

    /// Notifications show the picture of the chat; the extension that builds them cannot draw it.
    private func shareAvatars() {
        if isLive { avatars.share(Dictionary(uniqueKeysWithValues: store.rows.map { ($0.id, .init(name: $0.name, look: store.avatars[$0.id])) })) }
    }

    // MARK: Pairing

    func pair(_ code: PairingCode) async -> String? {
        do {
            // Before the claim, because a used code cannot be tried again.
            let newKeys = try DeviceKeys.create()
            let config = try await RelayClient.claim(code)
            endSound()
            // CallKit takes a moment to end a call, and its line in the list belongs to the old Mac.
            for _ in 0..<20 where calls.call != nil { try? await Task.sleep(for: .milliseconds(50)) }
            if let old = pairing { await link.forget(room: old.config.room, folder: folder) }
            let p = Pairing(config: config, macName: code.macName)
            await forgetMac()
            // In one step: `loadPairing` takes a stored pairing without connection state for a leftover.
            try newKeys.save()
            try p.save()
            try link.configure(config, folder: folder)
            keys = newKeys
            lastHello = nil
            pairing = p
            push?.setEnabled(true)
            registerForAlerts()
            await link.start()
            // The questions of iOS come by themselves, one after the other.
            Task { await permissions.askMissing() }
            return nil
        } catch {
            return Self.pairingError(error)
        }
    }

    static func pairingError(_ error: Error) -> String {
        switch error {
        case let e as KeyError: e.message
        case RelayError.http(404): String(localized: "This code has expired. Get a new one on your Mac.")
        case RelayError.http(429): String(localized: "Too many attempts. Try again in a few minutes.")
        case is Keychain.Failure: String(localized: "Couldn't save. Restart your iPhone and try again.")
        default: String(localized: "Couldn't reach your Mac. Try again.")
        }
    }

    private func endSound() {
        if calls.call != nil { calls.hangUp() }
        player.stop()
        video.stop()
        recorder.cancel()
    }

    /// Everything that came from the Mac or was written to it.
    /// Must not take long: while pairing, what the used code gave is not in the keychain yet.
    private func forgetMac() async {
        await images.clear()
        avatars.clear()
        previews.sweep(keeping: [])
        chat = nil
        tab = .chats
        store.reset()
        starts.reset()
        defaults.removeObject(forKey: Self.placeKey)
        AppGroup.unreadChats = []
        AppGroup.forgetGlance()
        if isLive { await cards.endAll() }
        updateBadge()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        UIApplication.shared.shortcutItems = []
        INInteraction.deleteAll(completion: nil)
    }

    func unpair() async {
        endSound()
        let goodbye = hello(hasTokens: false)
        // From here on no other hello may give the Mac a token again.
        keys = nil
        alertToken = nil
        push?.setEnabled(false)
        UIApplication.shared.unregisterForRemoteNotifications()
        if let goodbye {
            link.send(.hello(goodbye), ttl: 86_400)
            await link.waitUntilSent(seconds: 2)
        }
        if let p = pairing { await link.forget(room: p.config.room, folder: folder) }
        Pairing.clear()
        DeviceKeys.delete()
        await forgetMac()
        pairing = nil
    }
}

extension URL {
    /// Counts for everything in the folder.
    mutating func excludeFromBackup() {
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? setResourceValues(v)
    }
}

#if DEBUG
extension AppModel {
    func demo(pairing: Pairing?, callRequest: String?) {
        self.pairing = pairing
        callRequestId = callRequest
        hasVoIPToken = true
    }
}
#endif

/// What the app may do.
@MainActor @Observable
final class Permissions {
    enum State: Equatable { case unknown, granted, denied }
    private(set) var microphone = State.unknown
    private(set) var notifications = State.unknown
    /// False until iOS was asked for the first time; then `unknown` means that the user never answered.
    private(set) var isRead = false

    init(microphone: State = .unknown, notifications: State = .unknown) {
        self.microphone = microphone
        self.notifications = notifications
        isRead = microphone != .unknown || notifications != .unknown
    }

    func refresh() async {
        readMicrophone()
        notifications = switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral: .granted
        case .denied: .denied
        default: .unknown
        }
        isRead = true
    }

    private func readMicrophone() {
        microphone = switch AVAudioApplication.shared.recordPermission {
        case .granted: .granted
        case .denied: .denied
        default: .unknown
        }
    }

    /// Whether the app may hear the user. iOS asks them if they were never asked.
    func askMicrophone() async -> Bool {
        _ = await AVAudioApplication.requestRecordPermission()
        readMicrophone()
        return microphone == .granted
    }

    func askNotifications() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        await refresh()
    }

    /// iOS asks only for what was never answered.
    func askMissing() async {
        _ = await askMicrophone()
        await askNotifications()
    }
}
