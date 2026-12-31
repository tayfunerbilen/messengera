import EraCore
import Foundation
import Testing
@testable import EraMessenger

/// The app's own model against the real `era` service and a real Claude Code session that calls twice.
/// `TEST_RUNNER_ERA_E2E_PAIR_FILE` holds the pairing link, `TEST_RUNNER_ERA_E2E_WAVS` the recordings to say, separated by colons.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ERA_E2E_PAIR_FILE"] != nil))
struct RealMacTests {
    /// Speaks in no time and answers every "listen" with the next recording.
    final class Recordings: CallAudio, @unchecked Sendable {
        @MainActor var onEvent: (AudioEvent) -> Void = { _ in }
        @MainActor var wavs: [Data]
        @MainActor var spoken: [String] = []
        @MainActor var sentAt: Date?
        @MainActor var delays: [Double] = []
        @MainActor init(_ wavs: [Data]) { self.wavs = wavs }
        func configureSession(preferSpeaker: Bool) {}
        func start() { Task { @MainActor in onEvent(.route(.speaker)) } }
        func stop() {}
        func resumeSpeech(hears: Bool, live: CallTurn?) {}
        func speak(id: Int, _ text: String, from feed: SpeechFeed?, hears: Bool, turn: CallTurn?, live: CallTurn?) {
            Task { @MainActor in
                spoken.append(text)
                if let t = sentAt { delays.append(Date().timeIntervalSince(t)); sentAt = nil }
                onEvent(.speechFinished(id: id))
            }
        }
        func stopSpeech() {}
        func ringBack() {}
        func think() {}
        func stopThinking() {}
        func hint(_ hint: CallHint) {}
        func listen(noSpeechSeconds: Double, isQuiet: Bool, live: CallTurn?) {
            Task { @MainActor in
                guard !wavs.isEmpty else { return }
                let w = wavs.removeFirst()
                sentAt = Date()
                onEvent(.utterance(w, durationMs: w.count / 32))
            }
        }
        func stopListening() {}
        func lastWords(_ done: @escaping @Sendable (Data?, _ durationMs: Int, _ last: CallVoice?) -> Void) { done(nil, 0, nil) }
        func setMuted(_ muted: Bool) {}
        func setSpeaker(_ on: Bool) {}
    }
    struct Timeout: Error {}
    private func until<T>(_ what: String, seconds: Double = 60, _ find: () -> T?) async throws -> T {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if let v = find() { return v }; try await Task.sleep(for: .milliseconds(30)) }
        Issue.record("timed out: \(what)")
        throw Timeout()
    }

    @Test(.timeLimit(.minutes(3))) func pairApproveAndTalk() async throws {
        let env = ProcessInfo.processInfo.environment
        let link = try String(contentsOfFile: #require(env["ERA_E2E_PAIR_FILE"]), encoding: .utf8)
        let wavs = try (env["ERA_E2E_WAVS"] ?? "").split(separator: ":").map { try Data(contentsOf: URL(fileURLWithPath: String($0))) }
        let folder = FileManager.default.temporaryDirectory.appending(path: "real-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let audio = Recordings(wavs)
        let model = AppModel(folder: folder, audio: audio, useCallKit: false)
        #expect(await model.pair(try #require(PairingCode(pasted: link))) == nil)

        // A request with a picture, approved with a tap.
        let first = try await until("a request with a picture") { model.store.state.waiting(now: .now).first { !$0.attachments.isEmpty } }
        let size = try await model.images.image(first.attachments[0].id, maxPixels: 4000).size
        #expect(size.width == 640 && size.height == 400)
        #expect(await model.decide(.allow, on: first) == nil)
        let done = try await until("applied") { model.store.card(first.id).flatMap { $0.request.status == .applied ? $0.request : nil } }
        #expect(done.outcome == "Onayladın")

        // The next one rings and is answered by voice.
        _ = try await until("ringing") { model.calls.call?.phase == .ringing ? true : nil }
        model.calls.answerWithoutCallKit()
        let second = try await until("approved by voice") { model.store.state.requests.values.first { $0.id != first.id && $0.status == .applied } }
        #expect(second.outcome?.hasPrefix("Onayladın") == true, "\(second.outcome ?? "")")
        _ = try await until("the call ends by itself", seconds: 15) { model.calls.call == nil ? true : nil }
        print("REAL MAC spoken:", audio.spoken, "delays:", audio.delays.map { ($0 * 100).rounded() / 100 })
        await model.unpair()
    }
}
