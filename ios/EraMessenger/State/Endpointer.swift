import Foundation

/// Decides from the loudness of short audio frames when an answer begins and ends.
struct Endpointer: Sendable {
    struct Config: Sendable {
        var trailingSilence = 0.9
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
        static let overSpeech = Config(minimumSpeech: 0.2, noSpeech: .infinity, startMargin: 14, absoluteFloor: -42)
    }
    enum Result: Equatable, Sendable {
        case speechStarted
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

    init(_ config: Config = Config()) {
        self.config = config
        noise = -60
    }

    static func decibels(rms: Double) -> Double { max(-90, 20 * log10(max(rms, 1e-6))) }

    mutating func add(level: Double, duration: Double) -> Result? {
        guard !isDone else { return nil }
        // The first frame sets the noise level, but never so high that a prompt answer looks like noise.
        if time == 0 { noise = min(level, -45); mean = level }
        time += duration

        let margin = isInSpeech ? config.stopMargin : config.startMargin
        let isVoice = level > max(noise + margin, config.absoluteFloor)
        trackNoise(level, duration, isVoice: isVoice)

        var result: Result?
        if isVoice {
            if !isInSpeech { isInSpeech = true; speechStart = time - duration; voiced = 0; hasSyllables = false }
            let had = hasSpeech
            voiced += duration
            lastVoice = time
            if variance >= 6 { hasSyllables = true }
            if !had, hasSpeech { result = .speechStarted }
        } else if isInSpeech {
            let enough = hasSpeech
            if time - lastVoice >= (enough ? config.trailingSilence : 0.35) {
                if enough { return finish() }
                isInSpeech = false
            }
        }
        if time - began >= config.maximum, isInSpeech || config.noSpeech.isFinite { return hasSpeech ? finish() : quit() }
        if !isInSpeech, time >= config.noSpeech { return quit() }
        return result
    }

    /// The user pressed "Bitti".
    mutating func stop() -> Result { hasSpeech ? finish() : quit() }

    /// Where the longest recording is counted from.
    private var began: Double { config.noSpeech.isFinite ? 0 : speechStart }
    private var hasSpeech: Bool { isInSpeech && voiced >= config.minimumSpeech && hasSyllables }

    private mutating func finish() -> Result {
        isDone = true
        return .finished(from: max(0, speechStart - 0.35), to: min(time, lastVoice + 0.3, began + config.maximum))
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

/// Collects one answer: microphone samples in, a trimmed WAV out.
struct UtteranceRecorder: Sendable {
    enum Output: Equatable, Sendable { case speechStarted, utterance(Data, durationMs: Int), silence }

    private var samples: [Int16] = []
    private var used = 0
    private var endpointer: Endpointer
    private static let frame = Wav.rate / 50

    init(_ config: Endpointer.Config = .init()) { endpointer = Endpointer(config) }

    mutating func add(_ new: [Int16]) -> Output? {
        samples.append(contentsOf: new)
        var started = false
        while samples.count - used >= Self.frame {
            let level = Self.level(samples[used..<used + Self.frame])
            used += Self.frame
            switch endpointer.add(level: level, duration: 0.02) {
            case .speechStarted: started = true
            case nil: break
            case let r?: return output(r)
            }
        }
        return started ? .speechStarted : nil
    }

    mutating func stop() -> Output { output(endpointer.stop()) }

    static func level(_ s: ArraySlice<Int16>) -> Double {
        guard !s.isEmpty else { return -90 }
        let sum = s.reduce(0.0) { $0 + Double($1) * Double($1) }
        return Endpointer.decibels(rms: (sum / Double(s.count)).squareRoot() / 32768)
    }

    private func output(_ r: Endpointer.Result) -> Output {
        guard case .finished(let from, let to) = r else { return .silence }
        let a = min(samples.count, Int(from * Double(Wav.rate))), b = min(samples.count, Int(to * Double(Wav.rate)))
        return .utterance(Wav.encode(samples[a..<b]), durationMs: (b - a) * 1000 / Wav.rate)
    }
}
