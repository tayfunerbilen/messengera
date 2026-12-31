import EraCore
import Foundation
import Testing
@testable import EraService
@testable import EraVoice

/// Understands every recording as prepared, and keeps guesses apart from what counts.
private actor LiveConversation: Conversation {
    private(set) var log: [String] = []
    private(set) var sizes: [Int] = []
    private var guessed: Step?
    let step: Step
    let isComplete: Bool?
    let writes: Bool
    init(_ step: Step, isComplete: Bool? = true, writes: Bool = false) { self.step = step; self.isComplete = isComplete; self.writes = writes }
    func write(part: URL) async -> String? { log.append("write"); return writes ? "parça" : nil }
    func hear(wav: URL, after said: String, over spoken: String?, early: Early) async -> Step {
        guard said.isEmpty else { log.append("hear after " + said); note(wav); return step }
        return await hear(wav: wav, over: spoken, early: early)
    }
    func look() async -> Step { Step(text: "Buton lacivert.", expects: .reply) }
    func open(greets: Bool) async -> Step { Step(text: "Form hazır. Göndereyim mi?", expects: .reply) }
    func hear(wav: URL) async -> Step { log.append("hear"); note(wav); return step }
    func hear(wav: URL, over spoken: String) async -> Step { log.append("hear over " + spoken); note(wav); return step }
    func guess(wav: URL, over spoken: String?, early: Early) async {
        log.append("guess"); note(wav)
        try? FileManager.default.removeItem(at: wav)
        guessed = step
        early.heard(isComplete)
        early.reply(step.text)
    }
    func hearGuessed() async -> Step? { log.append("guessed"); defer { guessed = nil }; return guessed }
    func dropGuess() async { if guessed != nil { log.append("dropped"); guessed = nil } }
    func likelyReplies() async -> [String] { ["Gönderiyorum.", "Göndermiyorum."] }
    func close() async {}
    private func note(_ wav: URL) { sizes.append(((try? Data(contentsOf: wav))?.count ?? 0)) }
}

private final class AheadSpeaker: SpeechMaker, @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []
    var ahead: [String] { lock.withLock { texts } }
    let voices = [MacVoice(id: "v", name: "Yazgı 1", isFemale: true)]
    func prepare(voice: String) {}
    func makeAhead(_ text: String, voice: String) { lock.withLock { texts.append(text) } }
    func speak(_ text: String, voice: String) -> AsyncThrowingStream<SpeechPiece, Error> {
        AsyncThrowingStream { $0.yield(SpeechPiece(audio: Data([1, 0, 0xf8]))); $0.finish() }
    }
}

private extension Service {
    var heardSoFar: Int? { recording?.samples.count }
    func haveNews(_ s: String) { call?.liveNews = s }
}

@Suite struct ListeningTests {
    private let yes: Step = {
        var s = Step(text: "Tamam, gönderiyorum.", expects: .nothing, heard: "Evet.", commit: Outcome(verdict: .allow, text: "Evet.", spoken: true))
        s.listenMs = 200; s.thinkMs = 3
        return s
    }()

    private func start(_ c: LiveConversation, speaker: AheadSpeaker? = nil) async throws -> (Bench, CallRing) {
        let b = try await Bench { d in
            d.makeConversation = { _, _, _, _ in c }
            if let speaker { d.makeSpeaker = { _, _ in speaker } }
        }
        if speaker != nil {
            var h = b.phone.hello
            h.voice = "v"
            b.link.phone(.hello(h))
            _ = try await eventually("voice") { await b.service.macVoice }
        }
        _ = try await b.request()
        await b.pass(6)
        let r = try await b.ring()
        b.link.phone(.callAnswer(CallRef(callId: r.callId)))
        #expect(try await b.say(1).listensLive == true)
        return (b, r)
    }

    /// 0.2 s of sound per piece.
    private struct Voice {
        let encoder = VoiceEncoder(rate: VoiceCodec.micRate)!
        let call: String
        var take = 1, seq = 0, ms = 0
        mutating func piece(isPause: Bool = false, isLast: Bool = false, isEmpty: Bool = false, isCancelled: Bool? = nil, over: Bool? = nil, turn: Int = 1) -> Message {
            defer { seq += 1 }
            var audio = Data()
            if !isEmpty {
                ms += 200
                let sound = (0..<3200).map { Int16(8000 * sin(Double($0) * 0.17)) }
                audio = encoder.encode(sound.withUnsafeBytes { Data($0) }, isLast: isLast)
            }
            return .callAudio(CallVoice(callId: call, turn: turn, take: take, seq: seq, audio: audio, isPause: isPause, isLast: isLast, durationMs: ms, interrupts: over, isCancelled: isCancelled))
        }
    }

    private func hints(_ b: Bench) async -> [CallHint] { await b.link.sent.compactMap { if case .callHint(let h) = $0 { h } else { nil } } }
    private func hint(_ b: Bench, _ check: @escaping (CallHint) -> Bool) async throws -> CallHint { try await eventually("hint") { await hints(b).last(where: check) } }
    private func temp(_ b: Bench) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: b.home.temp.path) }

    @Test func theAnswerIsReadyWhenTheSilenceIsOver() async throws {
        let c = LiveConversation(yes), (b, r) = try await start(c)
        var v = Voice(call: r.callId)
        b.link.phone(v.piece()); b.link.phone(v.piece()); b.link.phone(v.piece(isPause: true))
        #expect(try await hint(b) { $0.isComplete != nil } == CallHint(callId: r.callId, turn: 1, take: 1, seq: 2, isComplete: true))
        // Understood, but nothing has happened: no words in the chat, no decision, nothing said.
        try await b.settle()
        #expect(await b.link.says.count == 1)
        #expect(await b.service.state.requests.first?.request.status == .open)
        #expect(await b.link.chats.allSatisfy { !$0.text.contains("Evet") })
        b.link.phone(v.piece(isLast: true, isEmpty: true))
        #expect(try await b.say(2).text.hasPrefix(yes.text))
        #expect(await b.service.state.requests.first?.request.status == .decided)
        #expect(await c.log == ["guess", "guessed"])
        let received = try await hint(b) { $0.isReceived == true }
        #expect(received.seq == 3 && received.take == 1)
        // About 0.6 s at 16 kHz, 16 bits, as a WAV file.
        #expect(await c.sizes.allSatisfy { (15_000...20_000).contains($0) })
        _ = try await eventually("no recording is left") { try temp(b).isEmpty ? true : nil }
    }

    @Test func whoGoesOnIsHeardToTheEnd() async throws {
        let c = LiveConversation(yes, isComplete: false), (b, r) = try await start(c)
        var v = Voice(call: r.callId)
        b.link.phone(v.piece(isPause: true))
        #expect(try await hint(b) { $0.isComplete != nil }.isComplete == false)
        b.link.phone(v.piece()); b.link.phone(v.piece(isLast: true))
        _ = try await b.say(2)
        #expect(await c.log == ["guess", "dropped", "hear"])
        #expect(await c.sizes[1] > c.sizes[0] * 2)
        _ = try await eventually("no recording is left") { try temp(b).isEmpty ? true : nil }
    }

    /// The phone will send the whole answer when they have finished. A new sentence before that would throw it away.
    @Test func newsWaitForAnAnswerThatLostAPiece() async throws {
        let c = LiveConversation(yes), (b, r) = try await start(c)
        var v = Voice(call: r.callId)
        b.link.phone(v.piece())
        _ = v.piece()
        b.link.phone(v.piece())
        #expect(try await hint(b) { $0.isReceived == false }.turn == 1)
        await b.service.haveNews("Canlı görüntü kesildi.")
        await b.pass(30)
        #expect(await b.link.says.count == 1)
        let blob = await b.link.put(wav)
        b.link.phone(.callUtterance(CallUtterance(callId: r.callId, turn: 1, audioBlobId: blob, durationMs: 900)))
        _ = try await b.say(2)
        #expect(await b.service.state.requests.first?.request.status == .decided)
    }

    /// Whoever talks for minutes is written down meanwhile, and the call stays however long it takes.
    @Test func aLongTalkIsWrittenDownInParts() async throws {
        let c = LiveConversation(yes, isComplete: false, writes: true), (b, r) = try await start(c)
        var v = Voice(call: r.callId)
        for i in 0..<400 {
            b.link.phone(v.piece())
            b.clock.advance(1)
            if i % 40 == 0 { await b.pass(0) }
        }
        _ = try await eventually("parts") { await c.log.filter { $0 == "write" }.count >= 2 ? true : nil }
        b.link.phone(v.piece(isLast: true))
        _ = try await b.say(2)
        let log = await c.log
        #expect(log.last == "hear after parça" + String(repeating: " parça", count: log.filter { $0 == "write" }.count - 1))
        // The end alone is left to understand.
        #expect(await c.sizes.last! < 32_000 * 32)
        _ = try await eventually("no recording is left") { try temp(b).isEmpty ? true : nil }
    }

    /// `seconds` of talking, one piece per second of the clock's time.
    private func talk(_ b: Bench, _ v: inout Voice, seconds: Int) async throws {
        for i in 0..<seconds * 5 {
            b.link.phone(v.piece())
            if i % 50 == 0 { try await b.settle() }
        }
        try await b.settle()
    }
    private func inbox(_ b: Bench) async -> [String] { await b.service.state.inbox.compactMap(\.text) }

    /// Another device takes the sound away in the middle. The next recording goes on with the talk.
    @Test func aTalkThatBreaksOffGoesOn() async throws {
        let c = LiveConversation(yes, isComplete: false, writes: true), (b, r) = try await start(c)
        var v = Voice(call: r.callId)
        try await talk(b, &v, seconds: 24)
        b.link.phone(v.piece(isLast: true, isEmpty: true, isCancelled: true))
        try await b.settle()
        #expect(await b.link.says.count == 1)
        // A cough between the two takes nothing away.
        var cough = Voice(call: r.callId, take: 2)
        b.link.phone(cough.piece()); b.link.phone(cough.piece(isLast: true, isEmpty: true, isCancelled: true))
        var w = Voice(call: r.callId, take: 3)
        b.link.phone(w.piece()); b.link.phone(w.piece(isLast: true))
        _ = try await b.say(2)
        // 24 s, a second of silence and the rest.
        #expect(await c.sizes.last.map { ($0 - 44) / 32_000 } == 25)
        #expect(await inbox(b).isEmpty)
    }

    /// The phone is gone for good: the words go to the session, and nothing in them is a decision.
    @Test func aTalkReachesTheSessionWithoutThePhone() async throws {
        let c = LiveConversation(yes, isComplete: false, writes: true), (b, r) = try await start(c)
        var v = Voice(call: r.callId)
        try await talk(b, &v, seconds: 32)
        b.link.phone(.callEnd(CallEnd(callId: r.callId, reason: .failed)))
        try await b.settle()
        // The phone may still send the whole.
        #expect(await b.service.awaited == r.callId)
        let blob = try await b.link.upload(Wave.data([Int16](repeating: 900, count: 16_000 * 40)))
        b.link.phone(.callUtterance(CallUtterance(callId: r.callId, turn: 1, audioBlobId: blob, durationMs: 40_000)))
        let words = try await eventually("words") { await inbox(b).first }
        #expect(words.contains("parça parça") && words.contains("yarıda kaldı") && words.contains("onay değildir"))
        #expect(await b.service.state.requests.first?.request.status == .open)
        #expect(await b.service.awaited == nil)
    }

    /// The question is answered on the Mac meanwhile. They finish, and hear of it then.
    @Test func nobodyIsInterruptedByTheEndOfTheQuestion() async throws {
        var told = Step(text: "Tamam.", expects: .reply, heard: "Uzun uzun anlattım.")
        told.asideSoFar = "Uzun uzun anlattım."
        let c = LiveConversation(told, isComplete: false, writes: true), (b, r) = try await start(c)
        var v = Voice(call: r.callId)
        try await talk(b, &v, seconds: 24)
        let id = try #require(await b.service.state.requests.first?.request.id)
        _ = await b.service.close(id, as: .resolvedLocally)
        try await b.settle()
        #expect(await b.link.says.count == 1)
        b.link.phone(v.piece(isLast: true))
        #expect(try await b.say(2).text.contains("söylediklerini yine de ilettim"))
        #expect(await inbox(b).contains { $0.contains("Uzun uzun anlattım.") })
    }

    /// A street that sounds like a voice does not keep them waiting, but whoever goes on after a rest is heard.
    @Test func onlyNoiseEndsATalk() async throws {
        let c = LiveConversation(yes, isComplete: false, writes: false), (b, r) = try await start(c)
        var v = Voice(call: r.callId)
        for _ in 0..<320 { b.link.phone(v.piece()) }
        // Nothing understood twice, and nothing since.
        #expect(try await b.say(2).text.hasPrefix(yes.text))
        #expect(await c.log.last == "hear")
    }

    /// The answer to a question comes by itself, and nobody listens before it.
    @Test func theAnswerFollowsByItself() async throws {
        var bridge = Step(text: "Hemen bakıyorum.", expects: .reply, heard: "Buton hangi renk?")
        bridge.looks = true
        let c = LiveConversation(bridge), (b, r) = try await start(c)
        var v = Voice(call: r.callId)
        b.link.phone(v.piece()); b.link.phone(v.piece(isLast: true))
        let first = try await b.say(2)
        #expect(first.goesOn == true && first.listensLive == nil && first.expects == .reply)
        let second = try await b.say(3)
        #expect(second.text == "Buton lacivert." && second.goesOn == nil && second.listensLive == true)
    }

    /// A cough: nothing counts, and the next take is a new answer to the same text.
    @Test func aCancelledTakeIsNoAnswer() async throws {
        let c = LiveConversation(yes), (b, r) = try await start(c)
        var v = Voice(call: r.callId)
        b.link.phone(v.piece(isPause: true)); b.link.phone(v.piece(isLast: true, isEmpty: true, isCancelled: true))
        try await b.settle()
        #expect(await b.link.says.count == 1)
        #expect(await hints(b).allSatisfy { $0.isReceived == nil })
        var w = Voice(call: r.callId, take: 2)
        b.link.phone(w.piece(isPause: true)); b.link.phone(v.piece()); b.link.phone(w.piece(isLast: true, isEmpty: true))
        _ = try await b.say(2)
        #expect(await c.log == ["guess", "dropped", "guess", "guessed"])
    }

    @Test func aMissingPieceIsToldOnceAndTheRecordingCounts() async throws {
        let c = LiveConversation(yes), (b, r) = try await start(c)
        var v = Voice(call: r.callId)
        b.link.phone(v.piece()); _ = v.piece(); b.link.phone(v.piece()); b.link.phone(v.piece()); b.link.phone(v.piece(isLast: true, isEmpty: true))
        #expect(try await hint(b) { $0.isReceived != nil }.isReceived == false)
        try await b.settle()
        #expect(await hints(b).count == 1)
        #expect(await b.link.says.count == 1)
        await b.speak(r, turn: 1)
        _ = try await b.say(2)
        #expect(await c.log == ["hear"])
    }

    /// The same piece again is ignored; so is a recording that comes after the whole take.
    @Test func theFirstWholeAnswerCounts() async throws {
        let c = LiveConversation(Step(text: "Ne zaman?", expects: .reply, heard: "Sonra gönder.")), (b, r) = try await start(c)
        var v = Voice(call: r.callId)
        let first = v.piece()
        b.link.phone(first); b.link.phone(first); b.link.phone(v.piece(isPause: true)); b.link.phone(v.piece(isLast: true, isEmpty: true))
        let blob = await b.speak(r, turn: 1)
        _ = try await b.say(2)
        _ = try await eventually("the recording is deleted") { await b.link.deleted.contains(blob) ? true : nil }
        try await b.settle()
        #expect(await c.log == ["guess", "guessed"])
        #expect(await b.link.says.count == 2)
    }

    @Test func aRecordingBeatsHalfATake() async throws {
        let c = LiveConversation(yes), (b, r) = try await start(c)
        var v = Voice(call: r.callId)
        b.link.phone(v.piece(isPause: true))
        _ = try await hint(b) { $0.isComplete != nil }
        await b.speak(r, turn: 1)
        _ = try await b.say(2)
        b.link.phone(v.piece(isLast: true, isEmpty: true))
        try await b.settle()
        #expect(await c.log == ["guess", "dropped", "hear"])
        #expect(await hints(b).allSatisfy { $0.isReceived == nil })
    }

    @Test func aTakeThatStopsIsDroppedAndTheTurnStaysOpen() async throws {
        let c = LiveConversation(yes), (b, r) = try await start(c)
        var v = Voice(call: r.callId)
        b.link.phone(v.piece(isPause: true))
        _ = try await hint(b) { $0.isComplete != nil }
        await b.pass(11)
        #expect(await b.service.isGivenUp)
        #expect(await b.service.call != nil)
        b.link.phone(v.piece())
        #expect(try await hint(b) { $0.isReceived != nil }.isReceived == false)
        await b.speak(r, turn: 1)
        _ = try await b.say(2)
        #expect(await c.log == ["guess", "dropped", "hear"])
    }

    /// Hanging up right behind the last word does not lose the answer.
    @Test func lastWordsCount() async throws {
        let c = LiveConversation(yes), (b, r) = try await start(c)
        var v = Voice(call: r.callId)
        b.link.phone(v.piece()); b.link.phone(v.piece(isLast: true))
        _ = try await hint(b) { $0.isReceived == true }
        try await b.hangUp(r.callId)
        _ = try await eventually("decision") { await b.service.state.requests.first?.request.status == .decided ? true : nil }
        #expect(await c.log == ["hear"])
    }

    /// Hanging up in the middle: half an answer is none.
    @Test func halfAnAnswerIsNoneWhenTheCallEnds() async throws {
        let c = LiveConversation(yes), (b, r) = try await start(c)
        var v = Voice(call: r.callId)
        b.link.phone(v.piece(isPause: true))
        _ = try await hint(b) { $0.isComplete != nil }
        try await b.hangUp(r.callId)
        try await b.settle()
        #expect(await b.service.state.requests.first?.request.status == .open)
        #expect(await b.service.heardSoFar == nil)
    }

    /// The first piece gives the full time for an answer again.
    @Test func speakingRenewsTheTime() async throws {
        let (b, r) = try await start(LiveConversation(yes))
        let before = try #require(await b.service.call?.deadline)
        b.clock.advance(30)
        var v = Voice(call: r.callId)
        b.link.phone(v.piece())
        _ = try await eventually("later deadline") { await b.service.call.map { $0.deadline > before } == true ? true : nil }
    }

    @Test func anUnknownCallIsEndedOnce() async throws {
        let b = try await Bench()
        var v = Voice(call: "eski")
        for _ in 0..<3 { b.link.phone(v.piece()) }
        _ = try await eventually("end") { await b.link.ends.first }
        try await b.settle()
        #expect(await b.link.ends == [CallEnd(callId: "eski", reason: .failed)])
    }

    /// Heard is what was spoken before the first sound of the user, however late the end of the answer comes.
    @Test func theHeardPartEndsWhereTheUserBegan() async throws {
        let c = LiveConversation(yes), (b, r) = try await start(c)
        b.clock.advance(1.2)
        var v = Voice(call: r.callId)
        b.link.phone(v.piece(over: true))
        _ = try await eventually("piece") { await b.service.heardSoFar.flatMap { $0 > 0 ? true : nil } }
        b.clock.advance(5)
        b.link.phone(v.piece(isLast: true, over: true))
        _ = try await b.say(2)
        let over = try #require(await c.log.last).replacingOccurrences(of: "hear over ", with: "")
        #expect("Form hazır. Göndereyim mi?".hasPrefix(over) && over.count < 26, "\(over)")
    }

    private struct SaysYes: Transcriber { func transcribe(wav: URL, terms: [String]) async throws -> Heard { .text("Evet.") } }
    private struct Mute: Interpreter {
        func warmUp() async {}
        func interpret(_ turn: InterpreterTurn) async throws -> Interpretation { Interpretation(.unclear) }
        func close() async {}
    }
    /// A call in which something risky is being read out, as turn 2.
    private func readBack() async throws -> (Bench, CallRing, EraRequest) {
        let b = try await Bench { d in d.makeConversation = { r, _, _, _ in RequestConversation(request: r, transcriber: SaysYes(), interpreter: Mute()) } }
        let q = try await b.request(.call, risk: .high)
        await b.pass(30)
        let r = try await b.ring()
        b.link.phone(.callAnswer(CallRef(callId: r.callId)))
        _ = try await b.say(1)
        b.clock.advance(20)
        await b.speak(r, turn: 1)
        #expect(try await b.say(2).expects == .confirmation)
        return (b, r, q)
    }
    private func whole(_ b: Bench, _ r: CallRing, heard: Int? = nil) async {
        let blob = await b.link.put(wav)
        b.link.phone(.callUtterance(CallUtterance(callId: r.callId, turn: 2, audioBlobId: blob, durationMs: 1000, interrupts: true, heardChars: heard)))
    }

    /// The recording comes seconds after the piece that was missed. Nobody has heard more of the read-back by then.
    @Test(arguments: [0.5, 3, 6, 12]) func anEarlyYesStaysEarlyWhenTheRecordingComesLate(after: Double) async throws {
        let (b, r, q) = try await readBack()
        b.clock.advance(1)
        var v = Voice(call: r.callId)
        b.link.phone(v.piece(over: true, turn: 2))
        _ = try await eventually("piece") { await b.service.heardSoFar.flatMap { $0 > 0 ? true : nil } }
        if after < 10 {
            _ = v.piece(over: true, turn: 2)
            b.link.phone(v.piece(over: true, turn: 2))
            _ = try await hint(b) { $0.isReceived == false }
            b.clock.advance(after)
        } else {
            // The rest never comes.
            await b.pass(after)
        }
        await whole(b, r)
        #expect(try await b.say(3).resumes == true)
        #expect(await b.status(q.id) == .open)
    }

    /// A noise whose pieces did not all arrive: the text stood still all the same.
    @Test func theTextStandsStillDuringASpoiltNoise() async throws {
        let (b, r, q) = try await readBack()
        b.clock.advance(1)
        var v = Voice(call: r.callId)
        b.link.phone(v.piece(over: true, turn: 2)); _ = v.piece(turn: 2); b.link.phone(v.piece(over: true, turn: 2))
        _ = try await hint(b) { $0.isReceived == false }
        b.clock.advance(5)
        b.link.phone(v.piece(isLast: true, isEmpty: true, isCancelled: true, over: true, turn: 2))
        try await b.settle()
        var w = Voice(call: r.callId, take: 2)
        b.link.phone(w.piece(over: true, turn: 2)); b.link.phone(w.piece(isLast: true, over: true, turn: 2))
        #expect(try await b.say(3).resumes == true)
        #expect(await b.status(q.id) == .open)
    }

    /// The phone knows it best, also when its pieces were held up on the way.
    @Test func whatThePhoneSaysAboutTheHeardPartCounts() async throws {
        for (heard, isYes) in [(20, false), (500, true)] {
            let (b, r, q) = try await readBack()
            b.clock.advance(isYes ? 0.2 : 9)
            var v = Voice(call: r.callId)
            guard case .callAudio(var p) = v.piece(isLast: true, over: true, turn: 2) else { return }
            p.heardChars = heard
            b.link.phone(.callAudio(p))
            #expect(try await b.say(3).resumes == (isYes ? nil : true))
            #expect(await b.status(q.id) == (isYes ? .decided : .open))
        }
        let (b, r, q) = try await readBack()
        b.clock.advance(9)
        await whole(b, r, heard: -1)
        #expect(try await b.say(3).resumes == true)
        #expect(await b.status(q.id) == .open)
        // "Can you say that again?" after an early yes that was lost: the read-back was never heard to its end.
        b.clock.advance(5)
        var v = Voice(call: r.callId)
        guard case .callAudio(var p) = v.piece(isLast: true, turn: 3) else { return }
        p.heardChars = 20
        b.link.phone(.callAudio(p))
        #expect(try await b.say(4).resumes == true)
        #expect(await b.status(q.id) == .open)
    }

    @Test func soundIsMadeAheadAndTheLogHoldsNoWords() async throws {
        let speaker = AheadSpeaker(), c = LiveConversation(yes), (b, r) = try await start(c, speaker: speaker)
        _ = try await eventually("likely replies") { speaker.ahead.suffix(2) == ["Göndermiyorum.", "Gönderiyorum."] ? true : nil }
        var v = Voice(call: r.callId)
        b.link.phone(v.piece(isPause: true))
        _ = try await eventually("reply") { speaker.ahead.last == yes.text ? true : nil }
        b.link.phone(v.piece(isLast: true, isEmpty: true))
        _ = try await b.say(2)
        _ = try await eventually("sound") { await b.service.times[2]?.soundMs }
        b.link.phone(.callStats(CallStats(callId: r.callId, turn: 2, waitMs: 900, silenceMs: 500, gaps: 1, gapMs: 40, holds: 1, falseHolds: 1)))
        let line = try await eventually("line") { try String(contentsOf: b.home.log, encoding: .utf8).split(separator: "\n").first { $0.contains("turn 2:") } }
        for part in ["live, understood ahead", "waited 900 ms", "silence 500 ms", "transcription 200 ms", "understanding 3 ms", "gaps 1 (40 ms)", "false 1"] { #expect(line.contains(part), "\(line)") }
        #expect(!line.contains("Evet") && !line.contains("gönder"))
    }
}

private extension Service {
    var awaited: String? { unfinished?.callId }
    var isGivenUp: Bool { recording?.phase == .abandoned }
}
