import AVFoundation
import EraCore
import Foundation
import Testing
@testable import EraMessenger

@Suite struct EndpointerTests {
    /// Runs levels in dB, each for a number of seconds, and returns the results with their times.
    func run(_ levels: [(db: Double, seconds: Double)], _ config: Endpointer.Config = .init()) -> [(Endpointer.Result, Double)] {
        let quiet = levels.map(\.db).min() ?? 0
        let parts = levels.map { (db: $0.db, seconds: $0.seconds, isVoice: levels.count == 1 ? false : $0.db > quiet) }
        var e = Endpointer(config), out: [(Endpointer.Result, Double)] = []
        for p in parts {
            for i in 0..<Int((p.seconds / 0.02).rounded()) {
                // Loud parts jump like syllables, quiet ones are steady like a room.
                let swing = p.isVoice ? [0.0, -3, -9, -2, -12][i / 2 % 5] : [0.0, -1, 0.5][i % 3]
                if let r = e.add(level: p.db + swing, duration: 0.02) { out.append((r, e.time)) }
            }
        }
        return out
    }

    @Test func endsAfterTrailingSilence() {
        let r = run([(-60, 1), (-25, 1.5), (-60, 2)])
        #expect(r.count == 2 && r[0].0 == .speechStarted)
        guard case .finished(let from, let to) = r[1].0 else { Issue.record("\(r)"); return }
        #expect(abs(from - 0.65) < 0.05 && abs(to - 2.8) < 0.05)
        #expect(abs(r[1].1 - 3.4) < 0.05)
    }

    @Test func pauseInsideASentenceDoesNotEndIt() {
        let r = run([(-60, 0.5), (-28, 1), (-60, 0.7), (-28, 1), (-60, 1.2)])
        guard case .finished(_, let to) = r.last?.0 else { Issue.record("\(r)"); return }
        #expect(to > 3.1)
    }

    /// Ten minutes with rests of two and a half seconds are one answer.
    @Test func whoTalksForMinutesIsNotInterrupted() {
        var long: [(db: Double, seconds: Double)] = [(-60, 0.5), (-26, 50)]
        for _ in 0..<20 { long += [(-60, 2.5), (-26, 25)] }
        long.append((-60, 6))
        for config in [Endpointer.Config(), Endpointer.Config().live] {
            let r = run(long, config)
            guard case .finished(_, let to) = r.last?.0 else { Issue.record("\(r)"); return }
            #expect(abs(to - 600.8) < 0.5)
            #expect(r.filter { if case .finished = $0.0 { true } else { false } }.count == 1)
        }
    }

    /// The Mac says that the sentence is complete: after a "evet" half a second is enough, after a minute it is not.
    @Test(arguments: [(1.5, 0.5), (10, 1.2), (60, 2.5)]) func moreIsToldWithMoreRests(spoken: Double, rest: Double) {
        var e = Endpointer(Endpointer.Config().live), end: Double?
        for i in 0..<Int((spoken + 8) / 0.02) where end == nil {
            let t = Double(i) * 0.02
            let syllable = [0.0, -3, -9, -2, -12][i / 2 % 5], isVoice = t > 0.5 && t < 0.5 + spoken
            let r = e.add(level: isVoice ? -26 + syllable : -60, duration: 0.02)
            if case .finished = r { end = e.time }
            if r == .paused, case .finished = e.hint(isComplete: true) { end = e.time }
        }
        #expect(end.map { abs($0 - 0.5 - spoken - rest) < 0.12 } == true, "\(String(describing: end))")
    }

    @Test func shortYesCounts() {
        #expect(run([(-58, 0.8), (-26, 0.28), (-58, 1.2)]).contains { if case .finished = $0.0 { true } else { false } })
    }

    @Test func steadyNoiseFromTheStartIsNotSpeech() {
        #expect(run([(-33, 13)]).map(\.0) == [.silence])
        #expect(run([(-25, 13)]).map(\.0) == [.silence])
    }

    @Test func clickIsNotSpeech() {
        #expect(run([(-60, 1), (-20, 0.06), (-60, 12)]).map(\.0) == [.silence])
    }

    @Test func silenceEndsAfterTheLimit() {
        let r = run([(-60, 6)], .init(noSpeech: 5))
        #expect(r.map(\.0) == [.silence] && abs(r[0].1 - 5) < 0.05)
    }

    @Test(arguments: [-50.0, -40, -33]) func adaptsToNoise(noise: Double) {
        let r = run([(noise, 5), (noise + 20, 1.5), (noise, 2)])
        guard case .finished(_, let to) = r.last?.0 else { Issue.record("\(r)"); return }
        #expect(abs(to - 6.8) < 0.1, "\(r)")
        #expect(!r.dropLast().contains { if case .finished = $0.0 { true } else { false } })
    }

    @Test func answerThatStartsAtOnceIsKept() {
        let r = run([(-24, 1), (-60, 1.2)])
        #expect(r.last?.0 == .finished(from: 0, to: 1.3) || r.contains { if case .finished(from: 0, _) = $0.0 { true } else { false } })
    }

    /// Only a noise that never ends is cut off.
    @Test func neverLongerThanTheLongest() {
        guard case .finished(_, let to)? = run([(-60, 0.5), (-25, 70)], .init(maximum: 60)).last?.0 else { Issue.record("no end"); return }
        #expect(to <= 60)
    }

    @Test func doneButton() {
        var e = Endpointer()
        for _ in 0..<50 { _ = e.add(level: -60, duration: 0.02) }
        var quiet = e
        #expect(quiet.stop() == .silence)
        for _ in 0..<30 { _ = e.add(level: -25, duration: 0.02) }
        guard case .finished = e.stop() else { Issue.record("speech was dropped"); return }
        #expect(e.add(level: -25, duration: 0.02) == nil)
    }

    // MARK: With a detector

    /// Frames of 20 ms like syllables, or of a quiet room.
    private func say(_ e: inout Endpointer, _ frames: Int, isVoice: Bool = true) -> [Endpointer.Result] {
        (0..<frames).compactMap { e.add(level: isVoice ? -20 + [0.0, -3, -9, -2, -12][$0 / 2 % 5] : -60, duration: 0.02) }
    }

    /// Between the word of the detector and the next sound nobody may take the user for silent: a short answer over the last word was thrown away.
    @Test func aDetectedVoiceStaysUndecidedUntilItCounts() {
        var e = Endpointer(.overSpeechDetected)
        #expect(say(&e, 50, isVoice: false).isEmpty && say(&e, 16).isEmpty && e.isUndecided)
        e.detected(until: e.time)
        #expect(e.isUndecided)
        #expect(say(&e, 1) == [.speechStarted] && !e.isUndecided)
    }

    @Test func aWordThatIsDetectedAfterItsEndStillHasItsPause() {
        var e = Endpointer(Endpointer.Config.overSpeechDetected.live)
        _ = say(&e, 50, isVoice: false)
        #expect(say(&e, 16).isEmpty && say(&e, 12, isVoice: false).isEmpty)
        e.detected(until: e.time)
        #expect(say(&e, 1, isVoice: false) == [.speechStarted] && !e.isPaused)
        #expect(say(&e, 1, isVoice: false) == [.paused])
    }

    /// iOS stops the detector in the middle of a word.
    @Test func withoutItsDetectorNoBeginningIsLost() {
        var e = Endpointer(.overSpeechDetected)
        _ = say(&e, 50, isVoice: false)
        #expect(say(&e, 30).isEmpty)
        e.goOnWithoutDetector()
        #expect(say(&e, 1) == [.speechStarted])
        #expect(e.start < 0.8, "\(e.start)")
    }
}

@Suite struct RouteTests {
    @Test func theSpeakerButtonIsNoNewRoute() {
        let mic = (AVAudioSession.Port.builtInMic, "mic")
        let ear = EngineCallAudio.routeName([mic, (.builtInReceiver, "Built-In Receiver")])
        #expect(ear == EngineCallAudio.routeName([mic, (.builtInSpeaker, "Speaker")]))
        #expect(ear != EngineCallAudio.routeName([(.bluetoothHFP, "aa"), (.bluetoothHFP, "aa")]))
        #expect(EngineCallAudio.routeName([(.bluetoothHFP, "aa")]) != EngineCallAudio.routeName([(.bluetoothHFP, "bb")]))
    }
}

@Suite struct RecorderTests {
    @Test func wavHeader() throws {
        let d = Wav.encode([1, -2, 3][...])
        #expect(d.count == 50)
        #expect(String(decoding: d[0..<4], as: UTF8.self) == "RIFF" && String(decoding: d[8..<16], as: UTF8.self) == "WAVEfmt ")
        #expect(Array(d[44...]) == [1, 0, 0xFE, 0xFF, 3, 0])
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).wav")
        try Wav.encode([Int16](repeating: 5, count: 16_000)[...]).write(to: url)
        let f = try AVAudioFile(forReading: url)
        #expect(f.length == 16_000 && f.fileFormat.sampleRate == 16_000 && f.fileFormat.channelCount == 1)
    }

    /// The real Turkish system voice, through the same renderer and converters as in a call, with room noise around it.
    @Test func recordsARenderedTurkishAnswer() async throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
        let renderer = SpeechRenderer(format: format, text: "Evet, onaylıyorum. Formu gönderebilirsin.")
        let (stream, yield) = AsyncStream.makeStream(of: SpeechOutput.self)
        renderer.start { yield.yield($0); if case .end = $0 { yield.finish() } }
        let timeout = Task { try await Task.sleep(for: .seconds(20)); yield.finish() }
        let mic = try #require(MicConverter(from: format))
        var voice: [Int16] = []
        for await o in stream { if case .audio(let b, _) = o { voice += mic.convert(b.buffer) } }
        timeout.cancel()
        try #require(voice.count > 16_000, "no Turkish voice on this system, \(voice.count) samples")

        func noise(_ seconds: Double) -> [Int16] { (0..<Int(seconds * 16_000)).map { _ in Int16.random(in: -60...60) } }
        var r = UtteranceRecorder(), outputs: [UtteranceRecorder.Output] = []
        let input = noise(1) + zip(voice, noise(Double(voice.count) / 16_000 + 1)).map { $0 &+ $1 } + noise(2)
        for start in stride(from: 0, to: input.count, by: 341) {
            outputs += r.add(Array(input[start..<min(start + 341, input.count)]))
            if outputs.count == 2 { break }
        }
        #expect(outputs.first == .speechStarted)
        guard case .utterance(let wav, let ms, nil) = outputs.last else { Issue.record("\(outputs.count) outputs"); return }
        let spoken = voice.count / 16
        #expect(ms > spoken - 900 && ms < spoken + 900, "voice \(spoken) ms, recorded \(ms) ms")
        #expect(wav.count == 44 + ms * 32 || abs(wav.count - 44 - ms * 32) < 32)
    }

    @Test func microphoneTakesTheFirstChannel() throws {
        let f = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let mic = try #require(MicConverter(from: f)), b = try #require(AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 4800))
        b.frameLength = 4800
        for i in 0..<4800 { b.floatChannelData![0][i] = 0.25; b.floatChannelData![1][i] = -1 }
        // The resampler works in blocks, but nothing may be lost between buffers.
        let s = (0..<60).flatMap { _ in mic.convert(b) }
        #expect(abs(s.count - 96_000) < 400, "\(s.count)")
        #expect(abs(Int(s[s.count / 2]) - 8192) < 100)
    }
}
