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
        /// Voiced time needed to count as speech, so that a cough or a tap is not sent. "Evet" has about 0.25 s.
        var minimumSpeech = 0.16
        var maximum = 60.0
        var noSpeech = 12.0
        /// Decibels above the room noise.
        var startMargin = 10.0
        var stopMargin = 6.0
        /// Quieter than this is never speech.
        var absoluteFloor = -52.0

        /// While the phone itself is talking: a little of its own voice is left in the microphone, and there is no time limit.
        /// "Evet" and "Dur" have 0.32 s of voice, a knock on the table less than 0.2 s.
        static let overSpeech = Config(attention: 0.18, minimumSpeech: 0.3, noSpeech: .infinity, startMargin: 14, absoluteFloor: -42)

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

    let config: Config
    private(set) var time = 0.0
    private(set) var noise: Double
    private(set) var isInSpeech = false
    private var speechStart = 0.0
    private var lastVoice = 0.0
    private var voiced = 0.0
    /// Running mean and variance of the level, over about half a second.
    private var mean = 0.0
    private var variance = 0.0
    private var hasSyllables = false
    private var isDone = false
    private(set) var isPaused = false
    /// Voiced time since the pause.
    private var again = 0.0
    private var patience: Double
    private var isAttentive = false
    private var loudest = -90.0
    private var floor: Double
    /// How often it was no speech after all.
    private var alarms = 0

    init(_ config: Config = Config()) {
        self.config = config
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
        let isVoice = level > max(noise + margin, floor)
        trackNoise(level, duration, isVoice: isVoice)
        // After one cough somebody may still speak quietly. A second alarm is most likely the phone's own voice, which comes again with every loud syllable.
        floor = max(config.absoluteFloor, floor - (alarms < 2 ? 16 : 2) * duration)

        var result: Result?
        if isVoice {
            if !isInSpeech { isInSpeech = true; speechStart = time - duration; voiced = 0; hasSyllables = false; loudest = level }
            let had = hasSpeech
            voiced += duration
            loudest = max(loudest, level)
            if variance >= 6 { hasSyllables = true }
            if isPaused {
                // A click or a breath is not going on.
                again += duration
                if again >= Self.goingOn { isPaused = false; lastVoice = time; patience = config.trailingSilence; result = .resumed }
            } else {
                lastVoice = time
            }
            if !had, hasSpeech {
                isAttentive = false
                result = .speechStarted
            } else if !isAttentive, !had, hasSyllables, let a = config.attention, voiced >= a - Self.epsilon {
                isAttentive = true
                result = .attention
            }
        } else if isInSpeech {
            again = 0
            if hasSpeech {
                if quiet >= patience - Self.epsilon { return finish() }
                if let p = config.pause, !isPaused, quiet >= p - Self.epsilon { isPaused = true; result = .paused }
            } else if quiet >= 0.35 - Self.epsilon {
                isInSpeech = false
                if isAttentive {
                    isAttentive = false
                    result = .calm
                    alarms += 1
                    floor = max(floor, min(loudest + 1, -30))
                }
            }
        }
        if time - began >= config.maximum, isInSpeech || config.noSpeech.isFinite { return hasSpeech ? finish() : quit() }
        if !isInSpeech, time >= config.noSpeech { return quit() }
        return result
    }

    /// The Mac has understood what was said before this pause.
    mutating func hint(isComplete: Bool) -> Result? {
        guard isPaused, !isDone else { return nil }
        // The interpreter is hardly ever ready earlier, so this costs nobody time.
        patience = isComplete ? 0.5 : 1.5
        return again == 0 && quiet >= patience - Self.epsilon ? finish() : nil
    }

    /// What was said until now is the answer.
    mutating func stop() -> Result { hasSpeech ? finish() : quit() }

    /// Where the recording begins: a little before the first voice.
    var start: Double { max(0, speechStart - 0.35) }
    /// Silence since the last voice.
    var quiet: Double { time - lastVoice }
    /// Somebody may be speaking, but not for long enough yet.
    var isUndecided: Bool { isInSpeech && !hasSpeech }
    private static let goingOn = 0.06 - epsilon
    /// Many small steps do not add up exactly.
    private static let epsilon = 1e-6

    /// Where the longest recording is counted from.
    private var began: Double { config.noSpeech.isFinite ? 0 : speechStart }
    private var hasSpeech: Bool { isInSpeech && voiced >= config.minimumSpeech - Self.epsilon && hasSyllables }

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
        for s in samples { put(s) }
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
    private var endpointer: Endpointer
    private(set) var take: LiveTake?
    private static let frame = Wav.rate / 50

    init(_ config: Endpointer.Config = .init(), take: LiveTake? = nil) {
        endpointer = Endpointer(take == nil ? config : config.live)
        self.take = take
    }

    mutating func add(_ new: [Int16]) -> [Output] {
        samples.append(contentsOf: new)
        var out: [Output] = []
        while samples.count - used >= Self.frame {
            let level = Self.level(samples[used..<used + Self.frame])
            used += Self.frame
            switch endpointer.add(level: level, duration: 0.02) {
            case .attention: out.append(.attention)
            case .calm: out.append(.calm)
            case .speechStarted:
                out.append(.speechStarted)
                take?.begin(at: Int(endpointer.start * Double(Wav.rate)) / Self.frame * Self.frame)
                send(&out)
            case .paused: send(&out, isPause: true)
            case .resumed: send(&out)
            case nil: if let take, take.hasBegun, !endpointer.isPaused, used - take.sent >= LiveTake.length { send(&out) }
            case let r?: return out + [output(r)]
            }
        }
        return out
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

    var isUndecided: Bool { endpointer.isUndecided }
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
