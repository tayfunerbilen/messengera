import EraCore
import Foundation
import Testing
@testable import EraMessenger

/// Measures with recordings from a folder of the Mac: `clean_NN.wav`, the same in noise as `noisy_NN.wav`, and single words as `word_….wav`.
/// `TEST_RUNNER_ERA_RECORDINGS=/folder xcodebuild test …`, the numbers are printed as lines that begin with `M:`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ERA_RECORDINGS"] != nil))
struct RecordingsTests {
    struct Recording { var name: String, samples: [Int16], end: Double }

    func recordings(_ prefix: String) throws -> [Recording] {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["ERA_RECORDINGS"]))
        func samples(_ name: String) throws -> [Int16] {
            let d = try Data(contentsOf: folder.appending(path: name))
            let at = try #require(d.range(of: Data("data".utf8))).upperBound + 4
            return d[at...].withUnsafeBytes { raw in (0..<raw.count / 2).map { Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) } }
        }
        return try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(prefix) }.sorted().map { name in
            // Where the voice ends is taken from the recording without noise.
            let clean = try samples(name.replacingOccurrences(of: "noisy", with: "clean"))
            let levels = stride(from: 0, to: clean.count - 319, by: 320).map { UtteranceRecorder.level(clean[$0..<$0 + 320]) }, top = levels.max()!
            return Recording(name: name, samples: try samples(name), end: Double(levels.lastIndex { $0 > top - 32 }! + 1) * 0.02)
        }
    }

    func room(_ prefix: String, _ seconds: Double) -> [Int16] { TestCall.room(seconds, prefix == "noisy" ? 700 : 30) }
    func median(_ v: [Double]) -> Double { v.isEmpty ? .nan : v.sorted()[v.count / 2] }
    func text(_ v: Double) -> String { String(format: "%.2f", v) }

    @Test(arguments: ["clean", "noisy"]) func theEndOfAnAnswer(prefix: String) throws {
        for (name, live, hint) in [("before", false, nil as Bool?), ("no hint", true, nil), ("complete", true, true), ("incomplete", true, false)] {
            var waits: [Double] = [], cut: [String] = [], pauses: [Double] = [], bytes = 0.0
            for r in try recordings(prefix) {
                let c = TestCall()
                c.mic = room(prefix, 1) + r.samples + room(prefix, 4)
                // Transport and a transcription.
                c.hint = { _ in hint.map { ($0, 0.35) } }
                c.sound.listen(noSpeechSeconds: 12, live: live ? TestCall.turn : nil)
                c.run(until: Double(c.mic.count) / 16_000)
                guard let u = c.utterance else { cut.append(r.name + " nothing"); continue }
                let wait = u.at - 1 - r.end
                if wait < 0.35 { cut.append(r.name + " " + text(wait)) } else { waits.append(wait) }
                if let p = c.events.last(where: { if case .piece(let p) = $0.event { p.isPause } else { false } }) { pauses.append(p.at - 1 - r.end) }
                if live { bytes += Double(c.pieces.reduce(0) { $0 + $1.audio.count }) / Double(u.last!.durationMs) * 1000; #expect(u.last?.audio.isEmpty == true) }
            }
            print("M: end \(prefix) \(name): median \(text(median(waits))) max \(text(waits.max() ?? .nan)) of \(waits.count), pause mark median \(text(median(pauses))) max \(text(pauses.max() ?? .nan)), too early \(cut), \(Int(bytes / 20)) bytes/s")
        }
    }

    /// Somebody thinks for a moment in the middle of the sentence.
    @Test(arguments: ["clean", "noisy"]) func aPauseInTheMiddle(prefix: String) throws {
        for gap in [0.4, 0.6, 0.8, 1.0] {
            var results: [String] = []
            for (name, live, hint) in [("before", false, nil as Bool?), ("no hint", true, nil), ("incomplete", true, false), ("complete", true, true)] {
                var cut = 0, all = 0
                for r in try recordings(prefix) {
                    // At its quietest place.
                    let middle = stride(from: Int(r.end * 16_000 * 0.35), to: Int(r.end * 16_000 * 0.65), by: 160).min { UtteranceRecorder.level(r.samples[$0..<$0 + 480]) < UtteranceRecorder.level(r.samples[$1..<$1 + 480]) }!
                    let c = TestCall()
                    c.mic = room(prefix, 1) + r.samples[..<middle] + room(prefix, gap) + r.samples[middle...] + room(prefix, 3)
                    let half = 1 + Double(middle) / 16_000 + gap
                    c.hint = { [unowned c] _ in hint.map { (c.now < half ? $0 : true, 0.35) } }
                    c.sound.listen(noSpeechSeconds: 12, live: live ? TestCall.turn : nil)
                    c.run(until: Double(c.mic.count) / 16_000)
                    all += 1
                    if (c.utterance?.at ?? 0) < half + 0.3 { cut += 1 }
                }
                results.append("\(name) \(cut)/\(all)")
            }
            print("M: pause \(prefix) \(gap) s, cut off: \(results.joined(separator: ", "))")
        }
    }

    @Test func wordsOverTheVoice() throws {
        let s = try TestCall.sound(TestCall.question)
        for leak in [Float(0), 0.03] {
            var line: [String] = []
            for r in try recordings("word_") + recordings("clean_0") {
                let c = TestCall(), feed = SpeechFeed()
                s.pieces.enumerated().forEach { feed.add(CallSpeech(callId: "c", turn: 1, audio: $1, isLast: $0 == s.pieces.count - 1)) }
                c.mic = TestCall.room(1) + r.samples + TestCall.room(3)
                c.leak = leak
                c.sound.speak(id: 1, TestCall.question, from: feed, hears: true, turn: TestCall.turn, live: TestCall.turn)
                c.run(until: 6)
                line.append("\(r.name.dropLast(4)) \(c.cutIn.map { text($0 - 1) } ?? "-")")
            }
            print("M: over the voice, leak \(leak): \(line.joined(separator: ", "))")
        }
    }

    /// Pieces as they came from a busy Mac: 4 s of sound in 0.2 s each, with two waits.
    @Test func aBusyMac() throws {
        let s = try TestCall.sound(TestCall.question)
        for speed in [1, 1.2, 1.4] {
            var line: [String] = []
            for (name, config) in [("before", Playout.Config(start: 0.001, again: 0.001)), ("now", Playout.Config())] {
                for (kind, late) in [("two waits", { (i: Int) in i < 6 ? 0 : i < 13 ? 0.9 : 1.75 }), ("jitter", { (i: Int) in [0, 0.12, 0.05, 0.22, 0.02][i % 5] })] as [(String, (Int) -> Double)] {
                    let p = Playout(speed: speed, config), d = VoiceDecoder()!
                    var now = 0.0, next = 0, out: [Float] = []
                    while now < 12, !p.status.isOver {
                        now += 0.01
                        while next < s.pieces.count, now >= Double(next) * 0.2 / speed + late(next) {
                            p.add(d.decode(s.pieces[next])!)
                            next += 1
                            if next == s.pieces.count { p.complete() }
                        }
                        var b = [Float](repeating: 0, count: Int(240 * speed))
                        b.withUnsafeMutableBufferPointer { p.render($0) }
                        out += b
                    }
                    let g = p.gaps(), click = zip(out, out.dropFirst()).map { abs($0 - $1) }.max()!
                    line.append("\(kind) \(name) \(g.count) gaps \(g.ms) ms, end \(text(now)), step \(text(Double(click)))")
                }
            }
            print("M: busy Mac, speed \(speed): \(line.joined(separator: "; "))")
        }
    }
}

/// Counts how often sounds from a folder of the Mac (16 kHz WAV, `n_….wav` noises, `v_….wav` voices) interrupt a text, with the detector and by loudness alone.
/// `TEST_RUNNER_ERA_NOISES=/folder xcodebuild test …`
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ERA_NOISES"] != nil))
struct NoiseTests {
    @Test(arguments: [(-20.0, Float(0)), (-35, 0), (-20, 0.004)]) func interruptions(level: Double, leak: Float) throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["ERA_NOISES"])), text = TestCall.question + " " + TestCall.answer
        var all: [String: Int] = [:], cut: [String: [Double]] = [:], names: [String: [String]] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() where name.hasSuffix(".wav") {
            let d = try Data(contentsOf: folder.appending(path: name))
            guard let at = d.range(of: Data("data".utf8)) else { continue }
            var s = d[(at.upperBound + 4)...].withUnsafeBytes { raw in (0..<raw.count / 2).map { Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) } }
            guard s.count > 800, let top = stride(from: 0, to: s.count - 319, by: 320).map({ UtteranceRecorder.level(s[$0..<$0 + 320]) }).max(), top > -60 else { continue }
            s = s.map { Int16(max(-32_767, min(32_767, Double($0) * pow(10, (level - top) / 20)))) }
            let kind = String(name.prefix(1))
            all[kind, default: 0] += 1
            for (way, detector) in [("loudness", nil as SpeechDetector?), ("detector", SpeechDetector())] {
                let c = TestCall(detector: detector)
                c.mic = TestCall.room(1) + s
                c.leak = leak
                c.sound.speak(id: 1, text, from: nil, hears: true, turn: TestCall.turn, live: TestCall.turn)
                c.run(until: min(6, 1.6 + Double(s.count) / 16_000))
                if let t = c.cutIn { cut[way + " " + kind, default: []].append(t - 1) }
                if way == "detector", (c.cutIn != nil) == (kind == "n") { names[kind, default: []].append(name) }
            }
        }
        for way in ["loudness", "detector"] { for kind in ["n", "v"] {
            let c = (cut[way + " " + kind] ?? []).sorted()
            print("M: \(level) dB leak \(leak) \(way) \(kind == "n" ? "noises" : "voices"): \(c.count) of \(all[kind] ?? 0), median \(c.isEmpty ? .nan : c[c.count / 2])")
        } }
        print("M: wrong with the detector: \(names)")
    }
}
