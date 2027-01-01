import AVFoundation
import EraCore
import Observation

/// Records one voice message at a time.
@MainActor @Observable
final class VoiceRecorder: NSObject {
    enum Phase: Equatable {
        case idle
        /// The microphone is being opened.
        case starting
        case recording
        /// Cut off by a call or by the longest time; what was said is still there.
        case stopped
    }
    struct Recording: Sendable, Equatable {
        var data: Data
        var note: VoiceNote
    }
    enum Problem: Error { case noPermission, failed }

    private(set) var phase = Phase.idle
    /// Whose recording it is. It is shown only there.
    private(set) var chat: String?
    /// Loudness from 0 to 1, one value every `step` seconds, the newest at the end.
    private(set) var levels: [Float] = []
    private(set) var seconds = 0.0
    /// There is enough to send.
    private(set) var isLongEnough = false
    static let step = 0.08
    /// Shorter is a slip of the finger.
    static let shortest = 0.6

    @ObservationIgnored private var recorder: AVAudioRecorder?
    /// What `SoundSession` calls this recording.
    @ObservationIgnored private var use: Int?
    #if DEBUG
    @ObservationIgnored private var shown: URL?
    #endif
    @ObservationIgnored private var meter: Task<Void, Never>?
    @ObservationIgnored private var observer: NSObjectProtocol?
    /// Counts what the user did, because the question for the permission may stay open for a while.
    @ObservationIgnored private var attempt = 0
    /// Replaced in tests, where nobody answers the question of iOS.
    @ObservationIgnored var mayRecord: @MainActor () async -> Bool = {
        // Asking takes a moment also when the answer is known.
        if AVAudioApplication.shared.recordPermission == .granted { return true }
        return await AVAudioApplication.requestRecordPermission()
    }

    /// Holds what was said until now, for `VoicePlayer`. A new one for every recording.
    var file: URL? {
        guard phase == .stopped else { return nil }
        #if DEBUG
        if let shown { return shown }
        #endif
        return recorder?.url
    }

    /// A recording that waits in another chat is dropped. Nothing begins when the user let go, left the app or began anew before the permission was there.
    func start(for chat: String) async throws(Problem) {
        guard phase == .idle || self.chat != chat else { return }
        attempt += 1
        let mine = attempt
        guard await mayRecord() else { throw .noPermission }
        guard mine == attempt else { return }
        drop()
        phase = .starting
        self.chat = chat
        let url = URL.temporaryDirectory.appending(path: "voice-\(UUID().uuidString).m4a")
        let use: Int
        do { use = try await SoundSession.activated(.playAndRecord, [.defaultToSpeaker, .allowBluetoothHFP], for: self) } catch {
            guard mine == attempt else { return }
            reset()
            throw .failed
        }
        let r = await Self.opened(url, for: self)?.recorder
        // The finger was lifted meanwhile.
        guard mine == attempt else {
            if let r { Self.discard(r) }
            return SoundSession.release(by: self, use)
        }
        guard let r else {
            Log.app.error("voice message: the recorder did not start")
            reset()
            throw .failed
        }
        recorder = r
        self.use = use
        phase = .recording
        observer = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            // The end of an earlier one says nothing about this recording.
            guard SoundSession.isBeginning(n) else { return }
            MainActor.assumeIsolated { self?.interrupt() }
        }
        meter = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.step))
                self?.measure()
            }
        }
        // Something took the microphone before anybody listened for it.
        if !r.isRecording { interrupt() }
    }

    private struct Handed: @unchecked Sendable { let recorder: AVAudioRecorder }
    /// The microphone opens and closes here, one after the other. Both take a moment, in which the screen must not stand still.
    private nonisolated static let queue = DispatchQueue(label: "voice message", qos: .userInitiated)

    private nonisolated static func opened(_ url: URL, for delegate: any AVAudioRecorderDelegate & Sendable) async -> Handed? {
        await withCheckedContinuation { done in
            queue.async {
                let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000]
                let r = try? AVAudioRecorder(url: url, settings: settings)
                r?.delegate = delegate
                r?.isMeteringEnabled = true
                guard let r, r.record(forDuration: Double(VoiceNote.maxDurationMs) / 1000) else {
                    r?.deleteRecording()
                    return done.resume(returning: nil)
                }
                done.resume(returning: Handed(recorder: r))
            }
        }
    }

    private nonisolated static func discard(_ r: AVAudioRecorder) {
        let r = Handed(recorder: r)
        queue.async {
            r.recorder.stop()
            r.recorder.deleteRecording()
        }
    }

    /// What it holds, and nothing stays behind.
    private nonisolated static func closed(_ r: AVAudioRecorder, atLeast seconds: Double) async -> (data: Data, seconds: Double)? {
        let r = Handed(recorder: r)
        return await withCheckedContinuation { done in
            queue.async {
                let length = max(seconds, r.recorder.currentTime)
                r.recorder.stop()
                let data = try? Data(contentsOf: r.recorder.url)
                r.recorder.deleteRecording()
                done.resume(returning: data.map { ($0, length) })
            }
        }
    }

    private func measure() {
        guard phase == .recording, let recorder, recorder.isRecording else { return }
        recorder.updateMeters()
        // -50 dB is a quiet room, -8 dB a close voice.
        levels.append(min(1, max(0, (recorder.averagePower(forChannel: 0) + 50) / 42)))
        seconds = recorder.currentTime
        if seconds >= Self.shortest, !isLongEnough { isLongEnough = true }
    }

    /// Keeps what was said, for example when the phone rings.
    func interrupt() {
        attempt += 1
        if phase == .starting { reset() }
        guard phase == .recording else { return }
        recorder?.stop()
        stopped()
    }

    /// Other sound may go on while the user thinks about sending it.
    private func stopped() {
        phase = .stopped
        SoundSession.release(by: self)
    }

    /// Nil when it was too short to be meant. It is over at once and the next one can begin, only what was said takes a moment to come.
    func finish() -> Task<Recording?, Never> {
        attempt += 1
        guard let recorder else {
            drop()
            return Task { nil }
        }
        let seconds = seconds, levels = Self.summary(levels), use = use
        clear()
        return Task {
            let made = await Self.closed(recorder, atLeast: seconds)
            // Not before: closing the sound under it would cut it off.
            SoundSession.release(by: self, use)
            guard let made, made.seconds >= Self.shortest else { return nil }
            return Recording(data: made.data, note: VoiceNote(durationMs: min(Int(made.seconds * 1000), VoiceNote.maxDurationMs), levels: levels))
        }
    }

    func cancel() {
        attempt += 1
        drop()
    }

    private func drop() {
        guard phase != .idle else { return }
        if let recorder { Self.discard(recorder) }
        reset()
    }

    private func reset() {
        clear()
        SoundSession.release(by: self)
    }

    private func clear() {
        meter?.cancel()
        meter = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        recorder = nil
        phase = .idle
        chat = nil
        levels = []
        seconds = 0
        isLongEnough = false
        #if DEBUG
        shown = nil
        #endif
    }

    /// At most 48 bars, each the loudest of its part.
    nonisolated static func summary(_ levels: [Float], bars: Int = 48) -> [Int] {
        levels.loudest(min(bars, levels.count)).map { Int(($0 * 100).rounded()) }
    }
}

extension Array where Element: Comparable {
    /// Exactly `count` values, each the loudest of its part. With fewer values than that, some stand there twice.
    func loudest(_ count: Int) -> [Element] {
        isEmpty ? [] : (0..<count).compactMap { i in
            let from = i * self.count / count
            return self[from..<Swift.max(from + 1, (i + 1) * self.count / count)].max()
        }
    }
}

#if DEBUG
extension VoiceRecorder {
    func show(_ phase: Phase, in chat: String, levels: [Float], seconds: Double, file: URL? = nil) {
        (self.phase, self.chat, self.levels, self.seconds, shown) = (phase, chat, levels, seconds, file)
        isLongEnough = true
    }
}
#endif

extension VoiceRecorder: AVAudioRecorderDelegate {
    /// Also after `stop`, when there is nothing left to do or the next one is being recorded.
    nonisolated func audioRecorderDidFinishRecording(_ r: AVAudioRecorder, successfully: Bool) {
        let done = ObjectIdentifier(r)
        onMain { [self] in if phase == .recording, let recorder, ObjectIdentifier(recorder) == done { stopped() } }
    }
}

extension VoiceRecorder: SoundUser {
    func giveWay() { interrupt() }
}

/// Plays one voice message or sound at a time, for the whole app.
@MainActor @Observable
final class VoicePlayer: NSObject {
    private(set) var playing: String?
    private(set) var isPaused = false
    private(set) var isLoading = false
    /// Its sound could not be loaded.
    private(set) var failed: String?
    /// The name of the file, when it is a sound that Claude sent and not a voice message.
    @ObservationIgnored private var title: String?
    /// One for all voice messages, kept after a restart.
    private var voiceRate = rates.first { $0 == UserDefaults.standard.float(forKey: rateKey) } ?? 1 { didSet { UserDefaults.standard.set(voiceRate, forKey: Self.rateKey) } }
    /// Of the sounds that Claude sent: a speed chosen for speech would spoil music.
    private var fileRates: [String: Float] = [:]
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// Where each one was left.
    private var places: [String: Double] = [:]
    static let rates: [Float] = [1, 1.5, 2]
    /// Calls have a speed of their own, `Voices.rateKey`.
    static let rateKey = "voiceMessage.rate"

    /// Does nothing during a call, whose sound it would take away. A tap while it is loading takes the first one back.
    func toggle(_ id: String, title: String? = nil, load: @escaping @Sendable () async throws -> Data) {
        guard !SoundSession.isInCall() else { return }
        if playing == id, player != nil { return isPaused ? goOn() : pause() }
        let isTakenBack = playing == id
        stop()
        if isTakenBack { return }
        playing = id
        self.title = title
        isLoading = true
        failed = nil
        loading = Task {
            do {
                let data = try await load()
                guard !Task.isCancelled else { return }
                isLoading = false
                let p = try AVAudioPlayer(data: data)
                p.delegate = self
                p.enableRate = true
                if let at = places[id], at < p.duration - 0.3 { p.currentTime = at }
                player = p
                await play(p)
            } catch {
                guard !Task.isCancelled else { return }
                isLoading = false
                playing = nil
                failed = id
            }
        }
    }

    private func play(_ p: AVAudioPlayer) async {
        guard !Task.isCancelled else { return }
        let isOpen = (try? await SoundSession.activated(.playback, for: self)) != nil
        // Another tap came first.
        guard !Task.isCancelled else { return }
        // A call came while it was loading.
        guard isOpen else { return stop() }
        guard let playing else { return }
        p.rate = rate(playing, isFile: title != nil)
        isPaused = !p.play()
        showOnLockScreen()
        guard observers.isEmpty else { return }
        func pause(on name: Notification.Name, when isMeant: @escaping @Sendable (Notification) -> Bool) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                if isMeant(n) { MainActor.assumeIsolated { self?.pause() } }
            })
        }
        pause(on: AVAudioSession.interruptionNotification, when: SoundSession.isBeginning)
        // Nobody wants to go on aloud when the headphones are taken off.
        pause(on: AVAudioSession.routeChangeNotification) {
            ($0.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init) == .oldDeviceUnavailable
        }
    }

    /// Music that played before goes on.
    private func pause() {
        guard let player, !isPaused else { return }
        loading?.cancel()
        player.pause()
        isPaused = true
        SoundSession.release(by: self)
        showOnLockScreen()
    }

    /// The phone was locked or another app opened. A song or a long recording goes on, everything else ends.
    func leftScreen() {
        if title == nil || isPaused || isLoading { stop() }
    }

    private func showOnLockScreen() {
        guard let title, let player, let id = playing else { return NowPlaying.clear() }
        NowPlaying.show(.init(title: title, seconds: player.duration, at: player.currentTime, rate: isPaused ? 0 : player.rate), .init(
            play: { [weak self] in self?.goOn() },
            pause: { [weak self] in self?.pause() },
            seek: { [weak self] at in if let self, let player = self.player, playing == id { seek(id, to: at / max(player.duration, 0.1), of: player.duration) } }))
    }

    private func goOn() {
        guard let player, isPaused, !SoundSession.isInCall() else { return }
        // The button answers at once; the sound takes a moment.
        isPaused = false
        loading = Task { await play(player) }
    }

    func isPlaying(_ id: String) -> Bool { playing == id && !isPaused && !isLoading }

    /// Seconds from the beginning.
    func position(_ id: String) -> Double {
        // Read first, so that a view follows `seek` while nothing plays.
        let place = places[id] ?? 0
        return playing == id ? player?.currentTime ?? place : place
    }

    /// `fraction` of the whole length, also before it is played.
    func seek(_ id: String, to fraction: Double, of seconds: Double) {
        let at = min(max(fraction, 0), 1) * seconds
        // At its very end the player would begin anew without a word.
        if playing == id, let player { player.currentTime = min(at, player.duration - 0.05) }
        places[id] = at
        if playing == id { showOnLockScreen() }
    }

    func rate(_ id: String, isFile: Bool) -> Float { isFile ? fileRates[id] ?? 1 : voiceRate }

    func nextRate(_ id: String, isFile: Bool) {
        let next = Self.rates[((Self.rates.firstIndex(of: rate(id, isFile: isFile)) ?? 0) + 1) % Self.rates.count]
        if isFile { fileRates[id] = next } else { voiceRate = next }
        guard let player, player.isPlaying, let playing else { return }
        player.rate = rate(playing, isFile: title != nil)
        showOnLockScreen()
    }

    func stop() {
        loading?.cancel()
        isLoading = false
        if let playing, let player { places[playing] = player.currentTime }
        player?.stop()
        if player != nil { SoundSession.release(by: self) }
        player = nil
        playing = nil
        title = nil
        isPaused = false
        NowPlaying.clear()
    }
}

extension VoicePlayer: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully: Bool) {
        let done = ObjectIdentifier(p)
        onMain { [self] in
            guard let player, ObjectIdentifier(player) == done, let id = playing else { return }
            stop()
            places[id] = nil
        }
    }
}

extension VoicePlayer: SoundUser {
    func giveWay() { stop() }
}

/// Plays or records outside of calls.
@MainActor
protocol SoundUser: AnyObject {
    /// Something else needs the sound now.
    func giveWay()
}

/// Lends the sound to one user at a time and gives it back to whatever played before. Never during a call, whose sound belongs to CallKit.
@MainActor
enum SoundSession {
    struct Taken: Error {}
    static var isInCall: () -> Bool = { false }
    private static var uses = 0
    /// One after the other, or a recording that begins at once would lose what the end of the last one sets. Away from the screen, because each takes a moment.
    private nonisolated static let queue = DispatchQueue(label: "sound session", qos: .userInitiated)
    private(set) static weak var user: (any SoundUser)?

    /// Opening the sound takes a moment, in which the screen must not stand still. Returns what `release` can be told about this use.
    static func activated(_ category: AVAudioSession.Category, _ options: AVAudioSession.CategoryOptions = [], for new: any SoundUser) async throws -> Int {
        try take(for: new)
        let use = uses
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            queue.async { done.resume(with: Result { try open(category, options) }) }
        }
        // A call or another message may have come first.
        guard !isInCall(), user === new else {
            // Given back before it was open.
            if !isInCall(), user == nil { await close() }
            throw Taken()
        }
        return use
    }

    private static func take(for new: any SoundUser) throws {
        guard !isInCall() else { throw Taken() }
        if let user, user !== new { user.giveWay() }
        user = new
        uses += 1
    }

    private nonisolated static func open(_ category: AVAudioSession.Category, _ options: AVAudioSession.CategoryOptions) throws {
        let s = AVAudioSession.sharedInstance()
        try s.setCategory(category, mode: .default, options: options)
        // Otherwise the phone stays still when a recording is locked.
        try? s.setAllowHapticsAndSystemSoundsDuringRecording(category == .playAndRecord)
        try s.setActive(true)
    }

    /// `use` when it is only about that one, and a later one goes on.
    static func release(by old: any SoundUser, _ use: Int? = nil) {
        // Somebody else has it by now. When nobody has, the microphone may have opened only after it was given back, and is closed once more.
        guard use == nil || use == uses, user === old || (user == nil && use != nil) else { return }
        let mine = uses
        Task {
            // Often the next message is played or recorded at once.
            try? await Task.sleep(for: .milliseconds(400))
            guard uses == mine, !isInCall() else { return }
            user = nil
            await close()
        }
    }

    private static func close() async {
        await withCheckedContinuation { done in
            queue.async {
                try? AVAudioSession.sharedInstance().setAllowHapticsAndSystemSoundsDuringRecording(false)
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                done.resume()
            }
        }
    }

    nonisolated static func isBeginning(_ n: Notification) -> Bool {
        (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init) == .began
    }
}
