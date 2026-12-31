#if DEBUG
import EraCore
import Foundation

/// Stands in for the sound engine in automated runs: "speaks" without sound and answers with a short tone. `-silent-audio`.
final class ScriptedAudio: CallAudio, @unchecked Sendable {
    @MainActor var onEvent: (AudioEvent) -> Void = { _ in }
    @MainActor private var step = 0
    @MainActor init() {}

    /// Runs `body` after a delay unless something newer was asked for.
    private func then(_ seconds: Double, _ event: AudioEvent) {
        Task { @MainActor in
            step += 1
            let mine = step
            try? await Task.sleep(for: .seconds(seconds))
            if step == mine { onEvent(event) }
        }
    }
    private func cancel() { Task { @MainActor in step += 1 } }

    func configureSession(preferSpeaker: Bool) {}
    func start() { Task { @MainActor in onEvent(.route(.speaker)) } }
    func stop() { cancel() }
    func speak(id: Int, _ text: String, from feed: SpeechFeed?, hears: Bool, turn: CallTurn?, live: CallTurn?) { then(min(4, Double(text.count) * 0.03), .speechFinished(id: id)) }
    func resumeSpeech(hears: Bool, live: CallTurn?) {}
    func stopSpeech() { cancel() }
    func ringBack() {}
    func think() {}
    func stopThinking() {}
    func hint(_ hint: CallHint) {}
    func listen(noSpeechSeconds: Double, isQuiet: Bool, live: CallTurn?) {
        let tone = (0..<Wav.rate).map { Int16(8000 * sin(Double($0) * 0.12)) }
        then(1.2, .utterance(Wav.encode(tone[...]), durationMs: 1000))
    }
    func stopListening() { cancel() }
    func lastWords(_ done: @escaping @Sendable (Data?, _ durationMs: Int, _ last: CallVoice?) -> Void) { done(nil, 0, nil) }
    func setMuted(_ muted: Bool) {}
    func setSpeaker(_ on: Bool) { Task { @MainActor in onEvent(.route(on ? .speaker : .earpiece)) } }
}
#endif
