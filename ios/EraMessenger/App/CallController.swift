import AVFoundation
import CallKit
import EraCore
import Observation
import UIKit

/// Loudness history for the meter; separate so that only the meter redraws.
@MainActor @Observable
final class LevelMeter {
    static let count = 5
    private(set) var levels = [Float](repeating: 0, count: count)

    /// Of the voice at the other end.
    var voice: Float = 0

    func add(_ level: Float) { levels.removeFirst(); levels.append(level) }
    func reset() { levels = [Float](repeating: 0, count: Self.count) }
}

/// Runs `CallMachine` against CallKit, the sound engine and the relay.
@MainActor @Observable
final class CallController {
    private(set) var call: CallMachine.Active?
    /// The call before, until its screen is closed or another one begins.
    private(set) var ended: EndedCall?
    private(set) var route: AudioRoute = .earpiece
    /// Headphones or a car are there, so the user chooses from the list of the system.
    private(set) var hasOtherDevices = false
    let meter = LevelMeter()
    /// The live picture, also while it is on its way. After the call its last picture stays as long as the screen.
    private(set) var live: LivePlayer?
    /// The user looks at the screen of the call. Without that no picture is fetched.
    @ObservationIgnored var isWatched = false { didSet { if isWatched != oldValue { live?.isWatched = isWatched } } }
    /// The user answered or began a call, so its screen should open.
    @ObservationIgnored var onStarted: () -> Void = {}
    /// After every call, also those that never rang.
    @ObservationIgnored var onEnded: (CallMachine.Summary) -> Void = { _ in }
    /// A ring that came too late or during another call, and therefore only shows up in the call list.
    @ObservationIgnored var onMissed: (CallRing) -> Void = { _ in }
    /// When a sentence of the Mac begins, which can be later than its arrival.
    @ObservationIgnored var onSay: (CallSay) -> Void = { _ in }

    @ObservationIgnored private var machine: CallMachine
    @ObservationIgnored private var timers: [CallMachine.Timer: Task<Void, Never>] = [:]
    @ObservationIgnored private let link: RelayLink
    @ObservationIgnored private let audio: CallAudio
    @ObservationIgnored private let kit: CallKitAdapter?
    @ObservationIgnored private let liveLine: (String) -> (any LiveLine)?
    /// Whether the speaker is on because of the live picture. Nil until that is decided; false also when the user has touched it since.
    @ObservationIgnored private var hasLiveSpeaker: Bool?
    /// `route` is the one of this call.
    @ObservationIgnored private var knowsRoute = false
    /// Sound from the Mac for the sentences of this call.
    @ObservationIgnored private var feeds: [(turn: Int, text: String, feed: SpeechFeed)] = []
    /// The newest sentence of the Mac, also after the call.
    @ObservationIgnored private var newest: CallSay?
    /// The newest call with a Mac that listens along. It wants to know how its texts were heard, also the last one, which nobody answers.
    @ObservationIgnored private var listeningCall: String?
    /// The turn of the text that is being said. A text that goes on after an interruption keeps it, though the Mac counts on.
    @ObservationIgnored private var textTurn = 0
    /// The newest answer that went out while it was being spoken.
    @ObservationIgnored private var answer: LiveAnswer?
    /// End of that answer, until the call takes it.
    @ObservationIgnored private var lastPiece: CallVoice?
    /// Recordings of this call on their way. A hang-up waits for them, because the Mac still acts on what was said last.
    @ObservationIgnored private var uploads: Task<Void, Never>?
    /// The hang-up that waits. The connection must last until it is out.
    @ObservationIgnored private(set) var goodbye: Task<Void, Never>?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private(set) var background = UIBackgroundTaskIdentifier.invalid

    private static let finishedKey = "calls.finished", activeKey = "calls.active"

    /// `liveLine`: for the demo and for tests, which have no relay.
    init(link: RelayLink, audio: CallAudio, kit: CallKitAdapter?, defaults: UserDefaults = .standard, liveLine: ((String) -> (any LiveLine)?)? = nil) {
        self.link = link
        self.audio = audio
        self.kit = kit
        self.defaults = defaults
        self.liveLine = liveLine ?? { [weak link] in link?.liveLine($0) }
        machine = CallMachine(finished: defaults.stringArray(forKey: Self.finishedKey) ?? [])
        audio.onEvent = { [weak self] in self?.audioEvent($0) }
        kit?.onEvent = { [weak self] in self?.kitEvent($0) }
    }

    // MARK: Input

    /// Must stay synchronous up to CallKit: iOS kills an app that does not report a push at once.
    func ring(_ ring: CallRing?, mustReport: Bool?) {
        if let ring { run(.ring(ring, mustReport: mustReport)) } else { run(.unreadablePush(mustReport: mustReport ?? true)) }
    }

    /// The user calls, about the request in `ring` or to say something. `isHopeless`: it will not be answered, and that is shown after a moment.
    func dial(_ ring: CallRing, talks: Bool, isHopeless: Bool = false, isVideo: Bool = false) {
        run(.dial(ring, talks: talks, isHopeless: isHopeless, isVideo: isVideo))
        if link.isMacReachable { macReached() }
    }

    func macReached() { run(.macReached) }
    func forgetEnded() {
        ended = nil
        guard call == nil else { return }
        // Without a screen this comes before `followLive`, and nobody else would close its line.
        live?.stop()
        live = nil
    }

    func receive(_ message: Message) {
        switch message {
        case .callRing(let r): ring(r, mustReport: nil)
        case .callSay(let s):
            guard s.callId == call?.ring.callId else { return }
            if s.turn > newest?.turn ?? 0 || s.callId != newest?.callId { newest = s }
            if s.listensLive == true { listeningCall = s.callId }
            if let answer, answer.turn.callId != s.callId || answer.turn.turn < s.turn { answer.settle(.over) }
            // Before the machine speaks it, which can be at once.
            if s.voice != nil, !feeds.contains(where: { $0.turn == s.turn }) { feeds = feeds.suffix(3) + [(s.turn, s.text, SpeechFeed())] }
            run(.say(s))
        case .callSpeech(let s):
            guard s.callId == call?.ring.callId else { return }
            feeds.last { $0.turn == s.turn }?.feed.add(s)
        case .callHint(let h):
            if h.isComplete != nil { audio.hint(h) }
            if let answer, answer.has(h), let isReceived = h.isReceived { settle(answer, isReceived) }
        case .callLive(let l): run(.live(l))
        case .callWork(let w): run(.work(w))
        case .callEnd(let e):
            let old = answer
            // What was said last goes out as a new matter: nobody listens along any more.
            if old?.turn.callId == e.callId { answer = nil }
            run(.macEnded(e))
            if old?.turn.callId == e.callId { old?.settle(.over) }
        case .receipt(let r) where r.result != .accepted: run(.tapRefused(r.message))
        default: break
        }
    }

    /// A call as it is remembered for the next launch.
    struct Remembered: Codable {
        var ring: CallRing
        var startedAt: Millis
        var isOutgoing: Bool
        /// Nobody wants to be told about a call of yesterday.
        static let news: Millis = 600_000
    }

    /// The previous process died during a call. The Mac still thinks we are talking.
    func recoverAfterCrash(now: Millis = .now) -> CallMachine.Summary? {
        guard let d = defaults.data(forKey: Self.activeKey) else { return nil }
        defaults.removeObject(forKey: Self.activeKey)
        // Until December 2026 only the ring was kept.
        guard call == nil, let c = (try? EraJSON.decode(Remembered.self, from: d))
            ?? (try? EraJSON.decode(CallRing.self, from: d)).map({ Remembered(ring: $0, startedAt: now, isOutgoing: false) }) else { return nil }
        link.send(.callEnd(CallEnd(callId: c.ring.callId, reason: .failed)), ttl: 600)
        // Whether the Mac had taken a call of the user is not known, so the list does not say that it was out of reach.
        return CallMachine.Summary(ring: c.ring, reason: c.isOutgoing ? .hungUp : .failed, wasAnswered: true, isOutgoing: c.isOutgoing,
                                   startedAt: c.startedAt, notice: now - c.startedAt < Remembered.news ? String(localized: "The call dropped. You can write here instead.") : nil)
    }

    func hangUp() {
        guard let id = call?.uuid else { return }
        guard let kit else { return run(.userEnded) }
        kit.requestEnd(id) { [weak self] in self?.run(.userEnded) }
    }

    func setMuted(_ muted: Bool) {
        guard let id = call?.uuid else { return }
        if let kit { kit.requestMute(id, muted) { [weak self] in self?.mute(muted) } } else { mute(muted) }
    }

    func toggleSpeaker() {
        if hasLiveSpeaker == true { hasLiveSpeaker = false }
        audio.setSpeaker(route != .speaker)
    }
    func showLive(_ isOn: Bool) { run(.showLive(isOn)) }
    /// A tap on an empty place of the call screen cuts the voice short. The end of an answer is found by its pause.
    func interrupt() { if call?.phase == .speaking { run(.skipSpeech) } }
    func tapped() { run(.tapped) }

    private func mute(_ muted: Bool) { audio.setMuted(muted); run(.muted(muted)) }

    private func kitEvent(_ e: CallKitAdapter.Event) {
        switch e {
        case .answer(let id, let fulfill):
            begin(id, .answered, fulfill)
        case .start(let id, let fulfill):
            begin(id, .dialed, fulfill)
        case .end(let id): if call?.uuid == id { run(.userEnded) }
        case .mute(let id, let on): if call?.uuid == id { mute(on) }
        case .activated: run(.audioActivated)
        case .deactivated:
            audio.stop()
            run(.audioInterrupted)
        case .reset: run(.providerReset)
        }
    }

    private func begin(_ id: UUID, _ event: CallMachine.Event, _ fulfill: @escaping () -> Void) {
        guard let c = call, c.uuid == id else {
            // Given up in the same moment. CallKit must not show a call that nobody can end.
            fulfill()
            kit?.reportEnded(id, .remoteEnded)
            return
        }
        audio.configureSession(preferSpeaker: c.ring.hasImages)
        knowsRoute = false
        run(event)
        onStarted()
        Task {
            await link.start()
            fulfill()
            #if targetEnvironment(simulator)
            // The simulator never calls didActivate.
            try? await Task.sleep(for: .seconds(1))
            try? AVAudioSession.sharedInstance().setActive(true)
            run(.audioActivated)
            #endif
        }
    }

    private func audioEvent(_ e: AudioEvent) {
        switch e {
        case .speechFinished(let id): run(.speechFinished(id: id))
        case .level(let l): if call?.phase == .listening { meter.add(l) }
        case .voice(let l): meter.voice = l
        case .speechStarted: run(.speechStarted)
        case .cutIn(let id): run(.cutIn(id: id))
        case .utterance(let d, let ms, let last):
            lastPiece = last
            run(.utterance(d, durationMs: ms))
            // Answered on the screen in the same moment.
            if var p = lastPiece {
                (p.audio, p.isCancelled) = (Data(), true)
                lastPiece = nil
                send(p)
            }
        case .piece(let p): send(p)
        case .heard(let s): if s.callId == listeningCall { link.send(.callStats(s), ttl: 600) }
        case .silence: run(.silence)
        case .interrupted: run(.audioInterrupted)
        case .resumed: run(.audioResumed)
        case .failed: run(.audioFailed)
        case .microphoneDenied: run(.microphoneDenied)
        case .route(let r, let others):
            // Changed in the system's own screen of the call, or headphones were put on.
            if route == .speaker, r != .speaker, hasLiveSpeaker == true { hasLiveSpeaker = false }
            // The headphones are gone, so it is decided anew. Who chose the iPhone while they are there wants the ear.
            if case .external = route, r == .earpiece, !others { hasLiveSpeaker = nil }
            route = r
            hasOtherDevices = others
            knowsRoute = true
            shareSpeaker()
            UIDevice.current.isProximityMonitoringEnabled = call?.isAnswered == true && r == .earpiece
        }
    }

    // MARK: Effects

    private func run(_ event: CallMachine.Event) {
        let effects = machine.handle(event)
        let turn = call?.say?.turn
        call = machine.active
        if call != nil, ended != nil { ended = nil }
        if let s = call?.say, s.turn != turn, s.resumes != true {
            textTurn = s.turn
            onSay(s)
        }
        effects.forEach(perform)
        followLive()
        if effects.contains(where: { if case .ended = $0 { true } else { false } }) {
            defaults.set(machine.finished, forKey: Self.finishedKey)
        }
    }

    private func perform(_ effect: CallMachine.Effect) {
        switch effect {
        case .report(let id, let ring):
            holdBackground()
            kit?.report(id, caller: ring.callerName, sessionId: ring.sessionId, hasVideo: ring.hasImages) { [weak self] report in
                switch report {
                case .ringing: self?.run(.reported(callId: ring.callId))
                case .known: break
                case .refused(let filtered): self?.run(.reportFailed(callId: ring.callId, filtered: filtered))
                }
            }
        case .startInCallKit(let id, let ring):
            holdBackground()
            guard let kit else {
                run(.dialed)
                return run(.audioActivated)
            }
            kit.start(id, caller: ring.callerName, sessionId: ring.sessionId, hasVideo: ring.hasImages) { [weak self] in self?.run(.dialFailed) }
        case .connectedInCallKit(let id): kit?.reportConnected(id)
        case .reportAndEnd(let id, let ring):
            kit?.report(id, caller: ring?.callerName ?? "Messengera", sessionId: ring?.sessionId ?? "", hasVideo: false) { _ in }
            kit?.reportEnded(id, .unanswered)
            if let ring { onMissed(ring) }
        case .endInCallKit(let id, let how):
            let reason: CXCallEndedReason = switch how {
            case .failed: .failed
            case .remote: .remoteEnded
            case .unanswered: .unanswered
            case .elsewhere: .answeredElsewhere
            }
            kit?.reportEnded(id, reason)
        case .connect:
            Task { await link.start() }
        case .send(let m):
            // An old answer or hang-up means nothing to a later call, and nobody wants a call they gave up on.
            var ttl = 600.0
            switch m {
            case .callAnswer: rememberActive()
            case .callRequest(let r):
                rememberActive()
                ttl = CallMachine.dialWait
                if let goodbye {
                    // The Mac would say that it is busy with the call before.
                    Task {
                        await goodbye.value
                        if call?.ring.callId == r.callId { link.send(m, ttl: ttl) }
                    }
                    return
                }
            case .callShow: ttl = CallMachine.liveWait
            // With a call still on, this one turns away a second caller.
            case .callEnd where call == nil:
                if let uploads {
                    goodbye = Task { [link] in
                        await Self.wait(for: uploads, seconds: 12)
                        link.send(m, ttl: ttl)
                    }
                    return
                }
            default: break
            }
            link.send(m, ttl: ttl)
        case .startAudio: audio.start()
        case .stopAudio:
            audio.stop()
            audio.setMuted(false)
        case .speak(let id, let text):
            let turn = call.flatMap { $0.speech == .say ? CallTurn(callId: $0.ring.callId, turn: textTurn) : nil }
            meter.voice = 0
            audio.speak(id: id, text, from: source(text), hears: call?.mayBeCutShort == true, turn: turn, live: liveTurn)
        case .resumeSpeech: audio.resumeSpeech(hears: call?.mayBeCutShort == true, live: liveTurn)
        case .stopSpeech: audio.stopSpeech()
        case .ringBack: audio.ringBack()
        case .think: audio.think()
        case .stopThinking: audio.stopThinking()
        case .live(let id, let ring, let isOn):
            kit?.update(id, caller: ring.callerName, sessionId: ring.sessionId, hasVideo: isOn || ring.hasImages)
        case .listen(let seconds, let isQuiet):
            meter.reset()
            audio.listen(noSpeechSeconds: seconds, isQuiet: isQuiet, live: liveTurn)
        case .stopListening: audio.stopListening()
        case .upload(let callId, let turn, let wav, let ms):
            let interrupts = call?.isOnHold == true ? true : nil
            let live = finish(LiveAnswer.Recording(wav: wav, durationMs: ms, interrupts: interrupts), lastPiece)
            lastPiece = nil
            enqueue { await $0.deliver(callId, turn, .init(wav: wav, durationMs: ms, interrupts: interrupts), live) }
        case .uploadLastWords(let callId, let turn, let overSpeech):
            let interrupts = overSpeech ? true : nil
            // Asked for at once: the sound stops right after this.
            let (words, done) = AsyncStream.makeStream(of: (LiveAnswer.Recording, CallVoice?).self)
            audio.lastWords { wav, ms, last in
                if let wav { done.yield((.init(wav: wav, durationMs: ms, interrupts: interrupts), last)) }
                done.finish()
            }
            enqueue { for await (words, last) in words { await $0.deliver(callId, turn, words, $0.finish(words, last)) } }
        case .schedule(let t, let seconds):
            timers[t]?.cancel()
            timers[t] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                if !Task.isCancelled { self?.run(.timer(t)) }
            }
        case .cancel(let t): timers.removeValue(forKey: t)?.cancel()
        case .cancelAllTimers:
            timers.values.forEach { $0.cancel() }
            timers = [:]
        case .ended(let summary):
            feeds = []
            defaults.removeObject(forKey: Self.activeKey)
            UIDevice.current.isProximityMonitoringEnabled = false
            uploads = nil
            textTurn = 0
            hasLiveSpeaker = nil
            // iOS may have ended the first one while the phone was ringing; without sound the app would now stop before the hang-up is out.
            holdBackground()
            // A long talk may still be on its way to the Mac. iOS gives about half a minute.
            releaseBackground(after: 28)
            ended = EndedCall(summary)
            onEnded(summary)
        }
    }

    // MARK: Live picture

    /// Nobody watches with the phone at the ear.
    private func shareSpeaker() {
        guard let call, knowsRoute else { return }
        if call.isLive, hasLiveSpeaker == nil {
            hasLiveSpeaker = route == .earpiece && !hasOtherDevices
            if hasLiveSpeaker == true { audio.setSpeaker(true) }
        // While the next picture is on its way, the sound does not jump to the ear and back.
        } else if !call.wantsLive, hasLiveSpeaker != nil {
            if hasLiveSpeaker == true { audio.setSpeaker(false) }
            hasLiveSpeaker = nil
        }
    }

    private func followLive() {
        guard let call else {
            live?.stop()
            return
        }
        shareSpeaker()
        guard call.wantsLive, call.isAnswered else {
            live?.stop()
            if live != nil { live = nil }
            return
        }
        if live == nil {
            live = LivePlayer(of: call.live?.source) { [weak self] in self?.showLive(false) }
            live?.isWatched = isWatched
        }
        if let l = call.live, l.state == .on, let stream = l.stream { live?.show(stream, of: l.source) { liveLine(stream) } }
    }

    /// The Mac's sentences come with their sound; the phone's own ones were recorded with the same voice.
    private func source(_ text: String) -> SpeechFeed? {
        feeds.last { $0.text == text }?.feed ?? Voices.recorded(text, defaults)
    }

    private func rememberActive() {
        if let call, let d = try? EraJSON.encode(Remembered(ring: call.ring, startedAt: call.startedAt, isOutgoing: call.isOutgoing)) { defaults.set(d, forKey: Self.activeKey) }
    }

    /// Every recording names its turn, so none has to wait behind one that is stuck.
    private func enqueue(_ work: @escaping @MainActor (CallController) async -> Void) {
        let before = uploads
        let mine = Task { [weak self] in if let self { await work(self) } }
        uploads = Task {
            await before?.value
            await mine.value
        }
    }

    private static func wait(for task: Task<Void, Never>, seconds: Double) async {
        let (first, done) = AsyncStream.makeStream(of: Void.self)
        Task { await task.value; done.finish() }
        Task { try? await Task.sleep(for: .seconds(seconds)); done.finish() }
        for await _ in first {}
    }

    // MARK: Listening along

    /// Nil when the Mac does not take the answer to its newest sentence while it is being spoken.
    private var liveTurn: CallTurn? { call.flatMap { c in newest?.listensLive == true ? CallTurn(callId: c.ring.callId, turn: c.lastTurn) : nil } }

    private func send(_ p: CallVoice) {
        if answer?.has(p) != true {
            answer?.settle(.over)
            answer = LiveAnswer(p)
        }
        // After the call nobody waits for the end of something that does not count. During it the Mac must know that the text goes on, whatever it missed.
        guard p.isCancelled == true ? call?.ring.callId == p.callId : answer?.state != .refused else { return }
        link.send(.callAudio(p), ttl: 30, group: answer?.group)
    }

    /// The end of an answer that went out as pieces. Nil when it did not.
    private func finish(_ r: LiveAnswer.Recording, _ last: CallVoice?) -> LiveAnswer? {
        guard let last else { return nil }
        send(last)
        answer?.recording = r
        var end = last
        (end.audio, end.isCancelled) = (Data(), true)
        answer?.cancellation = end
        return answer
    }

    private func settle(_ a: LiveAnswer, _ isReceived: Bool) {
        let hadIt = a.state == .received
        a.settle(isReceived ? .received : .refused)
        // It lost the answer after all, for example because it was started again.
        if hadIt, !isReceived, let r = a.recording { enqueue { await $0.deliver(a.turn.callId, a.turn.turn, r, a) } }
    }

    /// Returns when the Mac has the answer, or when nothing more can be done.
    private func deliver(_ callId: String, _ turn: Int, _ r: LiveAnswer.Recording, _ live: LiveAnswer?) async {
        if let live {
            if await live.arrives(within: 3) || live.isUploaded { return }
            live.isUploaded = true
        }
        await upload(callId, turn, r, live)
    }

    /// Milliseconds. Nobody says so much a second time.
    private static let longTalk = 25_000

    private func upload(_ callId: String, _ turn: Int, _ r: LiveAnswer.Recording, _ live: LiveAnswer?) async {
        let sound = await Self.small(r.wav)
        // In a lift the connection is away for longer than a moment.
        for wait in r.durationMs >= Self.longTalk ? [0.6, 1.5, 3, 5, 5, 10, 10, 15, 15, 15, 20, 20, 20, 20, nil] : [0.6, 1.5, nil] {
            let blob = try? await link.upload(sound)
            // The pieces arrived after all.
            if let live, live.state == .received { return live.isUploaded = false }
            if let blob {
                link.send(.callUtterance(CallUtterance(callId: callId, turn: turn, audioBlobId: blob, durationMs: r.durationMs, interrupts: r.interrupts, heardChars: live?.heardChars)), ttl: 120)
                return
            }
            if let wait { try? await Task.sleep(for: .seconds(wait)) }
        }
        // Not to be mentioned in the next call.
        guard call?.ring.callId == callId else { return }
        if let live, let end = live.cancellation {
            // The user will say it again, perhaps differently: this one must not arrive later.
            live.settle(.over)
            link.withdraw(live.group)
            link.send(.callAudio(end), ttl: 30)
        }
        run(.uploadFailed(turn: turn))
    }

    /// Minutes of sound are more than the relay takes at once.
    private nonisolated static func small(_ wav: Data) async -> Data {
        guard wav.count > Wav.rate * 2 * 90 else { return wav }
        return await Task.detached {
            let samples = wav.dropFirst(44).withUnsafeBytes { Array(UnsafeRawBufferPointer(rebasing: $0[..<($0.count / 2 * 2)]).bindMemory(to: Int16.self)) }
            return VoiceCodec.packed(samples) ?? wav
        }.value
    }

    /// Ringing in the background: keep running until the call is over and its last message is out.
    private func holdBackground() {
        guard background == .invalid else { return }
        background = UIApplication.shared.beginBackgroundTask { [weak self] in MainActor.assumeIsolated { self?.releaseBackground() } }
    }
    private func releaseBackground(after seconds: Double) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if self?.call == nil { self?.releaseBackground() }
        }
    }
    func releaseBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }
}

#if DEBUG
extension CallController {
    /// For tests that run without CallKit.
    func answerWithoutCallKit() {
        guard kit == nil, call?.isAnswered == false else { return }
        run(.answered)
        onStarted()
        run(.audioActivated)
    }

    /// Automated runs in the simulator, which shows no call screen: `-auto-answer`.
    func autoAnswer() {
        Task {
            while true {
                try? await Task.sleep(for: .seconds(1))
                guard let c = call, !c.isAnswered else { continue }
                // The simulator has no call UI and ends every CallKit call right after the answer, hence `-no-callkit`.
                if let kit { kit.requestAnswer(c.uuid) } else { answerWithoutCallKit() }
            }
        }
    }

    func show(_ e: EndedCall) { ended = e }
    func show(_ c: CallMachine.Active, levels: [Float], route: AudioRoute) {
        machine.show(c)
        call = c
        self.route = route
        followLive()
        if case .external = route { hasOtherDevices = true }
        levels.forEach(meter.add)
        meter.voice = 0.6
    }
}
#endif
