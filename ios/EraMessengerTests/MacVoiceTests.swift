import AVFoundation
import EraCore
import Foundation
import Testing
@testable import EraMessenger

/// The Mac's voice on the phone, through the real sound engine.
@MainActor
@Suite(.serialized) struct MacVoiceTests {
    static let text = "Seni duyamadım, tekrar söyler misin?"

    /// Seconds from `speak` to the end of the speech.
    private func play(_ feed: SpeechFeed, _ during: (SpeechFeed) async throws -> Void = { _ in }) async throws -> Double {
        let audio = EngineCallAudio(), ended = AsyncStream.makeStream(of: Int.self)
        audio.onEvent = { if case .speechFinished(let id) = $0 { ended.continuation.yield(id) } }
        audio.configureSession(preferSpeaker: true)
        try AVAudioSession.sharedInstance().setActive(true)
        audio.start()
        try await Task.sleep(for: .seconds(1))
        let began = Date()
        audio.speak(id: 7, Self.text, from: feed, hears: false, turn: nil, live: nil)
        try await during(feed)
        let timeout = Task { try await Task.sleep(for: .seconds(20)); ended.continuation.finish() }
        var id: Int?
        for await i in ended.stream { id = i; break }
        timeout.cancel()
        audio.stop()
        #expect(id == 7)
        return Date().timeIntervalSince(began)
    }

    private func recording() throws -> (Data, seconds: Double) {
        let d = try #require(Voices.recording(Self.text, voice: "female-01"))
        let b = try #require(VoiceDecoder()?.decode(d))
        return (d, Double(b.frameLength) / 24_000)
    }

    @Test func everyFixedSentenceIsRecordedInEveryVoice() throws {
        // What `CallMachine` says by itself, and the sample of the settings.
        let sentences = [
            "Merhaba, form hazır. Göndermeden önce onayını almak istedim.",
            "Mikrofon izni kapalı olduğu için seni duyamıyorum. Şimdilik kapatıyorum, sohbetten yazabilirsin.",
            "Seni duyamadım, tekrar söyler misin?",
            "Seni duyamıyorum, şimdilik kapatıyorum. Sohbetten yazabilirsin.",
            "Söylediğini Mac'e iletemedim. Tekrar söyler misin?",
            "Mac'ine ulaşamıyorum. Bağlanınca devam edeceğim.",
            "Mac'ten yanıt alamıyorum. Biraz daha bekliyorum.",
            "Ses kesildi, tekrar söyler misin?",
        ]
        for sex in ["female", "male"] { for n in 1...4 { for t in sentences {
            #expect(Voices.recording(t, voice: "\(sex)-0\(n)") != nil, "\(sex) \(n) \(t)")
        } } }
    }

    @Test func playsWhatComes() async throws {
        let (d, seconds) = try recording()
        let feed = SpeechFeed()
        let took = try await play(feed) { f in
            try await Task.sleep(for: .milliseconds(300))
            f.add(CallSpeech(callId: "c", turn: 1, audio: d))
            f.add(CallSpeech(callId: "c", turn: 1, audio: Data(), isLast: true))
        }
        #expect(abs(took - seconds - 0.3) < 0.8, "\(took) for \(seconds)")
    }

    @Test func readsTheTextItselfWhenTheSoundBreaks() async throws {
        let feed = SpeechFeed()
        feed.add(CallSpeech(callId: "c", turn: 1, audio: Data(), isLast: true, isBroken: true))
        #expect(try await play(feed) > 0.7)
    }

    @Test func readsTheTextItselfWhenNothingComes() async throws { #expect(try await play(SpeechFeed()) > 2) }
}
