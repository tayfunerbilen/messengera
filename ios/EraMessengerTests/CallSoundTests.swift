import AVFoundation
import EraCore
import Foundation
import Testing
@testable import EraMessenger

/// A call in a time of its own: microphone in, loudspeaker out, and the Mac at the other end, all through the real classes.
final class TestCall {
    /// Reads a text with a tone, so that nothing depends on the voices of the system.
    final class Tone: SpeechSource, @unchecked Sendable {
        let text: String
        init(_ text: String) { self.text = text }
        func start(_ output: @escaping @Sendable (SpeechOutput) -> Void) {
            output(.audio(.init(buffer: TestCall.buffer((0..<text.count * 1600).map { 0.2 * Float(sin(Double($0) * 0.1)) }))))
            output(.end)
        }
        func cancel() {}
    }

    static let turn = CallTurn(callId: "c", turn: 1)
    private(set) var now = 0.0
    private(set) var events: [(at: Double, event: AudioEvent)] = []
    private(set) var said: [String] = []
    private(set) var out: [Float] = []
    var sound: CallSound!
    /// What the microphone hears, at 16 kHz from the beginning on. Nothing afterwards but the room.
    var mic: [Int16] = []
    /// How much of the loudspeaker is left in the microphone.
    var leak: Float = 0
    /// Blocks of 20 ms until it gets there.
    var delay = 0
    var isMuted = false { didSet { if isMuted { sound.mute() } } }
    /// What the Mac says to a pause, and how many seconds later.
    var hint: (CallVoice) -> (isComplete: Bool, after: Double)? = { _ in nil }
    private var plans: [(at: Double, what: () -> Void)] = []
    private var speed = 1.0
    private let q = DispatchQueue(label: "test")

    private let detector: (any SpeechDetecting)?

    init(speed: Double = 1, detector: (any SpeechDetecting)? = nil) {
        self.detector = detector
        sound = CallSound(q, clock: { [unowned self] in now }, speed: { speed }, ownVoice: { [unowned self] in said.append($0); return Tone($0) }, detector: detector)
        sound.onSpeed = { [unowned self] in self.speed = $0 }
        sound.onEvent = { [unowned self] e in
            switch e {
            case .level, .voice: return
            case .piece(let p): if p.isPause, let h = hint(p) { at(now + h.after) { [unowned self] in sound.hint(CallHint(callId: p.callId, turn: p.turn, take: p.take, seq: p.seq, isComplete: h.isComplete)) } }
            default: break
            }
            events.append((now, e))
        }
    }

    func at(_ time: Double, _ what: @escaping () -> Void) { plans.append((time, what)) }

    func run(until end: Double) {
        while now < end - 1e-9 {
            now += 0.02
            plans.filter { $0.at <= now }.forEach { $0.what() }
            plans.removeAll { $0.at <= now }
            for _ in 0..<3 { q.sync {} }
            var block = [Float](repeating: 0, count: Int(480 * speed))
            block.withUnsafeMutableBufferPointer { sound.render($0) }
            out += block
            let i = Int((now * 16_000).rounded()) - 320
            if delay > 0 { let from = out.count - block.count * (delay + 1); block = from < 0 ? block.map { _ in 0 } : Array(out[from..<from + block.count]) }
            let heard = (0..<320).map { k -> Int16 in
                let own = Float(i + k < mic.count ? mic[i + k] : Int16.random(in: -30...30)) + block[k * block.count / 320] * leak * 32_768
                return Int16(max(-32_768, min(32_767, own)))
            }
            if isMuted { sound.hearNothing(heard.count) } else { sound.hear(heard) }
            // Not in the time of the call.
            (detector as? SpeechDetector)?.q.sync {}
            sound.tick()
        }
    }

    var pieces: [CallVoice] { events.compactMap { if case .piece(let p) = $0.event { p } else { nil } } }
    var utterance: (at: Double, wav: Data, ms: Int, last: CallVoice?)? {
        events.lazy.compactMap { if case .utterance(let d, let ms, let l) = $0.event { ($0.at, d, ms, l) } else { nil } }.first
    }
    var stats: [CallStats] { events.compactMap { if case .heard(let s) = $0.event { s } else { nil } } }
    func time(_ pick: (AudioEvent) -> Bool) -> Double? { events.first { pick($0.event) }?.at }
    var cutIn: Double? { time { if case .cutIn = $0 { true } else { false } } }
    var finished: Double? { time { if case .speechFinished = $0 { true } else { false } } }

    static func buffer(_ samples: [Float]) -> AVAudioPCMBuffer {
        let b = AVAudioPCMBuffer(pcmFormat: EngineCallAudio.playFormat, frameCapacity: AVAudioFrameCount(max(1, samples.count)))!
        b.frameLength = AVAudioFrameCount(samples.count)
        for (i, s) in samples.enumerated() { b.floatChannelData![0][i] = s }
        return b
    }
    static func room(_ seconds: Double, _ level: Int16 = 30) -> [Int16] { (0..<Int(seconds * 16_000)).map { _ in Int16.random(in: -level...level) } }

    /// A sentence in one of the voices of the Mac, as loud as one of the user, without the silence around it.
    static func sentence(_ text: String, _ voice: String = "male-01") throws -> [Int16] {
        let b = try #require(Voices.recording(text, voice: voice).flatMap { VoiceDecoder()?.decode($0) })
        let s = try #require(MicConverter(from: b.format)).convert(b)
        let isLoud = { (i: Int) in UtteranceRecorder.level(s[i..<min(i + 320, s.count)]) > -42 }
        let frames = stride(from: 0, to: s.count - 320, by: 320).filter(isLoud)
        return Array(s[try #require(frames.first)..<(try #require(frames.last) + 320)])
    }
    /// A sentence of the Mac in pieces of 0.2 s.
    static func sound(_ text: String, _ voice: String = "female-01") throws -> (pieces: [Data], samples: [Float]) {
        let b = try #require(Voices.recording(text, voice: voice).flatMap { VoiceDecoder()?.decode($0) })
        let s = Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength))), e = try #require(VoiceEncoder())
        let pieces = stride(from: 0, to: s.count, by: 4800).map { i in
            let part = s[i..<min(i + 4800, s.count)].map { Int16(max(-1, min(1, $0)) * 32_767) }
            return e.encode(part.withUnsafeBytes { Data($0) }, isLast: i + 4800 >= s.count)
        }
        return (pieces, s)
    }
    static let answer = "Mac'ten yanıt alamıyorum. Biraz daha bekliyorum.", question = "Merhaba, form hazır. Göndermeden önce onayını almak istedim."
}

/// What the Mac has of a take.
func whole(_ pieces: [CallVoice]) -> [Float] {
    let d = VoiceDecoder(rate: VoiceCodec.micRate)!
    return pieces.flatMap { p in d.decode(p.audio).map { Array(UnsafeBufferPointer(start: $0.floatChannelData![0], count: Int($0.frameLength))) } ?? [] }
}

/// What was heard, without silence at the ends.
func sounding(_ out: [Float]) -> ArraySlice<Float> {
    guard let a = out.firstIndex(where: { abs($0) > 0.002 }), let b = out.lastIndex(where: { abs($0) > 0.002 }) else { return [] }
    return out[a...b]
}

@Suite struct LiveListeningTests {
    func call(_ parts: [[Int16]], hint: @escaping (CallVoice) -> (isComplete: Bool, after: Double)? = { _ in nil }) -> TestCall {
        let c = TestCall()
        c.mic = TestCall.room(0.5) + parts.flatMap { $0 }
        c.hint = hint
        c.sound.listen(noSpeechSeconds: 12, live: TestCall.turn)
        // Half a sentence is waited for the longest, 2.2 s.
        c.run(until: Double(c.mic.count) / 16_000 + 3)
        return c
    }

    @Test func theMacGetsTheWholeAnswerWhileItIsSpoken() throws {
        let voice = try TestCall.sentence(TestCall.answer), c = call([voice]), end = 0.5 + Double(voice.count) / 16_000
        let u = try #require(c.utterance), last = try #require(u.last), p = c.pieces
        #expect(p.map(\.seq) == Array(0..<p.count) && last.seq == p.count && p.allSatisfy { $0.take == 1 && $0.turn == 1 && $0.interrupts == nil && !$0.isLast })
        #expect(p.last?.isPause == true && last.isLast && last.audio.isEmpty && last.isCancelled == nil && last.durationMs == p.last?.durationMs)
        // While the user speaks, not afterwards.
        let first = try #require(c.time { if case .piece = $0 { true } else { false } }), paused = try #require(c.time { if case .piece(let p) = $0 { p.isPause && p.seq + 1 == last.seq } else { false } })
        #expect(first < 1.0 && abs(paused - end - 0.15) < 0.08, "first \(first), pause \(paused), end \(end)")
        #expect(abs(u.at - end - 1.2) < 0.08, "ended \(u.at) for \(end)")
        for (a, b) in zip(p, p.dropFirst()) where !a.isPause && !b.isPause { #expect(b.durationMs - a.durationMs >= 200 && b.durationMs - a.durationMs < 700) }
        let heard = whole(p)
        #expect(abs(heard.count / 16 - last.durationMs) <= 60, "\(heard.count / 16) of \(last.durationMs) ms")
        // It keeps 0.15 s more of the silence.
        #expect(abs(u.ms - last.durationMs) < 180, "the recording for the old way is the same")
    }

    @Test func theMacSaysHowLongToWait() throws {
        let voice = try TestCall.sentence("Seni duyamadım, tekrar söyler misin?"), end = 0.5 + Double(voice.count) / 16_000
        func silence(_ hint: @escaping (CallVoice) -> (isComplete: Bool, after: Double)?) throws -> Double { try #require(call([voice], hint: hint).utterance).at - end }
        #expect(abs(try silence { _ in (true, 0.1) } - 0.5) < 0.08)
        #expect(abs(try silence { _ in (false, 0.1) } - 2.2) < 0.08)
        #expect(abs(try silence { _ in (true, 0.5) } - 0.66) < 0.08, "over already, so at once")
        #expect(abs(try silence { _ in nil } - 1.2) < 0.08)
    }

    @Test func hintsAboutSomethingElseDoNotCount() throws {
        let c = TestCall()
        c.mic = TestCall.room(0.5) + (try TestCall.sentence("Ses kesildi, tekrar söyler misin?"))
        let end = Double(c.mic.count) / 16_000
        c.sound.listen(noSpeechSeconds: 12, live: TestCall.turn)
        c.run(until: end + 0.3)
        let p = try #require(c.pieces.last)
        #expect(p.isPause)
        for h in [CallHint(callId: "c", turn: 1, take: 1, seq: p.seq - 1, isComplete: true), CallHint(callId: "c", turn: 1, take: 2, seq: p.seq, isComplete: true),
                  CallHint(callId: "c", turn: 2, take: 1, seq: p.seq, isComplete: true), CallHint(callId: "x", turn: 1, take: 1, seq: p.seq, isComplete: true)] { c.sound.hint(h) }
        c.run(until: end + 0.7)
        #expect(c.utterance == nil)
        // The Mac thinks again.
        c.sound.hint(CallHint(callId: "c", turn: 1, take: 1, seq: p.seq, isComplete: true))
        #expect(c.utterance != nil)
    }

    @Test func aThoughtInTheMiddleOfASentenceDoesNotEndIt() throws {
        let a = try TestCall.sentence("Ses kesildi, tekrar söyler misin?"), b = try TestCall.sentence("Mac'ten yanıt alamıyorum. Biraz daha bekliyorum.")
        for (gap, hint) in [(1.0, nil as Bool?), (1.3, false)] {
            let c = call([a, TestCall.room(gap), b]) { p in hint.map { ($0, 0.1) } }
            let u = try #require(c.utterance), spoken = (a.count + b.count) / 16 + Int(gap * 1000)
            #expect(abs(u.ms - spoken - 650) < 150, "\(u.ms) of \(spoken)")
            // No hole in what the Mac has, and the pause was marked.
            let first = try #require(c.pieces.first { $0.isPause })
            #expect(first.seq < c.pieces.count - 2 && abs(whole(c.pieces).count / 16 - u.last!.durationMs) <= 60)
            #expect(c.pieces.map(\.seq) == Array(0..<c.pieces.count))
        }
        // The Mac was sure that the sentence was over.
        #expect(try #require(call([a, TestCall.room(0.7), b]) { _ in (true, 0.05) }.utterance).ms < a.count / 16 + 800)
    }

    @Test func aHintIsVoidWhenTheUserHasGoneOn() throws {
        let a = try TestCall.sentence("Ses kesildi, tekrar söyler misin?"), b = try TestCall.sentence("Mac'ten yanıt alamıyorum. Biraz daha bekliyorum.")
        // Arrives while the second half is being said.
        var isFirst = true
        let c = call([a, TestCall.room(0.45), b]) { _ in defer { isFirst = false }; return isFirst ? (true, 0.5) : nil }
        #expect(try #require(c.utterance).ms > (a.count + b.count) / 16)
    }

    @Test func aClickIsNotGoingOn() throws {
        let a = try TestCall.sentence("Ses kesildi, tekrar söyler misin?"), end = 0.5 + Double(a.count) / 16_000
        let click = (0..<640).map { Int16(9000 * sin(Double($0) * 0.9)) }
        let c = call([a, TestCall.room(0.4), click])
        let u = try #require(c.utterance)
        #expect(abs(u.at - end - 1.2) < 0.08 && u.last?.audio.isEmpty == true && c.pieces.last?.isPause == true, "\(u.at - end)")
    }

    @Test func mutedInTheMiddleItGoesOnWithTheSameTake() throws {
        let c = TestCall()
        c.mic = TestCall.room(0.5) + (try TestCall.sentence(TestCall.answer))
        c.sound.listen(noSpeechSeconds: 12, live: TestCall.turn)
        c.run(until: 1.6)
        let before = c.pieces.count
        c.isMuted = true
        c.run(until: 1.9)
        #expect(before > 0 && c.utterance == nil)
        c.isMuted = false
        c.run(until: 6)
        #expect(c.pieces.map(\.seq) == Array(0..<c.pieces.count) && c.pieces.allSatisfy { $0.take == 1 } && c.utterance?.last?.seq == c.pieces.count)
    }

    /// Said, and muted at once against the noise around: the answer comes as after any other silence.
    @Test(arguments: [0.05, 0.4]) func whoeverMutesAfterwardsHasFinished(after: Double) throws {
        let c = TestCall(), voice = try TestCall.sentence(TestCall.answer), end = 0.5 + Double(voice.count) / 16_000
        c.mic = TestCall.room(0.5) + voice
        c.sound.listen(noSpeechSeconds: 12, live: TestCall.turn)
        c.at(end + after) { c.isMuted = true }
        c.run(until: end + 3)
        let u = try #require(c.utterance)
        #expect(abs(u.at - end - 1.2) < 0.15 && u.last?.isLast == true && u.last?.isCancelled != true, "\(u.at - end)")
        // And then nobody asks why they are silent.
        c.sound.listen(noSpeechSeconds: 2, live: TestCall.turn)
        c.run(until: end + 9)
        #expect(!c.events.contains { if case .silence = $0.event { true } else { false } })
    }

    /// Another voice in the room, quieter than the user: it begins no answer, and does not keep one open.
    @Test func aTelevisionIsNotTheUser() throws {
        let c = TestCall(detector: SpeechDetector()), voice = try TestCall.sentence(TestCall.answer), long = Double(voice.count) / 16_000
        let other = try TestCall.sentence(TestCall.question, "female-02").map { Int16(Double($0) * 0.25) }
        func mix(_ at: Double, _ s: [Int16]) { let i = Int(at * 16_000); for k in s.indices { c.mic[i + k] = Int16(clamping: Int(c.mic[i + k]) + Int(s[k])) } }
        // It talks all the time. First nobody listens, then twice somebody answers.
        c.mic = (0..<Int(40 * 16_000)).map { other[$0 % other.count] }
        let first = 5.0, second = first + long + 9
        mix(first, voice)
        mix(second, voice)
        c.at(2) { c.sound.listen(noSpeechSeconds: 30, live: TestCall.turn) }
        c.run(until: first + long + 5)
        let u = try #require(c.utterance)
        #expect(u.at > first + long && u.at < first + long + 3, "\(u.at - first - long)")
        #expect(abs(Double(u.ms) / 1000 - long) < 1.6, "nothing of the television: \(u.ms) for \(long)")
        c.sound.listen(noSpeechSeconds: 30, live: TestCall.turn)
        c.run(until: second)
        #expect(c.events.count { if case .speechStarted = $0.event { true } else { false } } == 1)
        c.run(until: second + long + 3)
        #expect(c.events.count { if case .utterance = $0.event { true } else { false } } == 2)
    }

    /// Nor does it stop Claude in the middle of a sentence.
    @Test func whoeverIsFarAwayDoesNotInterrupt() throws {
        let c = TestCall(detector: SpeechDetector()), voice = try TestCall.sentence(TestCall.answer), long = Double(voice.count) / 16_000
        let other = try TestCall.sentence(TestCall.question, "female-02").map { Int16(Double($0) * 0.22) }, s = try TestCall.sound(TestCall.question), feed = SpeechFeed()
        c.mic = TestCall.room(0.5) + voice + TestCall.room(1.5) + (0..<Int(12 * 16_000)).map { other[$0 % other.count] }
        c.sound.listen(noSpeechSeconds: 12, live: TestCall.turn)
        c.run(until: 0.5 + long + 4)
        #expect(c.utterance != nil)
        s.pieces.enumerated().forEach { feed.add(CallSpeech(callId: "c", turn: 2, audio: $1, isLast: $0 == s.pieces.count - 1)) }
        c.sound.speak(id: 2, TestCall.question, from: feed, hears: true, turn: CallTurn(callId: "c", turn: 2), live: CallTurn(callId: "c", turn: 2))
        c.run(until: 0.5 + long + 12)
        #expect(c.cutIn == nil && c.finished != nil)
    }

    /// Who speaks more quietly than before is asked once, and heard then.
    @Test func aQuieterAnswerIsHeardInAQuietRoom() throws {
        let c = TestCall(detector: SpeechDetector()), voice = try TestCall.sentence(TestCall.answer), long = Double(voice.count) / 16_000
        c.mic = TestCall.room(0.5) + voice + TestCall.room(3) + voice.map { Int16(Double($0) * 0.18) }
        c.sound.listen(noSpeechSeconds: 12, live: TestCall.turn)
        c.at(0.5 + long + 2.5) { c.sound.listen(noSpeechSeconds: 12, live: TestCall.turn) }
        c.run(until: 2 * long + 7)
        #expect(c.events.count { if case .utterance = $0.event { true } else { false } } == 2)
    }

    @Test func aRecordingNobodyWantsIsCancelledAndTheNextOneCountsOn() throws {
        let c = TestCall(), voice = try TestCall.sentence(TestCall.answer)
        c.mic = TestCall.room(0.5) + voice + TestCall.room(1) + voice
        c.sound.listen(noSpeechSeconds: 12, live: TestCall.turn)
        c.run(until: 0.3)
        c.sound.stopListening()
        #expect(c.pieces.isEmpty, "nothing was said, so there is nothing to cancel")
        c.sound.listen(noSpeechSeconds: 12, live: TestCall.turn)
        c.run(until: 1.6)
        c.sound.stopListening()
        let end = try #require(c.pieces.last)
        #expect(end.isLast && end.isCancelled == true && end.audio.isEmpty && end.take == 1 && end.seq == c.pieces.count - 1)
        c.sound.listen(noSpeechSeconds: 12, live: TestCall.turn)
        c.run(until: 2.2)
        #expect(c.pieces.last?.take == 2, "\(c.pieces.map { [$0.take, $0.seq] })")
        c.sound.interrupt()
        c.sound.listen(noSpeechSeconds: 12, live: CallTurn(callId: "c", turn: 2))
        c.run(until: 4.5)
        #expect(c.pieces.last?.take == 1 && c.pieces.last?.turn == 2)
    }

    /// The system takes the sound away for a while: the Mac is done with take 1 of this turn.
    @Test func afterABreakTheTakesCountOn() throws {
        let c = TestCall(), voice = try TestCall.sentence(TestCall.answer)
        c.mic = TestCall.room(0.5) + voice + TestCall.room(0.5) + voice
        c.sound.listen(noSpeechSeconds: 12, live: TestCall.turn)
        c.run(until: 1.6)
        c.sound.interrupt()
        c.sound.end()
        c.run(until: 0.9 + Double(voice.count) / 16_000)
        c.sound.listen(noSpeechSeconds: 12, live: TestCall.turn)
        c.run(until: 2 + Double(voice.count) / 16_000)
        #expect(c.pieces.first?.take == 1 && c.pieces.last?.take == 2, "\(c.pieces.map { [$0.take, $0.seq] })")
    }

    @Test func lastWords() throws {
        let c = TestCall()
        c.mic = TestCall.room(0.5) + (try TestCall.sentence(TestCall.answer))
        c.sound.listen(noSpeechSeconds: 12, live: TestCall.turn)
        c.run(until: 1.72)
        guard case .utterance(_, let ms, let last?)? = c.sound.lastWords() else { Issue.record("nothing \(c.pieces.map(\.durationMs)) \(c.events.last.debugDescription)"); return }
        #expect(last.isLast && last.isCancelled == nil && last.durationMs >= ms && last.durationMs > c.pieces.last!.durationMs && !last.audio.isEmpty)
        #expect(c.sound.lastWords() == nil)
        c.sound.listen(noSpeechSeconds: 12, live: TestCall.turn)
        #expect(c.sound.lastWords() == nil, "nothing was said")
    }

    @Test func withoutAMacThatListensItIsAsBefore() throws {
        let c = TestCall(), voice = try TestCall.sentence(TestCall.answer)
        c.mic = TestCall.room(0.5) + voice
        c.sound.listen(noSpeechSeconds: 12, live: nil)
        c.run(until: 6)
        let u = try #require(c.utterance)
        #expect(c.pieces.isEmpty && u.last == nil && abs(u.at - 0.5 - Double(voice.count) / 16_000 - 0.9) < 0.08)
    }

    @Test func noiseStartsNothing() throws {
        for noise in [TestCall.room(6, 1500), (0..<96_000).map { Int16(1200 * sin(Double($0) * 0.05)) }] {
            let c = TestCall()
            c.mic = noise
            c.sound.listen(noSpeechSeconds: 5, live: TestCall.turn)
            c.run(until: 6)
            #expect(c.pieces.isEmpty && c.time { if case .silence = $0 { true } else { false } } != nil)
        }
    }

    @Test(arguments: [200, 500, 900]) func anAnswerInNoiseEndsInTime(level: Int) throws {
        let voice = try TestCall.sentence(TestCall.answer), c = TestCall()
        c.mic = zip(TestCall.room(1.5) + voice + TestCall.room(3), TestCall.room(20, Int16(level))).map { $0 &+ $1 }
        c.sound.listen(noSpeechSeconds: 12, live: TestCall.turn)
        c.run(until: Double(c.mic.count) / 16_000)
        let end = 1.5 + Double(voice.count) / 16_000, u = try #require(c.utterance)
        #expect(u.at - end < 1.35 && u.at - end > 0.95 && c.pieces.first?.take == 1, "level \(level): \(u.at - end)")
    }
}

@Suite struct SpeakingTests {
    /// One text of the Mac whose pieces arrive at these times.
    func play(_ text: String = TestCall.question, speed: Double = 1, textEnd: (Int) -> Int? = { _ in nil }, until: Double = 12, _ arrival: (Int) -> Double?) throws -> (TestCall, [Float]) {
        let c = TestCall(speed: speed), s = try TestCall.sound(text), feed = SpeechFeed()
        for (i, p) in s.pieces.enumerated() {
            guard let t = arrival(i) else { continue }
            let piece = CallSpeech(callId: "c", turn: 1, audio: p, isLast: i == s.pieces.count - 1, textEnd: textEnd(i))
            c.at(t) { feed.add(piece) }
        }
        c.sound.speak(id: 1, text, from: feed, hears: false, turn: TestCall.turn, live: nil)
        c.run(until: until)
        return (c, s.samples)
    }
    func biggestStep(_ s: some Sequence<Float>) -> Float { zip(s, s.dropFirst()).map { abs($0 - $1) }.max() ?? 0 }

    @Test(arguments: [0.8, 1, 1.4]) func piecesThatComeInTimeAreOneSound(speed: Double) throws {
        // Every piece a little later than it would have to be without a reserve.
        let (c, all) = try play(speed: speed) { Double($0) * 0.2 / speed + ($0 % 3 == 2 ? 0.15 : 0) }
        let s = try #require(c.stats.first)
        #expect(s.gaps == 0 && s.gapMs == 0 && s.turn == 1 && s.waitMs == nil && c.said.isEmpty)
        #expect(abs(sounding(c.out).count - sounding(all).count) < 1200, "\(sounding(c.out).count) of \(sounding(all).count), \(s)")
        let took = try #require(c.finished), length = Double(all.count) / 24_000 / speed
        #expect(took > length && took < length + 0.7, "\(took) for \(length)")
    }

    @Test(arguments: [1, 1.4]) func aLatePieceIsOneCalmRest(speed: Double) throws {
        let (c, all) = try play(speed: speed) { $0 < 5 ? Double($0) * 0.1 : 2.2 + Double($0) * 0.1 }
        let s = try #require(c.stats.first)
        #expect(s.gaps == 1 && s.gapMs > 700 && s.gapMs < 2400 && c.said.isEmpty, "\(s)")
        // Nothing is lost and nothing comes twice.
        #expect(abs(sounding(c.out).count - sounding(all).count - Int(Double(s.gapMs) * 24 * speed)) < 1500)
        #expect(biggestStep(c.out) < biggestStep(all) * 1.3 + 0.02, "no click at the edges")
    }

    @Test func aMissingEndMarkIsNoGap() throws {
        let c = TestCall(), s = try TestCall.sound(TestCall.question), feed = SpeechFeed()
        for p in s.pieces { feed.add(CallSpeech(callId: "c", turn: 1, audio: p)) }
        c.at(6) { feed.add(CallSpeech(callId: "c", turn: 1, audio: Data(), isLast: true)) }
        c.sound.speak(id: 1, TestCall.question, from: feed, hears: false, turn: TestCall.turn, live: nil)
        c.run(until: 7)
        #expect(c.stats.first?.gaps == 0 && c.finished.map { $0 < 6.4 } == true)
    }

    @Test func thePhoneSaysOnlyTheRest() throws {
        let first = "Merhaba, form hazır.".count
        // The first sentence is there, and a little of the second.
        let (c, _) = try play(textEnd: { $0 == 6 ? first : nil }) { $0 < 9 ? Double($0) * 0.05 : nil }
        #expect(c.said == ["Göndermeden önce onayını almak istedim."])
        let s = try #require(c.stats.first)
        #expect(c.finished != nil && s.gaps == 1 && s.gapMs > 3500, "\(s)")
    }

    @Test func aBrokenSoundGoesOnWithoutAWait() throws {
        let c = TestCall(), s = try TestCall.sound(TestCall.question), feed = SpeechFeed()
        for (i, p) in s.pieces.prefix(9).enumerated() { feed.add(CallSpeech(callId: "c", turn: 1, audio: p, textEnd: i == 6 ? "Merhaba, form hazır.".count : nil)) }
        c.at(0.8) { feed.add(CallSpeech(callId: "c", turn: 1, audio: Data(), isLast: true, isBroken: true)) }
        c.sound.speak(id: 1, TestCall.question, from: feed, hears: false, turn: TestCall.turn, live: nil)
        c.run(until: 8)
        #expect(c.said == ["Göndermeden önce onayını almak istedim."] && c.stats.first?.gapMs == 0)
        // 1.4 s of the Mac, then the phone.
        let took = try #require(c.finished)
        #expect(took < 1.4 + 39 * 0.0667 + 0.6, "\(took)")
    }

    /// Half a sentence that nobody says again could be the one that is being approved.
    @Test func withoutAMarkTheBrokenSentenceIsSaidAgain() throws {
        let (c, _) = try play { $0 < 5 ? 0 : nil }
        #expect(c.said == [TestCall.question])
        let risky = "Üretim veritabanındaki bütün müşteri kayıtlarını silmem gerekiyor. Onaylıyor musun?"
        #expect(CallSound.rest(of: risky, after: 0.6) == risky)
        #expect(CallSound.rest(of: risky, after: 6.3) == "Onaylıyor musun?")
        #expect(CallSound.rest(of: "Kısa.", after: 2) == "")
    }

    @Test func withoutAnySoundThePhoneSaysAll() throws {
        let (c, _) = try play { _ in nil }
        #expect(c.said == [TestCall.question] && c.finished != nil && c.stats.first?.gaps == 0)
        let d = TestCall(), feed = SpeechFeed()
        feed.add(CallSpeech(callId: "c", turn: 1, audio: Data(), isLast: true, isBroken: true))
        d.sound.speak(id: 1, "Tamam.", from: feed, hears: false, turn: TestCall.turn, live: nil)
        d.run(until: 2)
        #expect(d.said == ["Tamam."] && (d.finished ?? 9) < 1.2, "at once")
    }

    @Test func theWaitIsMeasuredFromTheLastVoice() throws {
        let c = TestCall(), s = try TestCall.sound(TestCall.question), voice = try TestCall.sentence("Ses kesildi, tekrar söyler misin?")
        c.mic = TestCall.room(0.5) + voice
        c.hint = { _ in (true, 0.1) }
        c.sound.listen(noSpeechSeconds: 12, live: TestCall.turn)
        let end = 0.5 + Double(voice.count) / 16_000
        c.run(until: end + 0.7)
        #expect(c.utterance != nil)
        let feed = SpeechFeed()
        s.pieces.forEach { feed.add(CallSpeech(callId: "c", turn: 2, audio: $0)) }
        c.sound.speak(id: 2, TestCall.question, from: feed, hears: false, turn: CallTurn(callId: "c", turn: 2), live: nil)
        c.run(until: end + 1)
        c.sound.stopSpeech()
        let r = try #require(c.stats.first)
        #expect(abs((r.waitMs ?? 0) - 720) < 90 && abs((r.silenceMs ?? 0) - 500) < 60 && r.turn == 2, "\(r)")
    }
}

@Suite struct InterruptingTests {
    let cough = (0..<3200).map { i -> Int16 in
        let t = Double(i), tone = sin(t * 0.13) + 0.6 * sin(t * 0.71)
        return Int16(tone * 9000 * abs(sin(t * 0.004)))
    }

    func talking(_ mic: [Int16], leak: Float = 0, live: CallTurn? = TestCall.turn, detector: (any SpeechDetecting)? = nil) throws -> (TestCall, [Float]) {
        let c = TestCall(detector: detector), s = try TestCall.sound(TestCall.question), feed = SpeechFeed()
        s.pieces.enumerated().forEach { feed.add(CallSpeech(callId: "c", turn: 1, audio: $1, isLast: $0 == s.pieces.count - 1)) }
        c.mic = mic
        c.leak = leak
        c.sound.speak(id: 1, TestCall.question, from: feed, hears: true, turn: TestCall.turn, live: live)
        return (c, s.samples)
    }

    /// Knocks, keys, a chair and steps: loud, with ups and downs, and none of them a voice.
    static let noises: [(name: String, sound: [Int16])] = {
        func burst(_ seconds: Double, _ volume: Double, _ pitch: Double, _ decay: Double) -> [Int16] {
            (0..<Int(seconds * 16_000)).map { i in
                let t = Double(i) / 16_000
                return Int16(max(-1, min(1, volume * exp(-t * decay) * (0.5 * sin(2 * .pi * pitch * t) + Double.random(in: -0.5...0.5)))) * 32_000)
            }
        }
        func many(_ n: Int, _ gap: Double, _ one: () -> [Int16]) -> [Int16] { (0..<n).flatMap { _ in one() + TestCall.room(gap) } }
        return [("knocks", many(4, 0.1) { burst(0.12, 0.9, 140, 25) }), ("keys", many(12, 0.05) { burst(0.05, 0.4, 2400, 90) }),
                ("a door", burst(0.7, 1, 70, 6)), ("a chair", many(3, 0.02) { burst(0.35, 0.5, 310, 3) }), ("steps", many(5, 0.35) { burst(0.18, 0.5, 90, 18) })]
    }()

    @Test(arguments: [0, 1, 2, 3, 4]) func noiseDoesNotInterruptAtAll(_ i: Int) throws {
        let (c, all) = try talking(TestCall.room(1) + Self.noises[i].sound, detector: SpeechDetector())
        c.run(until: 7)
        #expect(c.cutIn == nil && c.pieces.isEmpty && c.stats.first?.holds == 0 && c.finished != nil, "\(Self.noises[i].name)")
        let (quiet, _) = try talking([])
        quiet.run(until: 7)
        func loudness(_ c: TestCall) -> Float { c.out.reduce(0) { $0 + $1 * $1 }.squareRoot() }
        #expect(abs(loudness(c) - loudness(quiet)) < loudness(quiet) * 0.02 && abs(sounding(c.out).count - sounding(all).count) < 1200, "\(Self.noises[i].name): not even quieter")
    }

    @Test(arguments: ["male-01", "female-02"]) func aVoiceInterruptsAtOnce(voice: String) throws {
        let words = try TestCall.sentence("Ses kesildi, tekrar söyler misin?", voice)
        for before in [[], Self.noises[0].sound] {
            let (c, _) = try talking(TestCall.room(1) + before + words, detector: SpeechDetector())
            c.run(until: 6)
            let start = 1 + Double(before.count) / 16_000, cut = try #require(c.cutIn)
            #expect(cut - start > 0 && cut - start < 0.6, "\(cut - start)")
            #expect(try #require(c.utterance).ms > words.count / 16, "nothing of it is lost")
        }
    }

    @Test func theNoiseBeforeAVoiceIsNotPartOfTheAnswer() throws {
        let words = try TestCall.sentence("Ses kesildi, tekrar söyler misin?"), keys = Self.noises[1].sound + Self.noises[1].sound
        let (c, _) = try talking(TestCall.room(1) + keys + words, detector: SpeechDetector())
        c.run(until: 8)
        let u = try #require(c.utterance)
        #expect(u.ms > words.count / 16 + 200 && u.ms < words.count / 16 + 1900, "\(u.ms) for \(words.count / 16)")
    }

    /// iOS may stop it, for example while the phone is locked.
    @Test func withoutTheDetectorLoudnessDecides() throws {
        final class Silent: SpeechDetecting {
            var onResult: @Sendable (Bool, Int) -> Void = { _, _ in }
            var answers = 0, given = 0
            func add(_ samples: [Int16]) { given += samples.count; if answers > 0 { answers -= 1; onResult(false, given) } }
        }
        let words = try TestCall.sentence("Ses kesildi, tekrar söyler misin?")
        for answers in [0, 20] {
            let d = Silent()
            d.answers = answers
            let (c, _) = try talking(TestCall.room(2) + words, detector: d)
            c.run(until: 5)
            #expect(try #require(c.cutIn) < 2.6, "\(answers)")
        }
    }

    @Test func aCoughOnlyLowersTheVoice() throws {
        let (c, all) = try talking(TestCall.room(1) + cough)
        c.run(until: 7)
        #expect(c.cutIn == nil && c.pieces.isEmpty && c.stats.first?.holds == 0 && c.finished != nil)
        #expect(abs(sounding(c.out).count - sounding(all).count) < 1200, "it never stopped: \(sounding(c.out).count) of \(sounding(all).count)")
    }

    /// Nothing is heard any more, so nothing would ever make the voice loud again.
    @Test(arguments: [1.2, 1.24, 1.3, 1.4, 1.5]) func mutedAfterACoughTheVoiceIsLoudAgain(at: Double) throws {
        func loudness(_ c: TestCall) -> Float { c.out[(2 * 24_000)..<(4 * 24_000)].reduce(0) { $0 + $1 * $1 }.squareRoot() }
        let (plain, _) = try talking([]), (c, _) = try talking(TestCall.room(1) + cough)
        c.at(at) { c.isMuted = true }
        plain.run(until: 7)
        c.run(until: 7)
        #expect(loudness(c) > loudness(plain) * 0.95 && c.cutIn == nil && c.finished != nil)
    }

    /// Somebody who has just coughed can still cut in, also with a quiet voice.
    @Test func afterACoughAQuietVoiceIsHeard() throws {
        let voice = try TestCall.sentence("Seni duyamadım, tekrar söyler misin?") + TestCall.sentence(TestCall.answer), loudest = voice.map { abs(Double($0)) }.max()!
        let levels = stride(from: 0, to: voice.count - 320, by: 320).map { UtteranceRecorder.level(voice[$0..<$0 + 320]) }.max()!
        for peak in [-27.0, -24] {
            let gain = pow(10, (peak - levels) / 20), quiet = voice.map { Int16(Double($0) * gain) }
            #expect(loudest * gain < 32_000)
            let (c, _) = try talking(TestCall.room(1) + cough + TestCall.room(0.5) + quiet)
            c.run(until: 7)
            let at = try #require(c.cutIn, "peak \(peak)")
            #expect(at - 1.7 < 0.7, "peak \(peak): \(at - 1.7)")
        }
    }

    /// The Mac cannot know it: pieces may be late, and so may its own voice have been.
    @Test func thePhoneSaysHowMuchWasHeard() throws {
        let voice = try TestCall.sentence("Seni duyamadım, tekrar söyler misin?")
        let (c, _) = try talking(TestCall.room(1) + voice)
        c.run(until: 6)
        let n = try #require(c.pieces.first?.heardChars)
        #expect(n > 5 && n <= 22 && c.pieces.allSatisfy { $0.heardChars == n } && c.utterance?.last?.heardChars == n, "\(n)")
        // The first sound comes 2 s late.
        let late = TestCall(), feed = SpeechFeed()
        late.mic = TestCall.room(3) + voice
        for p in try TestCall.sound(TestCall.question).pieces { late.at(2) { feed.add(CallSpeech(callId: "c", turn: 1, audio: p)) } }
        late.sound.speak(id: 1, TestCall.question, from: feed, hears: true, turn: TestCall.turn, live: TestCall.turn)
        late.run(until: 6)
        #expect(try #require(late.pieces.first?.heardChars) <= n + 2)
        // The answer got lost, and the phone asks for it again: the rest of the text is still unheard.
        c.sound.speak(id: 2, "Tamam.", from: nil, hears: true, turn: nil, live: TestCall.turn)
        c.run(until: 8)
        c.mic = TestCall.room(c.now + 0.3) + voice
        c.sound.listen(noSpeechSeconds: 12, live: TestCall.turn)
        c.run(until: c.now + 3)
        #expect(c.pieces.last.map { $0.take == 2 && $0.interrupts == nil && $0.heardChars == n } == true, "\(String(describing: c.pieces.last))")
        // What the phone says of its own is no text of the Mac.
        let own = TestCall()
        own.mic = TestCall.room(1) + voice
        own.sound.speak(id: 1, TestCall.question, from: nil, hears: true, turn: nil, live: TestCall.turn)
        own.run(until: 6)
        #expect(own.pieces.first.map { $0.interrupts == true && $0.heardChars == nil } == true)
    }

    @Test func thePhoneDoesNotInterruptItself() throws {
        for leak in [Float(0.02), 0.05, 0.1] {
            let (c, _) = try talking([], leak: leak)
            c.run(until: 7)
            #expect(c.cutIn == nil && c.finished != nil, "leak \(leak)")
        }
    }

    /// It is a voice, so here only the loudness helps.
    @Test(arguments: [Float(0.02), 0.05, 0.1], [0, 2, 5]) func itsOwnVoiceDoesNotInterruptWithTheDetectorEither(leak: Float, delay: Int) throws {
        // A tenth is far more than a phone leaves of itself. Together with a loud cough it would pass for a voice.
        for mic in leak < 0.1 ? [[], TestCall.room(1) + cough] : [[]] {
            let (c, _) = try talking(mic, leak: leak, detector: SpeechDetector())
            c.delay = delay
            c.run(until: 7)
            #expect(c.cutIn == nil && c.finished != nil, "\(c.cutIn ?? 0)")
        }
    }

    @Test func aRealInterruptionIsHeardFromItsFirstSound() throws {
        let voice = try TestCall.sentence("Seni duyamadım, tekrar söyler misin?")
        let (c, _) = try talking(TestCall.room(1) + voice, leak: 0.02)
        c.run(until: 6)
        let held = try #require(c.cutIn), first = try #require(c.pieces.first), u = try #require(c.utterance)
        #expect(held - 1 < 0.6, "\(held - 1)")
        #expect(first.interrupts == true && u.last?.interrupts == true && first.durationMs >= 640)
        #expect(u.ms > voice.count / 16 + 300 && c.finished == nil)
        // Silent from then on.
        #expect(c.out[Int((held + 0.1) * 24_000)...].allSatisfy { $0 == 0 })
    }

    @Test func whatWasNoAnswerLosesNoWord() throws {
        let voice = try TestCall.sentence("Seni duyamadım, tekrar söyler misin?")
        let (c, all) = try talking(TestCall.room(1) + voice)
        c.run(until: 5)
        c.sound.resume(hears: false, live: nil)
        c.run(until: 10)
        let held = Int(try #require(c.cutIn) * 24_000)
        // The second half begins at or before the place where the first one stopped.
        let whole = sounding(all), stopped = held - sounding(c.out).startIndex, again = whole.count - (sounding(c.out).endIndex - 5 * 24_000)
        #expect(again <= stopped + 600 && again > stopped - 16_000, "stopped at \(stopped), went on at \(again)")
        #expect(c.stats == [CallStats(callId: "c", turn: 1, holds: 1, falseHolds: 1, tellsVoices: false)] && c.finished != nil)
    }

    @Test func anAnswerThatBeginsWithTheLastWordIsNotCut() throws {
        let voice = try TestCall.sentence("Seni duyamadım, tekrar söyler misin?")
        let (quiet, _) = try talking([])
        quiet.run(until: 7)
        let end = try #require(quiet.finished)
        let (c, _) = try talking(TestCall.room(end - 0.2) + voice)
        c.run(until: 9)
        #expect(c.finished == nil && c.cutIn != nil && c.utterance.map { $0.ms > voice.count / 16 } == true)
    }

    @Test func heldOverMissingSoundNothingIsSaid() throws {
        let voice = try TestCall.sentence("Seni duyamadım, tekrar söyler misin?"), c = TestCall(), feed = SpeechFeed()
        c.mic = TestCall.room(1) + voice
        c.sound.speak(id: 1, TestCall.question, from: feed, hears: true, turn: TestCall.turn, live: nil)
        c.run(until: 8)
        #expect(c.cutIn != nil && c.said.isEmpty && c.pieces.isEmpty && c.utterance != nil)
        c.sound.resume(hears: false, live: nil)
        c.run(until: 18)
        #expect(c.said == [TestCall.question] && c.finished != nil)
    }
}
