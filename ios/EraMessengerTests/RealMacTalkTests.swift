import EraCore
import Foundation
import Testing
@testable import EraMessenger

/// Whole calls between the app and the real `era` service with its voice, Whisper and Claude, in real time. Somebody else makes the service call.
/// `TEST_RUNNER_ERA_TALK_PAIR_FILE` holds the pairing link, `TEST_RUNNER_ERA_TALK_PLAN` a JSON file: for every call the recordings to say, one per question.
/// "@1.5 file" is said over the text, 1.5 s after its beginning.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ERA_TALK_PLAN"] != nil))
struct RealMacTalkTests {
    struct Failed: Error {}
    func until<T>(_ what: String, seconds: Double = 60, _ find: () -> T?) async throws -> T {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if let v = find() { return v }; try await Task.sleep(for: .milliseconds(10)) }
        print("M: timed out:", what)
        throw Failed()
    }

    @Test func talk() async throws {
        let env = ProcessInfo.processInfo.environment
        let link = try String(contentsOfFile: #require(env["ERA_TALK_PAIR_FILE"]), encoding: .utf8)
        let calls = try JSONDecoder().decode([[String]].self, from: Data(contentsOf: URL(fileURLWithPath: #require(env["ERA_TALK_PLAN"]))))
        let folder = FileManager.default.temporaryDirectory.appending(path: "talk-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let room = LiveCallTests.Room([])
        let model = AppModel(folder: folder, audio: room, useCallKit: false)
        #expect(await model.pair(try #require(PairingCode(pasted: link))) == nil)
        // The Mac makes no sound for a phone that has not chosen a voice.
        for await _ in AsyncStream(unfolding: { try? await Task.sleep(for: .milliseconds(50)) }) where UserDefaults.standard.data(forKey: Voices.macVoicesKey) != nil { break }
        UserDefaults.standard.set(Voices.macPrefix + (env["ERA_TALK_VOICE"] ?? "female-01"), forKey: Voices.voiceKey)
        model.voiceChanged()
        print("M: ready")
        for wavs in calls {
            do {
                // Between two calls the app would leave the relay and wait for a push.
                model.becameActive()
                room.will(say: try wavs.map(Self.answer))
                _ = try await until("ringing") { model.calls.call?.phase == .ringing ? true : nil }
                try await Task.sleep(for: .seconds(1.5))
                model.calls.answerWithoutCallKit()
                // A noise gets no reply.
                let answers = wavs.count { !$0.contains("cough") }
                var turn = 0, said = 0
                while said <= answers, let c = model.calls.call {
                    if let s = c.say, s.turn > turn, s.resumes != true {
                        turn = s.turn
                        print("M: turn", turn, "heard:", s.heard ?? "-", "| says:", s.text)
                        said += 1
                    }
                    try await Task.sleep(for: .milliseconds(20))
                }
                // The last answer is heard to its end as well.
                _ = try? await until("the end of the last text", seconds: 20) { () -> Bool? in
                    guard let c = model.calls.call else { return true }
                    return c.phase == .listening ? true : nil
                }
                if model.calls.call != nil { model.calls.hangUp() }
                _ = try await until("the end", seconds: 20) { model.calls.call == nil ? true : nil }
                print("M: call over")
            } catch { print("M: failed", wavs.map { ($0 as NSString).lastPathComponent }) }
        }
        try await Task.sleep(for: .seconds(2))
        await model.unpair()
    }

    private static func answer(_ s: String) throws -> LiveCallTests.Room.Answer {
        guard s.hasPrefix("@"), let space = s.firstIndex(of: " ") else { return .init(samples: try samples(s)) }
        return .init(samples: try samples(String(s[s.index(after: space)...])), over: Double(s[s.index(after: s.startIndex)..<space]))
    }

    /// 16 kHz mono PCM; some files have a filler before the sound.
    static func samples(_ path: String) throws -> [Int16] {
        let d = try Data(contentsOf: URL(fileURLWithPath: path))
        guard let start = d.range(of: Data("data".utf8)).map({ $0.upperBound + 4 }) else { throw Failed() }
        return stride(from: start, to: d.count - 1, by: 2).map { Int16(bitPattern: UInt16(d[$0]) | UInt16(d[$0 + 1]) << 8) }
    }
}
