import EraCore
import Foundation
import SwiftUI
import Testing
@testable import EraMessenger

@MainActor @Suite(.serialized) struct VoiceMessageTests {
    @Test func theWaveformHasTheLoudestOfEveryPart() {
        #expect(VoiceRecorder.summary([]) == [])
        #expect(VoiceRecorder.summary([0.1, 1]) == [10, 100])
        let long = (0..<3750).map { Float($0 % 100) / 100 }
        let bars = VoiceRecorder.summary(long)
        #expect(bars.count == 48 && bars.allSatisfy { $0 >= 77 && $0 <= 99 })
    }

    /// Each text is a little longer than the one before. A line more is fine; a button under words that are all there would be more than that.
    @Test func onlyALongTextIsCut() async throws {
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, demo: ChatState())
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        defer { window.isHidden = true }
        var heights: [Int: CGFloat] = [:]
        let counts = 20..<180
        window.rootViewController = UIHostingController(rootView: ScrollView {
            VStack {
                ForEach(counts, id: \.self) { n in
                    VoiceNoteView(note: VoiceNote(durationMs: 4_000, levels: [40, 60]), isOwn: true, transcript: String(String(repeating: "send it to them now ", count: 12).prefix(n)), messageId: "\(n)", load: { Data() }, footer: BubbleFooter(at: .now, tick: .read))
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[n] = $0 }
                }
            }
        }.environment(m))
        window.isHidden = false
        try await Task.sleep(for: .seconds(1))
        let all = counts.compactMap { heights[$0] }, line = UIFont.preferredFont(forTextStyle: .subheadline).lineHeight
        try #require(all.count == counts.count)
        #expect(zip(all, all.dropFirst()).allSatisfy { abs($1 - $0) < line + 2 })
    }

    @Test func aRecorderThatRecordsNothingIsHarmless() async {
        let r = VoiceRecorder()
        r.interrupt()
        r.cancel()
        #expect(await r.finish().value == nil && r.phase == .idle)
    }

    /// Never returns before it is told to.
    actor Gate {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private var isOpen = false
        func wait() async { if !isOpen { await withCheckedContinuation { waiting.append($0) } } }
        func open() { isOpen = true; waiting.forEach { $0.resume() }; waiting = [] }
    }

    @Test func theNewestTapDecidesWhatIsLoaded() async throws {
        SoundSession.isInCall = { false }
        let p = VoicePlayer(), first = Gate(), second = Gate()
        p.toggle("a") { await first.wait(); throw RelayError.offline }
        p.toggle("b") { await second.wait(); throw RelayError.offline }
        await first.open()
        try await Task.sleep(for: .milliseconds(100))
        #expect(p.playing == "b" && p.isLoading && p.failed == nil, "the end of the first one is not the end of the second")
        await second.open()
        for _ in 0..<50 where p.isLoading { try await Task.sleep(for: .milliseconds(20)) }
        #expect(p.playing == nil && p.failed == "b" && !p.isLoading)
    }

    @Test func aSecondTapTakesTheFirstBack() {
        SoundSession.isInCall = { false }
        let p = VoicePlayer()
        p.toggle("a") { throw RelayError.offline }
        p.toggle("a") { throw RelayError.offline }
        #expect(p.playing == nil && !p.isLoading && p.failed == nil)
    }

    @Test func nothingIsPlayedDuringACall() async {
        SoundSession.isInCall = { true }
        defer { SoundSession.isInCall = { false } }
        let p = VoicePlayer()
        p.toggle("a") { Data() }
        #expect(p.playing == nil && !p.isLoading)
        await #expect(throws: SoundSession.Taken.self) { try await SoundSession.activated(.playback, for: p) }
    }

    @Test func positionsAreKept() {
        let p = VoicePlayer()
        p.seek("a", to: 0.5, of: 8)
        #expect(p.position("a") == 4 && p.position("b") == 0)
        p.seek("a", to: 7, of: 8)
        #expect(p.position("a") == 8)
        var rates: [Float] = []
        for _ in 0..<3 { p.nextRate("a", isFile: false); rates.append(p.rate("b", isFile: false)) }
        #expect(rates == [1.5, 2, 1])
        #expect(VoicePlayer.rateKey != Voices.rateKey, "calls have a speed of their own")
    }

    /// Music that played before must go on while the message is paused.
    @Test func aPauseGivesTheSoundBack() async throws {
        SoundSession.isInCall = { false }
        let p = VoicePlayer(), sound = Wav.encode([Int16](repeating: 0, count: 5 * Wav.rate)[...])
        p.toggle("a") { sound }
        for _ in 0..<100 where SoundSession.user !== p || p.isLoading { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(p.isPlaying("a") && SoundSession.user === p)
        p.toggle("a") { sound }
        #expect(p.isPaused && p.playing == "a")
        for _ in 0..<100 where SoundSession.user != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(SoundSession.user == nil)
        p.toggle("a") { sound }
        #expect(p.isPlaying("a"))
        for _ in 0..<100 where SoundSession.user !== p { try await Task.sleep(for: .milliseconds(20)) }
        #expect(SoundSession.user === p)
        p.stop()
    }

    // MARK: Who has the sound

    private final class User: SoundUser {
        var gaveWay = 0
        func giveWay() { gaveWay += 1; SoundSession.release(by: self) }
    }

    @Test func theSoundHasOneUserAtATime() async throws {
        SoundSession.isInCall = { false }
        let recorder = User(), player = User()
        _ = try? await SoundSession.activated(.playback, for: recorder)
        _ = try? await SoundSession.activated(.playback, for: recorder)
        #expect(recorder.gaveWay == 0)
        _ = try? await SoundSession.activated(.playback, for: player)
        #expect(recorder.gaveWay == 1 && SoundSession.user === player)
        // The one that gave way has nothing to give back any more.
        SoundSession.release(by: recorder)
        try await Task.sleep(for: .milliseconds(600))
        #expect(SoundSession.user === player)
        SoundSession.release(by: player)
        try await Task.sleep(for: .milliseconds(600))
        #expect(SoundSession.user == nil)
    }
}

/// `CallController` with an audio that does only what the test says, and no connection.
@MainActor @Suite(.serialized) struct HangUpTests {
    final class Hand: CallAudio, @unchecked Sendable {
        @MainActor var onEvent: (AudioEvent) -> Void = { _ in }
        @MainActor init() {}
        func configureSession(preferSpeaker: Bool) {}
        func start() {}
        func stop() {}
        func speak(id: Int, _ text: String, from feed: SpeechFeed?, hears: Bool, turn: CallTurn?, live: CallTurn?) {}
        func resumeSpeech(hears: Bool, live: CallTurn?) {}
        func stopSpeech() {}
        func ringBack() {}
        func think() {}
        func stopThinking() {}
        func hint(_ hint: CallHint) {}
        func listen(noSpeechSeconds: Double, isQuiet: Bool, live: CallTurn?) {}
        func stopListening() {}
        func lastWords(_ done: @escaping @Sendable (Data?, _ durationMs: Int, _ last: CallVoice?) -> Void) { done(Data([1]), 500, nil) }
        func setMuted(_ muted: Bool) {}
        func setSpeaker(_ on: Bool) {}
    }
    let audio = Hand(), calls: CallController

    init() throws {
        calls = CallController(link: RelayLink(), audio: audio, kit: nil, defaults: try #require(UserDefaults(suiteName: "hang-up-\(UUID())")))
    }
    func answer(_ id: String) {
        calls.ring(CallRing(callId: id, requestId: "", sessionId: "s", callerName: "Fatura", hasImages: false, expiresAt: .now + 30_000), mustReport: nil)
        calls.answerWithoutCallKit()
        calls.receive(.callSay(CallSay(callId: id, requestId: "", turn: 1, text: "Seni dinliyorum.", expects: .reply)))
        calls.interrupt()
    }

    @Test func theHangUpWaitsForTheLastWordsOnly() {
        answer("a")
        calls.hangUp()
        #expect(calls.call == nil && calls.goodbye == nil, "nothing was said")
        answer("b")
        audio.onEvent(.speechStarted)
        // Another call is turned away at once.
        calls.ring(CallRing(callId: "c", requestId: "", sessionId: "s", callerName: "Kargo", hasImages: false, expiresAt: .now + 30_000), mustReport: nil)
        #expect(calls.goodbye == nil)
        calls.hangUp()
        #expect(calls.call == nil && calls.goodbye != nil)
    }

    @Test func theNextCallHearsNothingOfALostRecording() async throws {
        // Three tries within 2.1 s; without a connection each one fails at once.
        answer("a")
        audio.onEvent(.utterance(Data([1]), durationMs: 500))
        calls.hangUp()
        answer("b")
        try await Task.sleep(for: .seconds(1))
        audio.onEvent(.utterance(Data([1]), durationMs: 500))
        try await Task.sleep(for: .seconds(1.6))
        #expect(calls.call?.phase == .waiting, "only the first recording is lost so far")
        for _ in 0..<150 where calls.call?.phase == .waiting { try await Task.sleep(for: .milliseconds(20)) }
        #expect(calls.call?.phase == .speaking)
        calls.hangUp()
        await calls.goodbye?.value
    }
}
