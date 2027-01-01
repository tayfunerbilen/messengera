import EraCore
import Foundation

/// Decides from the loudness of short audio frames when an answer begins and ends.
struct Endpointer: Sendable {
    struct Config: Sendable {
        /// Silence after the last voice that ends the answer.
        var trailingSilence = 0.9
        /// Silence after which the user may be done. Nil: nobody wants to know.
        var pause: Double?
        /// Voiced time after which it may be speech.
        var attention: Double?
        /// Loudness alone is not enough, a `SpeechDetector` must have heard a voice as well.
        var needsDetector = false
        /// So long after the last sound it may still turn out to have been a voice.
        var doubt = 0.35
        /// As loud as this is only somebody who speaks into the phone.
        var close = -90.0
        /// Voiced time needed to count as speech, so that a cough or a tap is not sent. "Evet" has about 0.25 s.
        var minimumSpeech = 0.16
        /// Whoever has much to tell is not interrupted. Only a noise that never ends must not go on forever.
        var maximum = 1800.0
        var noSpeech = 12.0
        /// Decibels above the room noise.
        var startMargin = 10.0
        var stopMargin = 6.0
        /// Quieter than this is never speech.
        var absoluteFloor = -52.0

        /// While the phone itself is talking: a little of its own voice is left in the microphone, and there is no time limit.
        /// "Evet" and "Dur" have 0.32 s of voice, a knock on the table less than 0.2 s.
        static let overSpeech = Config(attention: 0.18, minimumSpeech: 0.3, noSpeech: .infinity, startMargin: 14, absoluteFloor: -42)

        /// The same with a `SpeechDetector`: a door or a cough changes nothing at all, however loud it is, not even for a moment.
        /// As it knows a voice, less of it is enough. The phone's own is a voice too: a quiet one has to go on after the phone has lowered its own.
        static let overSpeechDetected = Config(attention: 0.1, needsDetector: true, close: -33, minimumSpeech: 0.2, noSpeech: .infinity, startMargin: 14, absoluteFloor: -42)

        /// An answer with a `SpeechDetector`: nothing but a voice begins it. A short word is over before the detector has judged it.
        static func detected(noSpeech: Double) -> Config { Config(needsDetector: true, doubt: 0.6, noSpeech: noSpeech) }

        /// The Mac listens along and says whether the words sound finished.
        var live: Config {
            var c = self
            // As long as it says nothing it still writes down the words, and could not answer yet.
            c.trailingSilence = 1.2
            // Between two words. What is worked out for nothing costs the Mac a moment, and every answer comes earlier.
            c.pause = 0.15
            return c
        }
    }
    enum Result: Equatable, Sendable {
        /// Perhaps somebody speaks. `speechStarted` or `calm` follows.
        case attention, calm
        case speechStarted
        /// The user may be done, or goes on after all.
        case paused, resumed
        /// The answer is complete. Seconds from the start of listening.
        case finished(from: Double, to: Double)
        case silence
    }

    private(set) var config: Config
    private(set) var time = 0.0
    private(set) var noise: Double
    private(set) var nearness: Nearness
    private(set) var isInSpeech = false
    private var speechStart = 0.0
    private var lastVoice = 0.0
    private var voiced = 0.0
    /// Running mean and variance of the level, over about half a second.
    private var mean = 0.0
    private var variance = 0.0
    private var hasSyllables = false
    /// The detector heard a voice in this sound, and until when.
    private var isDetected = false
    private var lastDetected = 0.0
    /// When something was as loud as the user, and since when.
    private var lastNear = 0.0, nearSince = 0.0
    private var hasStarted = false
    private var isDone = false
    private(set) var isPaused = false
    /// Voiced time since the pause.
    private var again = 0.0
    private var patience: Double
    private var isAttentive = false
    /// Voiced time since then, and how much of all was close.
    private var insisting = 0.0, near = 0.0
    private var loudest = -90.0
    private var floor: Double
    /// How often it was no speech after all.
    private var alarms = 0

    init(_ config: Config = Config(), nearness: Nearness = Nearness()) {
        self.config = config
        self.nearness = nearness
        noise = -60
        patience = config.trailingSilence
        floor = config.absoluteFloor
    }

    static func decibels(rms: Double) -> Double { max(-90, 20 * log10(max(rms, 1e-6))) }

    mutating func add(level: Double, duration: Double) -> Result? {
        guard !isDone else { return nil }
        // The first frame sets the noise level, but never so high that a prompt answer looks like noise.
        if time == 0 { noise = min(level, -45); mean = level }
        time += duration

        let margin = isInSpeech ? config.stopMargin : config.startMargin
        // However loud the room is: as loud as the user is always enough.
        let isVoice = level > max(min(noise + margin, (nearness.voice ?? 0) - nearness.reach), floor) && isUser(level)
        trackNoise(level, duration, isVoice: isVoice)
        if hasStarted, isVoice { nearness.hear(user: level, for: duration) }
        // After one cough somebody may still speak quietly. A second alarm is most likely the phone's own voice, which comes again with every loud syllable.
        floor = max(config.absoluteFloor, floor - (alarms < 2 ? 16 : 2) * duration)

        var result: Result?
        if isVoice {
            if !isInSpeech { isInSpeech = true; speechStart = time - duration; voiced = 0; hasSyllables = false; isDetected = false; hasStarted = false; near = 0; loudest = level }
            voiced += duration
            if isAttentive, level >= nearness.beginning { insisting += duration }
            if level >= max(config.close, nearness.beginning) {
                if near == 0 || time - lastNear > 0.6 { near = 0; nearSince = time }
                near += duration
                lastNear = time
            }
            loudest = max(loudest, level)
            if variance >= 6 { hasSyllables = true }
            if isPaused {
                // A click or a breath is not going on.
                again += duration
                if again >= Self.goingOn { isPaused = false; lastVoice = time; result = .resumed }
            } else {
                lastVoice = time
            }
            if !isAttentive, !hasSpeech, hasSyllables, level >= nearness.beginning, isDetected || !config.needsDetector, let a = config.attention, voiced >= a - Self.epsilon {
                isAttentive = true
                insisting = 0
                result = .attention
            }
        } else if isInSpeech {
            again = 0
            if hasSpeech {
                if !isPaused { patience = config.trailingSilence + unhurried.unknown + masked }
                if quiet >= patience - Self.epsilon { return finish() }
                if let p = config.pause, hasStarted, !isPaused, quiet >= p - Self.epsilon { isPaused = true; result = .paused }
            } else if quiet >= config.doubt - Self.epsilon {
                isInSpeech = false
                if isAttentive {
                    isAttentive = false
                    result = .calm
                    alarms += 1
                    floor = max(floor, min(loudest + 1, -30))
                }
            }
        }
        // Not only on a voiced frame: the detector may speak up right after a short word.
        if hasSpeech, !hasStarted {
            hasStarted = true
            isAttentive = false
            lastDetected = time
            lastNear = time
            // Steps or music may have gone on for long before somebody spoke.
            if config.needsDetector { speechStart = max(speechStart, time - 1.2) }
            // And a television may talk until the moment they begin.
            if nearness.isNoisy { speechStart = max(speechStart, min(nearSince, time) - 0.1) }
            result = .speechStarted
        }
        if time - began >= config.maximum, isInSpeech || config.noSpeech.isFinite { return hasSpeech ? finish() : quit() }
        if !isInSpeech, time >= config.noSpeech { return quit() }
        return result
    }

    /// The detector heard a voice in the time before `end`, in seconds from the start of listening. It says so a little later.
    mutating func detected(until end: Double) {
        // Mostly about what was before this sound.
        guard isInSpeech, end >= speechStart + 0.1 else { return }
        isDetected = true
        lastDetected = max(lastDetected, end)
    }

    /// After the beginning of an answer: whether this is still the one who began it.
    private mutating func isUser(_ level: Double) -> Bool {
        guard hasStarted else { return true }
        if nearness.isUser(level) { lastNear = time }
        // Traffic and music can be as loud as they are. The detector looks at half a second at a time and is a little late.
        return time - lastNear < Nearness.breath && (!config.needsDetector || time - lastDetected < 1.5)
    }

    /// The detector is gone. What was heard until now stays: somebody may be in the middle of a sentence.
    mutating func goOnWithoutDetector() {
        config.needsDetector = false
        guard config.attention != nil else { return }
        config.attention = Config.overSpeech.attention
        config.minimumSpeech = Config.overSpeech.minimumSpeech
    }

    /// The Mac has understood what was said before this pause.
    mutating func hint(isComplete: Bool) -> Result? {
        guard isPaused, !isDone else { return nil }
        // The interpreter is hardly ever ready earlier, so this costs nobody time.
        patience = (isComplete ? 0.5 + unhurried.complete : 1.5 + unhurried.open) + masked
        return again == 0 && quiet >= patience - Self.epsilon ? finish() : nil
    }

    /// Seconds from the first voice to the last.
    var spoken: Double { hasStarted ? lastVoice - speechStart : 0 }
    /// "Evet" is answered at once. Whoever has been telling something for a while stops to think, and more silence than that is needed before it is their end.
    private var unhurried: (complete: Double, open: Double, unknown: Double) {
        spoken < 6 ? (0, 0.7, 0) : spoken < 15 ? (0.7, 1.2, 1) : spoken < 45 ? (1.2, 2, 1.8) : (2, 3.5, 3)
    }

    /// The quiet end of a word is lost in the noise, so the rest after it seems longer than it is.
    private var masked: Double { nearness.isNoisy ? 0.4 : 0 }

    /// What was said until now is the answer.
    mutating func stop() -> Result { hasSpeech ? finish() : quit() }

    /// Where the recording begins: a little before the first voice.
    var start: Double { max(0, speechStart - 0.35) }
    /// Silence since the last voice.
    var quiet: Double { time - lastVoice }
    /// Somebody may be speaking, but not for long enough yet.
    var isUndecided: Bool { isInSpeech && !hasStarted }
    private static let goingOn = 0.06 - epsilon
    /// Many small steps do not add up exactly.
    private static let epsilon = 1e-6

    /// Where the longest recording is counted from.
    private var began: Double { config.noSpeech.isFinite ? 0 : speechStart }
    private var hasSpeech: Bool {
        guard isInSpeech, !hasStarted else { return isInSpeech }
        guard voiced >= config.minimumSpeech - Self.epsilon, hasSyllables else { return false }
        return near >= Self.enough && (isDetected || !config.needsDetector) || isDetected && insisting >= Self.insistence
    }
    /// The voice of the phone is lower after 0.06 s, and what is left of it needs up to 0.1 s to the microphone.
    private static let insistence = 0.18 - epsilon
    /// More than a click that falls together with the phone's own voice.
    private static let enough = 0.12 - epsilon

    private mutating func finish() -> Result {
        isDone = true
        return .finished(from: start, to: min(time, lastVoice + 0.3, began + config.maximum))
    }
    private mutating func quit() -> Result { isDone = true; return .silence }

    /// Follows quiet frames quickly and louder ones slowly. A loud but steady sound is a fan or a street, not a voice:
    /// speech jumps by many decibels between syllables.
    private mutating func trackNoise(_ level: Double, _ dt: Double, isVoice: Bool) {
        let k = min(1, dt * 2)
        variance += ((level - mean) * (level - mean) - variance) * k
        mean += (level - mean) * k
        if level < noise {
            noise += (level - noise) * min(1, dt * 8)
        } else if isVoice {
            noise += min(level - noise, (variance < 6 ? 20 : 1.2) * dt)
        } else {
            noise += (level - noise) * min(1, dt * 1.5)
        }
        noise = max(noise, -75)
    }
}

/// 16 kHz mono 16-bit PCM, the only format the Mac accepts.
enum Wav {
    static let rate = 16_000

    static func encode(_ samples: ArraySlice<Int16>, rate: Int = rate) -> Data {
        let bytes = samples.count * 2
        var d = Data(capacity: 44 + bytes)
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: "RIFF".utf8); put(UInt32(36 + bytes)); d.append(contentsOf: "WAVEfmt ".utf8)
        put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
        d.append(contentsOf: "data".utf8); put(UInt32(bytes))
        // Minutes of sound, one number at a time, would keep the sound waiting.
        Array(samples).withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }
}

/// Collects one answer: microphone samples in, a trimmed WAV out, and on the way there the pieces for a Mac that listens along.
struct UtteranceRecorder {
    enum Output: Equatable, Sendable {
        case attention, calm, speechStarted
        case piece(CallVoice)
        /// `last` ends the take that went out as pieces.
        case utterance(Data, durationMs: Int, last: CallVoice?)
        case silence
    }

    private var samples: [Int16] = []
    private var used = 0
    /// Where the last words before this pause ended.
    private var rest: Int?
    private var endpointer: Endpointer
    private(set) var take: LiveTake?
    private static let frame = Wav.rate / 50

    init(_ config: Endpointer.Config = .init(), take: LiveTake? = nil, nearness: Nearness = Nearness()) {
        endpointer = Endpointer(take == nil ? config : config.live, nearness: nearness)
        self.take = take
    }

    /// The microphone was switched off while somebody spoke: for the rest this is the silence after it, and no change of the room.
    mutating func addSilence(_ count: Int) -> [Output] { add([Int16](repeating: 0, count: count), isSilence: true) }

    mutating func add(_ new: [Int16], isSilence: Bool = false) -> [Output] {
        samples.append(contentsOf: new)
        var out: [Output] = []
        while samples.count - used >= Self.frame {
            let level = isSilence ? endpointer.noise : Self.level(samples[used..<used + Self.frame])
            used += Self.frame
            switch endpointer.add(level: level, duration: 0.02) {
            case .attention: out.append(.attention)
            case .calm: out.append(.calm)
            case .speechStarted:
                out.append(.speechStarted)
                take?.begin(at: Int(endpointer.start * Double(Wav.rate)) / Self.frame * Self.frame)
                send(&out)
            case .paused:
                rest = used
                send(&out, isPause: true)
            case .resumed:
                hush(until: used - Wav.rate / 5)
                send(&out)
            case nil: if let take, take.hasBegun, !endpointer.isPaused, used - take.sent >= LiveTake.length { send(&out) }
            case let r?: return out + [output(r)]
            }
        }
        return out
    }

    /// What others say while the user thinks is not for the Mac. Quieter, not gone: silence without any sound makes recognisers invent words.
    private mutating func hush(until end: Int) {
        defer { rest = nil }
        guard endpointer.nearness.isNoisy, let rest else { return }
        let from = rest + Wav.rate / 5, fade = Wav.rate / 50
        guard end - from > 2 * fade else { return }
        for i in from..<end {
            let edge = min(1, Double(min(i - from, end - i)) / Double(fade))
            samples[i] = Int16(Double(samples[i]) * (1 - 0.94 * edge))
        }
    }

    private mutating func send(_ out: inout [Output], isPause: Bool = false) {
        guard let p = take?.piece(samples[..<used], isPause: isPause) else { return }
        // Without a working encoder the answer goes out as a whole.
        if p.seq == 0, p.audio.isEmpty { take = nil } else { out.append(.piece(p)) }
    }

    /// Whether the words before the newest pause sound finished.
    mutating func hint(_ h: CallHint) -> Output? {
        guard let isComplete = h.isComplete, let take, take.isAbout(h) else { return nil }
        return endpointer.hint(isComplete: isComplete).map { output($0) }
    }

    mutating func stop() -> Output { output(endpointer.stop()) }
    /// Nobody wants the recording any more. Returns what the Mac must be told.
    mutating func cancel() -> CallVoice? { take?.cancel() }

    /// What is known now about the loudness of the user.
    var nearness: Nearness { endpointer.nearness }
    var isUndecided: Bool { endpointer.isUndecided }
    /// Somebody speaks, or has just stopped.
    var isInSpeech: Bool { endpointer.isInSpeech }
    var needsDetector: Bool { endpointer.config.needsDetector }
    /// A voice was heard until `end`, a sample of this recording.
    mutating func detected(until end: Int) { endpointer.detected(until: Double(end) / Double(Wav.rate)) }
    mutating func goOnWithoutDetector() { endpointer.goOnWithoutDetector() }
    var spoken: Double { endpointer.spoken }
    /// Seconds since the last voice.
    var quiet: Double { endpointer.quiet + Double(samples.count - used) / Double(Wav.rate) }

    static func level(_ s: ArraySlice<Int16>) -> Double {
        guard !s.isEmpty else { return -90 }
        let sum = s.reduce(0.0) { $0 + Double($1) * Double($1) }
        return Endpointer.decibels(rms: (sum / Double(s.count)).squareRoot() / 32768)
    }

    private mutating func output(_ r: Endpointer.Result) -> Output {
        guard case .finished(let from, let to) = r else { return .silence }
        let a = min(samples.count, Int(from * Double(Wav.rate))), b = min(samples.count, Int(to * Double(Wav.rate)))
        return .utterance(Wav.encode(samples[a..<b]), durationMs: (b - a) * 1000 / Wav.rate, last: take?.finish(samples[..<used], isPaused: endpointer.isPaused))
    }
}
