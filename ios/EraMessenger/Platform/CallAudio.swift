import AVFoundation
import EraCore
import Foundation

enum AudioRoute: Equatable, Sendable {
    case earpiece, speaker
    /// The name of the device.
    case external(String, isCar: Bool = false)
}

enum AudioEvent: Sendable {
    case speechFinished(id: Int)
    case level(Float)
    /// Loudness of the voice that speaks, from 0 to 1.
    case voice(Float)
    case speechStarted
    /// The user began to talk over text `id`, which is on hold now. An utterance follows.
    case cutIn(id: Int)
    case utterance(Data, durationMs: Int)
    case silence
    case interrupted, resumed
    /// The engine cannot run at all.
    case failed
    case microphoneDenied
    /// `hasOthers`: something besides the phone itself can carry the sound.
    case route(AudioRoute, hasOthers: Bool = false)
}

/// Sound of a call: speaks one text or records one answer at a time.
/// Methods return at once and may be called from any thread; events arrive on the main actor.
protocol CallAudio: AnyObject, Sendable {
    @MainActor var onEvent: (AudioEvent) -> Void { get set }
    /// Must run before the answer action is fulfilled. Does not activate the session; CallKit does.
    func configureSession(preferSpeaker: Bool)
    func start()
    func stop()
    /// `feed`: the sound of the text, or nil to read it with a voice of the phone. `hears`: the user may talk over it.
    func speak(id: Int, _ text: String, from feed: SpeechFeed?, hears: Bool)
    /// Goes on after a `cutIn` that was no answer.
    func resumeSpeech(hears: Bool)
    func stopSpeech()
    /// Plays the tone of a phone that rings at the other end, until something is said or stopped.
    func ringBack()
    /// Plays a quiet sound until something is said, listened to or stopped. A text on hold stays on hold.
    func think()
    func stopThinking()
    func listen(noSpeechSeconds: Double)
    /// Drops the recording.
    func stopListening()
    /// Ends the recording and returns what was said so far, for a call that is over.
    func lastWords(_ done: @escaping @Sendable (Data?, _ durationMs: Int) -> Void)
    func setMuted(_ muted: Bool)
    func setSpeaker(_ on: Bool)
}

/// Speech and microphone share one engine with voice processing, so the phone does not hear itself.
///
/// The engine set-up and the handling of configuration changes follow CallMeClaude's AudioIO.swift
/// (MIT License, Copyright (c) 2026 CallMeClaude contributors).
final class EngineCallAudio: CallAudio, @unchecked Sendable {
    @MainActor var onEvent: (AudioEvent) -> Void = { _ in }

    // Everything below is touched on `q` only.
    private let q = DispatchQueue(label: "era.audio")
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    /// Plays the sound of thinking next to a text on hold.
    private var chime: AVAudioPlayerNode?
    /// Speed of the Mac's voice; the phone's own voices know theirs.
    private var pace: AVAudioUnitTimePitch?
    private var observers: [NSObjectProtocol] = []
    private var isWanted = false
    private var isMuted = false
    private var prefersSpeaker = false
    /// Set while the sound is not up yet; also counts restarts, so that an old retry does nothing.
    private var bringUp = 0
    private var isSettling = false
    private var lastRoute = ""
    private var micFormat: AVAudioFormat?
    private var speech: (any SpeechSource)?
    /// Text of `speech`, for the case that its sound does not come.
    private var speechText = ""
    private var recorder: UtteranceRecorder?
    /// The recorder waits for somebody to talk over the phone's own voice.
    private var isOverSpeech = false
    /// The user did, so the text is on hold.
    private var isOnHold = false
    private var listenId = 0
    private var lastLevelAt = Date.distantPast

    private static let playFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!

    @MainActor init() {}

    /// For callbacks from the system, which arrive on threads of their own.
    private func onQueue(_ work: @escaping @Sendable (EngineCallAudio) -> Void) { q.async { work(self) } }

    private func emit(_ e: AudioEvent) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onEvent(e) } }
    }

    // MARK: Session

    func configureSession(preferSpeaker: Bool) {
        q.async { self.prefersSpeaker = preferSpeaker }
        Self.setCategory()
    }

    private static func setCategory() {
        let s = AVAudioSession.sharedInstance()
        do {
            try s.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
            try s.setPreferredIOBufferDuration(0.02)
            // Otherwise iOS drops every vibration while the microphone is open.
            try s.setAllowHapticsAndSystemSoundsDuringRecording(true)
        } catch {
            Log.call.error("audio session: \(error.localizedDescription, privacy: .public)")
        }
    }

    func setSpeaker(_ on: Bool) {
        q.async {
            self.prefersSpeaker = on
            self.applySpeaker()
        }
    }

    private func applySpeaker() {
        try? AVAudioSession.sharedInstance().overrideOutputAudioPort(prefersSpeaker ? .speaker : .none)
        // Chosen before the sound is up: it counts from then on, and the button shows it now.
        if engine == nil, !Self.hasOthers() { emit(.route(prefersSpeaker ? .speaker : .earpiece)) } else { emitRoute() }
    }

    private static func currentRoute() -> AudioRoute {
        guard let o = AVAudioSession.sharedInstance().currentRoute.outputs.first else { return .earpiece }
        switch o.portType {
        case .builtInReceiver: return .earpiece
        case .builtInSpeaker: return .speaker
        default: return .external(o.portName, isCar: o.portType == .carAudio)
        }
    }

    /// Also while the speaker is on: headphones show up among the microphones.
    private static func hasOthers() -> Bool {
        if case .external = currentRoute() { return true }
        return AVAudioSession.sharedInstance().availableInputs?.contains { $0.portType != .builtInMic } == true
    }

    private func emitRoute() { emit(.route(Self.currentRoute(), hasOthers: Self.hasOthers())) }

    // MARK: Engine

    func start() {
        q.async {
            self.isWanted = true
            guard self.engine == nil else { return }
            self.observeSession()
            // Headphones win over the loudspeaker that a call with pictures starts with.
            if case .external = Self.currentRoute() { self.prefersSpeaker = false }
            self.applySpeaker()
            self.bringUpEngine()
        }
    }

    /// Right after an answer the phone often has no microphone format yet, and voice processing changes the set-up once more.
    /// So this tries for some seconds before the call is given up.
    private func bringUpEngine(since began: Date = Date(), isRetry: Bool = false) {
        bringUp += 1
        let turn = bringUp
        if startEngine() {
            emitRoute()
            // What should have been said meanwhile was lost.
            if isRetry { emit(.resumed) }
            return
        }
        guard began.timeIntervalSinceNow > -Self.patience else {
            Log.call.error("the sound did not come up")
            return emit(.failed)
        }
        q.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.isWanted, self.engine == nil, self.bringUp == turn else { return }
            self.bringUpEngine(since: began, isRetry: true)
        }
    }
    private static let patience = 8.0

    func stop() {
        q.async {
            self.isWanted = false
            self.observers.forEach(NotificationCenter.default.removeObserver)
            self.observers = []
            self.bringUp += 1
            self.stopEngine()
        }
    }

    private func startEngine() -> Bool {
        let e = AVAudioEngine(), p = AVAudioPlayerNode(), c = AVAudioPlayerNode(), input = e.inputNode
        let mayRecord = AVAudioApplication.shared.recordPermission == .granted
        if mayRecord { do { try input.setVoiceProcessingEnabled(true) } catch { Log.call.error("voice processing: \(error.localizedDescription, privacy: .public)") } }
        let t = AVAudioUnitTimePitch()
        t.bypass = true
        e.attach(p)
        e.attach(t)
        e.attach(c)
        e.connect(c, to: e.mainMixerNode, format: Self.playFormat)
        e.connect(p, to: t, format: Self.playFormat)
        e.connect(t, to: e.mainMixerNode, format: Self.playFormat)
        // Without permission the app still says so aloud.
        if mayRecord, !tapMicrophone(of: e) {
            let s = AVAudioSession.sharedInstance()
            Log.call.error("no microphone format yet: session \(s.sampleRate) Hz, \(s.inputNumberOfChannels) in, input available \(s.isInputAvailable), \(s.category.rawValue, privacy: .public) \(Self.routeName(), privacy: .public)")
            return false
        }
        e.prepare()
        do { try e.start() } catch {
            Log.call.error("engine start: \(error.localizedDescription, privacy: .public)")
            e.inputNode.removeTap(onBus: 0)
            return false
        }
        p.installTap(onBus: 0, bufferSize: 2400, format: nil) { [weak self] buffer, _ in
            let level = Self.loudness(of: buffer)
            self?.onQueue { if $0.speech != nil, !$0.isOnHold { $0.emit(.voice(level)) } }
        }
        p.play()
        engine = e
        player = p
        chime = c
        pace = t
        lastRoute = Self.routeName()
        observers.append(NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: e, queue: nil) { [weak self] _ in
            self?.onQueue { $0.configurationChanged() }
        })
        Log.call.notice("sound is up: \(input.outputFormat(forBus: 0).description, privacy: .public) \(self.lastRoute, privacy: .public)")
        return true
    }

    private static func loudness(of b: AVAudioPCMBuffer) -> Float {
        guard let p = b.floatChannelData?[0], b.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<Int(b.frameLength) { sum += p[i] * p[i] }
        // A voice lies between -45 dB and -15 dB.
        return min(1, max(0, (10 * log10(sum / Float(b.frameLength) + 1e-9) + 45) / 30))
    }

    private func tapMicrophone(of e: AVAudioEngine) -> Bool {
        let input = e.inputNode, format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, let mic = MicConverter(from: format) else { return false }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            let samples = mic.convert(buffer)
            self?.onQueue { $0.heard(samples) }
        }
        micFormat = format
        return true
    }

    /// The sound of thinking goes on until the first piece of the next text is there; it can take a second to arrive.
    private func dropSpeech(keepsChime: Bool = false) {
        if !keepsChime { chime?.stop() }
        speech?.cancel()
        speech = nil
        recorder = nil
        isOverSpeech = false
        isOnHold = false
    }

    private func stopEngine() {
        dropSpeech()
        engine?.inputNode.removeTap(onBus: 0)
        player?.removeTap(onBus: 0)
        player?.stop()
        chime?.stop()
        engine?.stop()
        micFormat = nil
        engine = nil
        player = nil
        chime = nil
        pace = nil
    }

    private static func routeName() -> String {
        let r = AVAudioSession.sharedInstance().currentRoute
        return routeName((r.inputs + r.outputs).map { ($0.portType, $0.uid) })
    }
    /// Changes with the device that carries the sound. The phone's own receiver and speaker count as one.
    static func routeName(_ ports: [(type: AVAudioSession.Port, uid: String)]) -> String {
        ports.map { [.builtInReceiver, .builtInSpeaker].contains($0.type) ? "phone" : $0.uid }.joined(separator: ",")
    }

    /// Voice processing and the speaker button cause this too, often several times in a row. Look once it is quiet.
    private func configurationChanged() {
        guard isWanted, engine != nil, !isSettling else { return }
        isSettling = true
        q.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            self.isSettling = false
            self.settle()
        }
    }

    private func settle() {
        guard isWanted, let e = engine else { return }
        emitRoute()
        let route = Self.routeName(), format = e.inputNode.outputFormat(forBus: 0)
        let isSame = route == lastRoute && (micFormat == nil || format == micFormat)
        Log.call.notice("sound changed: running \(e.isRunning), same \(isSame), \(format.description, privacy: .public) \(route, privacy: .public)")
        lastRoute = route
        if e.isRunning, isSame { return }
        // The engine stops for every change. Starting the same one again keeps voice processing as it is, so no new change follows.
        if micFormat != nil {
            e.inputNode.removeTap(onBus: 0)
            micFormat = nil
            guard tapMicrophone(of: e) else { return rebuild() }
        }
        if !e.isRunning {
            e.prepare()
            do { try e.start() } catch {
                Log.call.error("engine restart: \(error.localizedDescription, privacy: .public)")
                return rebuild()
            }
            dropSpeech()
            player?.play()
            emit(.resumed)
        }
    }

    private func rebuild() {
        stopEngine()
        bringUpEngine(isRetry: true)
    }

    private func observeSession() {
        let center = NotificationCenter.default, session = AVAudioSession.sharedInstance()
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: nil) { [weak self] n in
            let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let began = raw.flatMap(AVAudioSession.InterruptionType.init) == .began
            self?.onQueue { me in
                guard me.isWanted else { return }
                if began { me.stopEngine(); me.emit(.interrupted) } else { me.rebuild() }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: nil) { [weak self] _ in
            self?.onQueue { $0.emitRoute() }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: nil) { [weak self] _ in
            self?.onQueue { me in
                guard me.isWanted else { return }
                Self.setCategory()
                me.rebuild()
            }
        })
    }

    // MARK: Speaking

    func speak(id: Int, _ text: String, from feed: SpeechFeed?, hears: Bool) {
        q.async {
            self.dropSpeech(keepsChime: true)
            guard self.player != nil else { return }
            self.speechText = text
            self.begin(feed.flatMap { FeedRenderer(id: id, feed: $0) } ?? SpeechRenderer(id: id, format: Self.playFormat, text: text))
            if hears { self.listenOverSpeech() }
        }
    }

    private func begin(_ s: any SpeechSource) {
        let speed = s is FeedRenderer ? Float(Voices.speed()) : 1
        pace?.rate = speed
        pace?.bypass = speed == 1
        player?.stop()
        player?.play()
        speech = s
        s.start { [weak self] output in self?.onQueue { $0.rendered(output, by: s) } }
        watch(s, seen: 0)
    }

    private func listenOverSpeech() {
        guard micFormat != nil else { return }
        recorder = UtteranceRecorder(.overSpeech)
        isOverSpeech = true
    }

    func resumeSpeech(hears: Bool) {
        q.async {
            self.chime?.stop()
            guard let s = self.speech, self.isOnHold else { return }
            self.isOnHold = false
            self.recorder = nil
            self.isOverSpeech = false
            if s.isOver { return self.finished(s) }
            self.player?.play()
            if hears { self.listenOverSpeech() }
        }
    }

    /// The Mac's sound stopped or never came: the phone reads the text itself, from the beginning.
    private func replace(_ s: any SpeechSource) {
        Log.call.error("no sound from the Mac")
        s.cancel()
        let own = SpeechRenderer(id: s.id, format: Self.playFormat, text: speechText)
        begin(own)
        if isOnHold { player?.pause() }
    }

    private func rendered(_ output: SpeechOutput, by s: any SpeechSource) {
        guard speech === s, let player else { return }
        s.outputs += 1
        if !isOnHold, !output.isBroken { chime?.stop() }
        switch output {
        case .audio(let b): player.scheduleBuffer(b.buffer)
        case .broken: replace(s)
        case .end:
            guard !s.hasEnded else { return }
            s.hasEnded = true
            let tail = Self.tone(frequency: 0, seconds: 0.12, volume: 0)
            player.scheduleBuffer(tail, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                self?.onQueue { $0.finished(s) }
            }
        }
    }

    private func finished(_ s: any SpeechSource) {
        // A player that is stopped from outside reports its text as played. The text is then said again.
        guard speech === s, engine?.isRunning == true else { return }
        if isOnHold { return s.isOver = true }
        dropSpeech()
        emit(.speechFinished(id: s.id))
    }

    /// A voice that is broken or still downloading never calls back; the call must go on.
    private func watch(_ s: any SpeechSource, seen: Int) {
        q.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.speech === s, !s.hasEnded else { return }
            if s.outputs == seen, s is FeedRenderer {
                self.replace(s)
            } else if s.outputs == seen {
                Log.call.error("the voice stopped rendering")
                self.rendered(.end, by: s)
            } else {
                self.watch(s, seen: s.outputs)
            }
        }
    }

    func stopSpeech() {
        q.async {
            self.dropSpeech()
            self.player?.stop()
            self.player?.play()
        }
    }

    // MARK: Thinking

    func think() { loop(Self.thinking) }
    func ringBack() { loop(Self.ringing) }

    private func loop(_ sound: @autoclosure @escaping @Sendable () -> AVAudioPCMBuffer) {
        q.async {
            guard let chime = self.chime, self.engine?.isRunning == true else { return }
            chime.stop()
            chime.scheduleBuffer(sound(), at: nil, options: .loops)
            chime.play()
        }
    }

    func stopThinking() { q.async { self.chime?.stop() } }

    /// Two soft notes that swell and fade, then a rest.
    private nonisolated(unsafe) static let thinking: AVAudioPCMBuffer = {
        let rate = playFormat.sampleRate, n = Int(rate * 1.7)
        let b = AVAudioPCMBuffer(pcmFormat: playFormat, frameCapacity: AVAudioFrameCount(n))!
        b.frameLength = AVAudioFrameCount(n)
        for i in 0..<n {
            var v = 0.0
            for (start, pitch) in [(0.0, 440.0), (0.24, 587.33)] {
                let t = Double(i) / rate - start
                guard t > 0 else { continue }
                // Nothing left at the end of the loop, so it does not click.
                let shape = min(1, t / 0.05) * exp(-t * 5.5) * min(1, (Double(n - i) / rate) / 0.1)
                v += shape * (sin(2 * .pi * pitch * t) + 0.25 * sin(4 * .pi * pitch * t))
            }
            b.floatChannelData![0][i] = Float(v * 0.055)
        }
        return b
    }()

    /// As in every Turkish network: 425 Hz, one second on and four off.
    private nonisolated(unsafe) static let ringing: AVAudioPCMBuffer = {
        let rate = playFormat.sampleRate, n = Int(rate * 5)
        let b = AVAudioPCMBuffer(pcmFormat: playFormat, frameCapacity: AVAudioFrameCount(n))!
        b.frameLength = AVAudioFrameCount(n)
        for i in 0..<n {
            let t = Double(i) / rate
            b.floatChannelData![0][i] = t < 1 ? Float(0.05 * min(1, t / 0.02, (1 - t) / 0.02) * sin(2 * .pi * 425 * t)) : 0
        }
        return b
    }()

    // MARK: Listening

    func listen(noSpeechSeconds: Double) {
        q.async {
            guard AVAudioApplication.shared.recordPermission == .granted else { return self.emit(.microphoneDenied) }
            // The permission came after the sound had started without a microphone. `.resumed` asks to listen again.
            if self.engine != nil, self.micFormat == nil { return self.rebuild() }
            self.listenId += 1
            let id = self.listenId
            self.player?.scheduleBuffer(Self.tone(frequency: 880, seconds: 0.09, volume: 0.12))
            // Start after the tone, so that it is not taken for an answer.
            self.q.asyncAfter(deadline: .now() + 0.2) {
                guard self.listenId == id, self.engine != nil, self.speech == nil else { return }
                self.recorder = UtteranceRecorder(.init(noSpeech: noSpeechSeconds))
            }
        }
    }

    func stopListening() {
        q.async { self.listenId += 1; self.recorder = nil }
    }

    func lastWords(_ done: @escaping @Sendable (Data?, _ durationMs: Int) -> Void) {
        q.async {
            guard !self.isOverSpeech || self.isOnHold, case .utterance(let d, let ms)? = self.recorder?.stop() else { return done(nil, 0) }
            self.recorder = nil
            done(d, ms)
        }
    }

    func setMuted(_ muted: Bool) { q.async { self.isMuted = muted } }

    private func heard(_ samples: [Int16]) {
        guard recorder != nil, !samples.isEmpty else { return }
        if isMuted { return }
        if isOverSpeech, !isOnHold { return heardOverSpeech(samples) }
        if lastLevelAt.timeIntervalSinceNow < -0.05 {
            lastLevelAt = Date()
            // -55 dB is a quiet room, -15 dB a close voice.
            emit(.level(Float(min(1, max(0, (UtteranceRecorder.level(samples[...]) + 55) / 40)))))
        }
        guard let out = recorder?.add(samples) else { return }
        if out != .speechStarted {
            recorder = nil
            isOverSpeech = false
        }
        emit(out)
    }

    private func heardOverSpeech(_ samples: [Int16]) {
        switch recorder?.add(samples) {
        case nil: break
        case .speechStarted:
            guard let speech else { return }
            isOnHold = true
            player?.pause()
            emit(.cutIn(id: speech.id))
        // Steady noise.
        default: recorder = UtteranceRecorder(.overSpeech)
        }
    }

    private func emit(_ o: UtteranceRecorder.Output) {
        switch o {
        case .speechStarted: emit(AudioEvent.speechStarted)
        case .utterance(let d, let ms): emit(AudioEvent.utterance(d, durationMs: ms))
        case .silence: emit(AudioEvent.silence)
        }
    }

    private static func tone(frequency: Double, seconds: Double, volume: Float) -> AVAudioPCMBuffer {
        let n = Int(playFormat.sampleRate * seconds)
        let b = AVAudioPCMBuffer(pcmFormat: playFormat, frameCapacity: AVAudioFrameCount(n))!
        b.frameLength = AVAudioFrameCount(n)
        for i in 0..<n {
            let fade = Float(min(1, Double(min(i, n - i)) / (Double(n) * 0.25)))
            b.floatChannelData![0][i] = volume * fade * Float(sin(2 * .pi * frequency * Double(i) / playFormat.sampleRate))
        }
        return b
    }
}

enum SpeechOutput: Sendable {
    /// A buffer that nobody else touches after it was made.
    struct Box: @unchecked Sendable { let buffer: AVAudioPCMBuffer }
    case audio(Box), end
    /// No more sound will come, though the text is not over.
    case broken

    var isBroken: Bool { if case .broken = self { true } else { false } }
}

/// Turns one text into buffers for the engine.
protocol SpeechSource: AnyObject, Sendable {
    var id: Int { get }
    // Used by the owner on its queue.
    var outputs: Int { get set }
    var hasEnded: Bool { get set }
    /// Played to the end while the user began to talk.
    var isOver: Bool { get set }
    func start(_ output: @escaping @Sendable (SpeechOutput) -> Void)
    func cancel()
}

/// The sound of one text as it arrives from the Mac. Can be played again, for example after the sound was interrupted.
final class SpeechFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var parts: [CallSpeech] = []
    private var listener: (id: ObjectIdentifier, take: (CallSpeech) -> Void)?

    init() {}
    /// Sound that is here already.
    init(whole audio: Data) { parts = [CallSpeech(callId: "", turn: 0, audio: audio, isLast: true)] }

    func add(_ s: CallSpeech) {
        lock.lock(); defer { lock.unlock() }
        parts.append(s)
        listener?.take(s)
    }

    /// Everything so far and everything to come, in order. `take` must return at once.
    func listen(_ owner: AnyObject, _ take: @escaping (CallSpeech) -> Void) {
        lock.lock(); defer { lock.unlock() }
        parts.forEach(take)
        listener = (ObjectIdentifier(owner), take)
    }
    func leave(_ owner: AnyObject) {
        lock.lock(); defer { lock.unlock() }
        if listener?.id == ObjectIdentifier(owner) { listener = nil }
    }
}

final class FeedRenderer: SpeechSource, @unchecked Sendable {
    let id: Int
    var outputs = 0
    var hasEnded = false
    var isOver = false
    private let feed: SpeechFeed
    private let decoder: VoiceDecoder
    private let q = DispatchQueue(label: "era.feed")

    init?(id: Int, feed: SpeechFeed) {
        guard let d = VoiceDecoder() else { return nil }
        self.id = id; self.feed = feed; decoder = d
    }

    func start(_ output: @escaping @Sendable (SpeechOutput) -> Void) {
        feed.listen(self) { [weak self] s in
            self?.q.async { [weak self] in
                guard let self else { return }
                if s.isBroken == true { return output(.broken) }
                if !s.audio.isEmpty {
                    guard let b = self.decoder.decode(s.audio) else { return output(.broken) }
                    output(.audio(.init(buffer: b)))
                }
                if s.isLast { output(.end) }
            }
        }
    }

    func cancel() { feed.leave(self) }
}

/// Renders one text with the system synthesizer.
final class SpeechRenderer: NSObject, SpeechSource, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    let id: Int
    // Used by the owner on its queue.
    var outputs = 0
    var hasEnded = false
    /// Played to the end while the user began to talk.
    var isOver = false

    private let format: AVAudioFormat
    private let synthesizer = AVSpeechSynthesizer()
    private var converter: AVAudioConverter?
    private let text: String
    private var output: @Sendable (SpeechOutput) -> Void = { _ in }

    init(id: Int, format: AVAudioFormat, text: String) { self.id = id; self.format = format; self.text = text }

    func start(_ output: @escaping @Sendable (SpeechOutput) -> Void) {
        self.output = output
        synthesizer.delegate = self
        synthesizer.write(Voices.utterance(text)) { [weak self] buffer in
            // An empty buffer is not the end: a long text has one about every 15 seconds.
            guard let self, let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else { return }
            if let b = self.convert(pcm) { output(.audio(.init(buffer: b))) }
        }
    }

    /// Comes after the last buffer.
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { output(.end) }

    func cancel() { synthesizer.stopSpeaking(at: .immediate) }

    /// Called one buffer at a time by the synthesizer.
    private func convert(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if converter?.inputFormat != b.format { converter = AVAudioConverter(from: b.format, to: format) }
        return converter.flatMap { AudioConversion.run($0, b) }
    }
}

/// Microphone buffers to 16 kHz mono samples.
final class MicConverter: @unchecked Sendable {
    private let mono: AVAudioFormat
    private let converter: AVAudioConverter

    init?(from f: AVAudioFormat) {
        guard f.commonFormat == .pcmFormatFloat32,
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: f.sampleRate, channels: 1, interleaved: false),
              let out = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(Wav.rate), channels: 1, interleaved: true),
              let c = AVAudioConverter(from: mono, to: out) else { return nil }
        self.mono = mono
        converter = c
    }

    /// Voice processing may deliver several channels; the first one holds the cleaned voice.
    func convert(_ b: AVAudioPCMBuffer) -> [Int16] {
        guard let source = b.floatChannelData, let one = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: b.frameLength) else { return [] }
        one.frameLength = b.frameLength
        let step = b.format.isInterleaved ? Int(b.format.channelCount) : 1
        for i in 0..<Int(b.frameLength) { one.floatChannelData![0][i] = source[0][i * step] }
        guard let out = AudioConversion.run(converter, one), let p = out.int16ChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: p[0], count: Int(out.frameLength)))
    }
}

enum AudioConversion {
    /// Feeds one buffer and keeps the converter's state for the next one.
    static func run(_ c: AVAudioConverter, _ input: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let capacity = AVAudioFrameCount(Double(input.frameLength) * c.outputFormat.sampleRate / c.inputFormat.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: c.outputFormat, frameCapacity: capacity) else { return nil }
        nonisolated(unsafe) var next: AVAudioPCMBuffer? = input
        var error: NSError?
        c.convert(to: out, error: &error) { _, status in
            defer { next = nil }
            status.pointee = next == nil ? .noDataNow : .haveData
            return next
        }
        return error == nil && out.frameLength > 0 ? out : nil
    }
}
