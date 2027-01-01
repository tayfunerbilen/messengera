import EraCore
import Foundation
import Testing
@testable import EraMessenger

@Suite struct CallMachineTests {
    typealias Effect = CallMachine.Effect
    let ring = CallRing(callId: "11111111-1111-4111-8111-111111111111", requestId: "r", sessionId: "s", callerName: "Fatura", hasImages: false, expiresAt: 31_000)

    func say(_ turn: Int, _ expects: CallSay.Expects = .reply, _ text: String = "Göndereyim mi?") -> CallMachine.Event {
        .say(CallSay(callId: ring.callId, requestId: ring.requestId, turn: turn, text: text, expects: expects))
    }
    func end(_ r: CallEnd.Reason) -> Effect { .send(.callEnd(CallEnd(callId: ring.callId, reason: r))) }

    /// Answered, audio running, first sentence being spoken.
    func talking(_ expects: CallSay.Expects = .reply) -> CallMachine {
        var m = CallMachine()
        _ = m.handle(.ring(ring, mustReport: true), now: 1000)
        _ = m.handle(.answered, now: 2000)
        _ = m.handle(.audioActivated, now: 2100)
        _ = m.handle(say(1, expects), now: 2200)
        return m
    }
    func speechId(_ m: CallMachine) -> Int { m.active?.speechId ?? -1 }

    // MARK: Ringing

    @Test func sameCallFromPushAndRelayRingsOnce() {
        var m = CallMachine()
        let first = m.handle(.ring(ring, mustReport: nil), now: 1000)
        let id = CallMachine.uuid(for: ring.callId)
        #expect(first == [.report(id, ring), .connect, .schedule(.ring, seconds: 30)])
        // iOS wants every push reported; the same UUID makes it a no-op there.
        #expect(m.handle(.ring(ring, mustReport: true), now: 1100) == [.report(id, ring)])
        #expect(m.handle(.ring(ring, mustReport: false), now: 1100) == [])
        #expect(m.handle(.ring(ring, mustReport: nil), now: 1100) == [])
    }

    @Test func pushAfterTheEndIsReportedAndEndedAtOnce() {
        var m = CallMachine()
        #expect(m.handle(.macEnded(CallEnd(callId: ring.callId, reason: .answeredOnMac))) == [])
        #expect(m.handle(.ring(ring, mustReport: true), now: 1000) == [.reportAndEnd(CallMachine.uuid(for: ring.callId), ring)])
        #expect(m.active == nil)
    }

    @Test func expiredAndUnreadablePushesAreReportedAndEnded() {
        var m = CallMachine()
        #expect(m.handle(.ring(ring, mustReport: true), now: 91_000) == [.reportAndEnd(CallMachine.uuid(for: ring.callId), ring)])
        #expect(m.handle(.ring(ring, mustReport: nil), now: 91_000) == [])
        let fx = m.handle(.unreadablePush(mustReport: true))
        guard case .reportAndEnd(_, nil) = fx.first, fx.count == 1 else { Issue.record("\(fx)"); return }
        #expect(m.handle(.unreadablePush(mustReport: false)) == [])
        #expect(m.active == nil)
    }

    @Test func aPhoneWhoseClockIsAheadRingsToo() {
        var m = CallMachine()
        #expect(m.handle(.ring(ring, mustReport: nil), now: 60_000).last == .schedule(.ring, seconds: 20), "long enough to answer")
        #expect(m.active?.phase == .ringing)
    }

    @Test func secondCallerGetsBusy() {
        var m = talking()
        var other = ring
        other.callId = "22222222-2222-4222-8222-222222222222"
        #expect(m.handle(.ring(other, mustReport: true), now: 3000) ==
            [.reportAndEnd(CallMachine.uuid(for: other.callId), other), .send(.callEnd(CallEnd(callId: other.callId, reason: .busy)))])
        #expect(m.active?.ring == ring)
    }

    @Test(arguments: [(true, CallEnd.Reason.filtered), (false, .failed)])
    func refusedReportReachesTheMac(filtered: Bool, reason: CallEnd.Reason) {
        var m = CallMachine()
        _ = m.handle(.ring(ring, mustReport: true), now: 1000)
        #expect(m.handle(.reportFailed(callId: ring.callId, filtered: filtered)).contains(end(reason)))
        #expect(m.active == nil)
    }

    @Test func declineHangUpAndTimeoutAreDifferentAndNeverDecisions() {
        var m = CallMachine()
        _ = m.handle(.ring(ring, mustReport: true), now: 1000)
        _ = m.handle(.reported(callId: ring.callId), now: 1100)
        var n = m
        let declined = m.handle(.userEnded, now: 2100), missed = n.handle(.timer(.ring))
        #expect(declined.contains(end(.declined)))
        #expect(missed.contains(end(.unanswered)))
        #expect(missed.contains(.endInCallKit(CallMachine.uuid(for: ring.callId), .unanswered)))
        var t = talking()
        #expect(t.handle(.userEnded).contains(end(.hungUp)))
        for fx in declined + missed { if case .send(.decision) = fx { Issue.record("decision sent") } }
    }

    @Test func anEndRightAfterTheReportIsNotADecline() {
        var ringing = CallMachine()
        _ = ringing.handle(.ring(ring, mustReport: true), now: 1000)
        var early = ringing
        let before = early.handle(.userEnded, now: 9000)
        #expect(before.contains(end(.failed)) && !before.contains(end(.declined)), "ended before CallKit accepted it")
        #expect(early.active == nil)

        #expect(ringing.handle(.reported(callId: "other"), now: 1050) == [])
        _ = ringing.handle(.reported(callId: ring.callId), now: 1100)
        var atOnce = ringing
        #expect(atOnce.handle(.userEnded, now: 2099).contains(end(.failed)))
        #expect(ringing.handle(.userEnded, now: 2100).contains(end(.declined)))
    }

    @Test func stableUUIDForAnyCallId() {
        #expect(CallMachine.uuid(for: ring.callId).uuidString.lowercased() == ring.callId)
        #expect(CallMachine.uuid(for: "call-7") == CallMachine.uuid(for: "call-7"))
        #expect(CallMachine.uuid(for: "call-7") != CallMachine.uuid(for: "call-8"))
    }

    // MARK: Conversation

    @Test func firstSentenceWaitsForAudio() {
        var m = CallMachine()
        _ = m.handle(.ring(ring, mustReport: true), now: 1000)
        let fx = m.handle(.answered, now: 2000)
        #expect(fx.contains(.connect) && fx.contains(.send(.callAnswer(CallRef(callId: ring.callId)))))
        #expect(!m.handle(say(1)).contains { if case .speak = $0 { true } else { false } })
        #expect(m.handle(.audioActivated) == [.cancel(.audio), .startAudio, .speak(id: 1, "Göndereyim mi?")])
    }

    @Test func fullTurn() {
        var m = talking()
        #expect(m.handle(.speechFinished(id: speechId(m))) == [.listen(noSpeechSeconds: 12)])
        #expect(m.active?.phase == .listening)
        let wav = Data([1, 2])
        let sent = m.handle(.utterance(wav, durationMs: 900))
        #expect(sent.contains(.upload(callId: ring.callId, turn: 1, wav, durationMs: 900)))
        #expect(m.active?.phase == .waiting)
        // A quiet sound, never words, until the answer comes.
        #expect(m.handle(.timer(.thinking)) == [.think])
        #expect(m.active?.say?.turn == 1 && m.active?.isThinking == true)
        #expect(m.handle(say(2, .confirmation, "Onaylıyor musun?")).last == .speak(id: 2, "Onaylıyor musun?"))
        #expect(m.active?.isThinking == false)
        #expect(m.active?.say?.turn == 2)
    }

    /// "Hemen bakıyorum." Nobody listens after it, and the answer waits for its end.
    @Test func theAnswerFollowsWithoutListening() {
        var m = talking()
        _ = m.handle(.speechFinished(id: speechId(m)))
        _ = m.handle(.utterance(Data([1]), durationMs: 900))
        _ = m.handle(.say(CallSay(callId: ring.callId, requestId: ring.requestId, turn: 2, text: "Hemen bakıyorum.", expects: .reply, goesOn: true)))
        #expect(m.active?.mayBeCutShort == false)
        var quick = m
        #expect(m.handle(.speechFinished(id: speechId(m))) == [.think, .schedule(.reply, seconds: CallMachine.lookWait)])
        #expect(m.active?.phase == .waiting && m.active?.isThinking == true)
        #expect(m.handle(say(3, .reply, "Beş tane var.")).contains(.speak(id: speechId(m), "Beş tane var.")))
        // Quicker than the sentence before it.
        #expect(!quick.handle(say(3, .reply, "Beş tane var.")).contains(.stopSpeech))
        #expect(quick.handle(.speechFinished(id: speechId(quick))).contains(.speak(id: speechId(quick), "Beş tane var.")))
    }

    /// Who mutes takes a short answer back, not the minutes before it.
    @Test(arguments: [(5, false), (60, true)]) func mutedWordsCountWhenTheyWereMany(seconds: Int64, isSent: Bool) {
        var m = talking()
        _ = m.handle(.speechFinished(id: speechId(m)), now: 1_000)
        _ = m.handle(.speechStarted, now: 2_000)
        _ = m.handle(.muted(true), now: 2_000 + seconds * 1_000)
        let fx = m.handle(.userEnded, now: 200_000)
        #expect((fx.first == .uploadLastWords(callId: ring.callId, turn: 1, interrupts: false)) == isSent)
    }

    /// The Mac gave up while they were talking. It still gets the words.
    @Test func wordsAreSentWhenTheMacEndsTheCall() {
        var m = talking()
        _ = m.handle(.speechFinished(id: speechId(m)))
        _ = m.handle(.speechStarted)
        #expect(m.handle(.macEnded(CallEnd(callId: ring.callId, reason: .failed))).first == .uploadLastWords(callId: ring.callId, turn: 1, interrupts: false))
    }

    @Test func oldTurnsAndOtherCallsAreIgnored() {
        var m = talking()
        _ = m.handle(say(3))
        #expect(m.handle(say(2)) == [])
        #expect(m.handle(say(3)) == [])
        #expect(m.handle(.say(CallSay(callId: "x", requestId: "r", turn: 9, text: "", expects: .reply))) == [])
        #expect(m.handle(.speechFinished(id: 1)) == [], "the end of an interrupted sentence must not open the microphone")
    }

    @Test func skippingSpeechOpensTheMicrophone() {
        var m = talking()
        #expect(m.handle(.skipSpeech) == [.stopSpeech, .listen(noSpeechSeconds: 12)])
    }

    @Test func screenApprovalDoesNotListen() {
        var m = talking(.screenApproval)
        #expect(m.handle(.speechFinished(id: speechId(m))) == [])
        #expect(m.active?.phase == .screen)
    }

    @Test func goodbyeIsSpokenToTheEnd() {
        var m = talking(.nothing)
        #expect(m.handle(.macEnded(CallEnd(callId: ring.callId, reason: .finished))) == [.cancel(.farewell), .schedule(.giveUp, seconds: 60)])
        #expect(m.active != nil)
        let fx = m.handle(.speechFinished(id: speechId(m)))
        #expect(m.active == nil)
        #expect(fx.contains(.endInCallKit(CallMachine.uuid(for: ring.callId), .remote)))
        #expect(!fx.contains(end(.finished)), "the Mac ended it, no need to tell it")
    }

    @Test func nextRequestContinuesAfterACommit() {
        var m = talking(.nothing)
        #expect(!m.handle(say(2)).contains(.stopSpeech))
        #expect(m.handle(.speechFinished(id: speechId(m))) == [.speak(id: 2, "Göndereyim mi?")])
    }

    @Test func silenceIsAskedTwiceAndThenHangsUpWithoutADecision() {
        var m = talking()
        _ = m.handle(.speechFinished(id: speechId(m)))
        for _ in 0..<2 {
            _ = m.handle(.silence)
            #expect(m.handle(.speechFinished(id: speechId(m))) == [.listen(noSpeechSeconds: 12)])
        }
        _ = m.handle(.silence)
        let fx = m.handle(.speechFinished(id: speechId(m)))
        #expect(fx.contains(end(.hungUp)))
        #expect(m.active == nil)
    }

    @Test func whoeverWatchesMayBeSilent() {
        func live(_ number: Int, _ state: CallLive.State, of call: String? = nil) -> CallMachine.Event { .live(CallLive(callId: call ?? ring.callId, number: number, state: state, stream: "s\(number)")) }
        var m = talking()
        _ = m.handle(.speechFinished(id: speechId(m)))
        let id = m.active!.uuid
        #expect(m.handle(live(3, .on)) == [.cancel(.live), .live(id, ring, isOn: true), .listen(noSpeechSeconds: 300, isQuiet: true)])
        for _ in 1...3 { #expect(m.handle(.silence) == [.listen(noSpeechSeconds: 300, isQuiet: true)]) }
        var gone = m
        #expect(gone.handle(.silence).contains { if case .speak = $0 { true } else { false } }, "the Mac would have ended it long ago")
        #expect(gone.handle(.speechFinished(id: speechId(gone))).contains(end(.hungUp)))
        _ = m.handle(say(2))
        _ = m.handle(.speechFinished(id: speechId(m)))
        for _ in 1...3 { #expect(m.handle(.silence) == [.listen(noSpeechSeconds: 300, isQuiet: true)]) }
        #expect(m.handle(live(3, .off)) == [] && m.handle(live(2, .off)) == [] && m.handle(live(9, .off, of: "another")) == [], "old, or of another call")
        #expect(m.active?.isLive == true)
        // Nobody restarts the recording of somebody who is speaking.
        _ = m.handle(.speechStarted)
        #expect(m.handle(live(4, .off)) == [.cancel(.live), .live(id, ring, isOn: false)])
        _ = m.handle(.silence)
        #expect(m.active?.phase == .speaking, "silence means something again")
    }

    @Test func theButtonOfTheLivePictureTellsTheMac() {
        func show(_ isOn: Bool) -> Effect { .send(.callShow(CallShow(callId: ring.callId, isWanted: isOn))) }
        var m = talking()
        _ = m.handle(.live(CallLive(callId: ring.callId, number: 1, state: .on, stream: "a")))
        #expect(m.handle(.showLive(false)).first == show(false))
        #expect(m.active?.wantsLive == false && m.handle(.showLive(false)) == [])
        _ = m.handle(.live(CallLive(callId: ring.callId, number: 2, state: .off)))
        #expect(m.handle(.showLive(true)) == [show(true), .schedule(.live, seconds: 12)])
        #expect(m.active?.wantsLive == true && m.active?.isLive == false, "on its way")
        _ = m.handle(.timer(.live))
        #expect(m.active?.wantsLive == false, "the Mac has not answered")
    }

    /// Off and on again before the Mac has answered: its "off" belongs to the first press.
    @Test func theNewestPressCounts() {
        func live(_ number: Int, _ state: CallLive.State) -> CallMachine.Event { .live(CallLive(callId: ring.callId, number: number, state: state, stream: "s\(number)")) }
        var m = talking()
        _ = m.handle(live(1, .on))
        _ = m.handle(.showLive(false))
        _ = m.handle(.showLive(true))
        #expect(!m.handle(live(2, .off)).contains(.cancel(.live)))
        #expect(m.active?.wantsLive == true && m.active?.isLive == false)
        var silent = m
        _ = silent.handle(.timer(.live))
        #expect(silent.active?.wantsLive == false)
        #expect(m.handle(live(3, .on)).contains(.cancel(.live)) && m.active?.isLive == true)
        _ = m.handle(.showLive(false))
        _ = m.handle(.showLive(true))
        _ = m.handle(live(4, .failed))
        #expect(m.active?.wantsLive == false, "that is an answer to both")
    }

    /// The Mac tells at the beginning what it could show. That is a button and nothing else.
    @Test func whatCouldBeShownChangesNothing() {
        let source = LiveSource(kind: .simulator, name: "Kargo")
        for hasImages in [false, true] {
            var m = CallMachine(), r = ring
            r.hasImages = hasImages
            _ = m.handle(.ring(r, mustReport: true), now: 1000)
            _ = m.handle(.answered, now: 2000)
            #expect(m.handle(.live(CallLive(callId: r.callId, number: 1, state: .off, source: source))) == [.cancel(.live)])
            #expect(m.active?.wantsLive == false && m.active?.live?.source == source)
            #expect(m.handle(.showLive(true)) == [.send(.callShow(CallShow(callId: r.callId, isWanted: true))), .schedule(.live, seconds: 12)])
            #expect(m.active?.wantsLive == true)
        }
    }

    /// It rang with a picture: the place for it is there from the first moment.
    @Test func aCallThatRingsWithAPictureWaitsForIt() {
        var m = CallMachine(), r = ring
        r.hasImages = true
        _ = m.handle(.ring(r, mustReport: true), now: 1000)
        #expect(m.active?.wantsLive == false)
        #expect(m.handle(.answered, now: 2000).last == .schedule(.live, seconds: 12))
        #expect(m.active?.wantsLive == true && m.active?.isLive == false)
        #expect(m.handle(.live(CallLive(callId: r.callId, number: 1, state: .failed))) == [.cancel(.live)])
        #expect(m.active?.wantsLive == false)
    }

    @Test func failedUploadListensAgain() {
        var m = talking()
        _ = m.handle(.speechFinished(id: speechId(m)))
        _ = m.handle(.utterance(Data(), durationMs: 1))
        #expect(m.handle(.uploadFailed(turn: 0)) == [])
        #expect(m.handle(.uploadFailed(turn: 1)).contains { if case .speak = $0 { true } else { false } })
        #expect(m.handle(.speechFinished(id: speechId(m))) == [.listen(noSpeechSeconds: 12)])
    }

    @Test func tapStopsSpeechAndMicrophone() {
        var m = talking()
        #expect(m.handle(.tapped) == [.stopSpeech, .schedule(.thinking, seconds: 0.7), .schedule(.reply, seconds: 45)])
        m = talking()
        _ = m.handle(.speechFinished(id: speechId(m)))
        #expect(m.handle(.tapped).first == .stopListening)
        #expect(m.handle(.utterance(Data(), durationMs: 1)) == [], "a recording cut off by a tap is not sent")
        _ = m.handle(.tapRefused("Olmadı"))
        #expect(m.active?.phase == .screen)
        #expect(m.active?.notice == "Olmadı")
    }

    // MARK: Trouble

    @Test func missingAudioActivationEndsTheCallAndPointsToTheScreen() {
        var m = CallMachine()
        _ = m.handle(.ring(ring, mustReport: true), now: 1000)
        #expect(m.handle(.answered).contains(.schedule(.audio, seconds: 5)))
        let fx = m.handle(.timer(.audio))
        #expect(fx.contains(end(.failed)))
        guard case .ended(let s) = fx.last else { Issue.record("no summary"); return }
        #expect(s.notice == CallMachine.noAudio)
        var ok = talking()
        #expect(ok.handle(.timer(.audio)) == [], "a late timer must not end a call with sound")
    }

    @Test func unreachableMacIsSaidAndEndsLater() {
        var m = CallMachine()
        _ = m.handle(.ring(ring, mustReport: true), now: 1000)
        _ = m.handle(.answered)
        _ = m.handle(.audioActivated)
        #expect(m.handle(.timer(.firstSay)).contains { if case .speak = $0 { true } else { false } })
        #expect(m.active?.isMacSilent == true)
        var recovered = m
        #expect(recovered.handle(say(1)).contains(.cancel(.giveUp)))
        #expect(recovered.active?.isMacSilent == false)
        #expect(m.handle(.timer(.giveUp)).contains(end(.failed)))
    }

    @Test func interruptionRepeatsWhatWasLost() {
        var m = talking()
        _ = m.handle(.audioInterrupted)
        #expect(m.handle(.audioResumed) == [.speak(id: 2, "Göndereyim mi?")])
        _ = m.handle(.speechFinished(id: 2))
        _ = m.handle(.audioInterrupted)
        #expect(m.handle(.audioActivated) == [.cancel(.audio), .startAudio, .listen(noSpeechSeconds: 12)])
    }

    @Test func anAnswerCutOffByTheAudioIsAskedForAgain() {
        var m = talking()
        _ = m.handle(.speechFinished(id: speechId(m)))
        #expect(m.handle(.speechStarted) == [])
        #expect(m.handle(.audioResumed) == [.speak(id: 2, "Ses kesildi, tekrar söyler misin?")])
        #expect(m.handle(.speechFinished(id: 2)) == [.listen(noSpeechSeconds: 12)])
        #expect(m.handle(.audioResumed) == [.listen(noSpeechSeconds: 12)], "nothing was said since")
    }

    @Test func sentenceDuringAnInterruptionIsNotLost() {
        var m = talking()
        _ = m.handle(.speechFinished(id: speechId(m)))
        _ = m.handle(.utterance(Data(), durationMs: 1))
        _ = m.handle(.audioInterrupted)
        _ = m.handle(say(2, .reply, "Duydun mu?"))
        #expect(m.handle(.audioResumed) == [.speak(id: 2, "Duydun mu?")])
    }

    @Test func noMicrophoneIsSaidAndTheCallEnds() {
        var m = talking()
        _ = m.handle(.speechFinished(id: speechId(m)))
        #expect(m.handle(.microphoneDenied) == [.speak(id: 2, "Mikrofon izni kapalı olduğu için seni duyamıyorum. Şimdilik kapatıyorum, sohbetten yazabilirsin.")])
        #expect(m.active?.notice != nil)
        let fx = m.handle(.speechFinished(id: 2))
        #expect(fx.contains(end(.hungUp)) && m.active == nil)
        guard case .ended(let s) = fx.last else { Issue.record("no summary"); return }
        #expect(s.notice == "Mikrofon kapalı")
    }

    // MARK: Calling back

    var request: Effect { .send(.callRequest(CallRequest(callId: ring.callId, sessionId: ring.sessionId, requestId: ring.requestId))) }

    /// Called to see something: the wish goes out with the first sentence, when there is a call at the Mac.
    @Test func aVideoCallAsksForThePicture() {
        var m = CallMachine()
        let ring = CallRing(callId: "v", requestId: "", sessionId: "s", callerName: "S", hasImages: true, expiresAt: .max)
        _ = m.handle(.dial(ring, talks: true, isVideo: true), now: 1000)
        let asks = { (fx: [CallMachine.Effect]) in fx.contains(.send(.callShow(CallShow(callId: "v", isWanted: true)))) }
        #expect(!asks(m.handle(.dialed, now: 1100)) && m.active?.wantsLive == true)
        _ = m.handle(.audioActivated, now: 1200)
        #expect(asks(m.handle(.say(CallSay(callId: "v", requestId: "", turn: 1, text: "Efendim?", expects: .reply)), now: 2000)))
        // The Mac offers the picture before it has read the wish.
        _ = m.handle(.live(CallLive(callId: "v", number: 1, state: .off)), now: 2100)
        #expect(m.active?.wantsLive == true)
        _ = m.handle(.live(CallLive(callId: "v", number: 2, state: .on, stream: "x")), now: 2600)
        #expect(m.active?.isLive == true)
        #expect(!asks(m.handle(.say(CallSay(callId: "v", requestId: "", turn: 2, text: "Bak.", expects: .reply)), now: 3000)))
    }

    @Test func aCallToTheMacConnectsWithTheFirstSentence() {
        var m = CallMachine()
        let id = CallMachine.uuid(for: ring.callId)
        #expect(m.handle(.dial(ring, talks: false), now: 1000) == [.startInCallKit(id, ring), .connect, .schedule(.firstSay, seconds: 15)])
        #expect(m.handle(.dialed, now: 1100).contains(request))
        #expect(m.handle(.dialed, now: 1200) == [], "asked only once")
        _ = m.handle(.audioActivated, now: 1300)
        #expect(m.active?.connectedAt == nil)
        let fx = m.handle(say(1), now: 5000)
        #expect(fx.contains(.connectedInCallKit(id)) && fx.contains(.cancel(.firstSay)))
        #expect(m.active?.connectedAt == 5000)
        guard case .ended(let s) = m.handle(.userEnded, now: 17_900).last else { Issue.record("no summary"); return }
        #expect(s.isOutgoing && s.seconds == 12 && s.startedAt == 1000 && s.notice == nil)
    }

    @Test func aMacThatDoesNotAnswerEndsTheCall() {
        var m = CallMachine()
        _ = m.handle(.dial(ring, talks: false), now: 1000)
        _ = m.handle(.dialed, now: 1100)
        _ = m.handle(.audioActivated, now: 1300)
        let fx = m.handle(.timer(.firstSay), now: 16_100)
        // The Mac may have begun meanwhile.
        #expect(fx.contains(end(.failed)))
        guard case .ended(let s) = fx.last else { Issue.record("no summary"); return }
        #expect(s.notice == CallMachine.unreachable && s.seconds == nil)
        #expect(m.active == nil)
    }

    @Test func aCallThatCallKitNeverStartsEndsToo() {
        var m = CallMachine()
        _ = m.handle(.dial(ring, talks: false), now: 1000)
        let fx = m.handle(.timer(.firstSay), now: 16_100)
        #expect(m.active == nil && !fx.contains { if case .send = $0 { true } else { false } }, "the Mac never heard of it")
    }

    /// Another call can take the sound away for good.
    @Test func aGoodbyeThatIsNeverSpokenEndsTheCall() {
        var m = talking()
        #expect(m.handle(.macEnded(CallEnd(callId: ring.callId, reason: .finished))).contains(.schedule(.giveUp, seconds: 60)))
        _ = m.handle(.audioInterrupted)
        #expect(m.active != nil)
        let fx = m.handle(.timer(.giveUp))
        guard case .ended(let s) = fx.last else { Issue.record("no summary"); return }
        #expect(m.active == nil && s.reason == .finished && s.notice == nil)
    }

    /// The Mac has not hung up yet, and it hears nothing of the sound that is gone.
    @Test func aGoodbyeCutOffForGoodEndsTheCall() {
        var m = talking(.nothing)
        #expect(m.handle(.audioInterrupted) == [.schedule(.farewell, seconds: 60)])
        var back = m
        #expect(back.handle(.audioResumed) == [.cancel(.farewell), .speak(id: 2, "Göndereyim mi?")])
        #expect(m.handle(.timer(.farewell)).contains(end(.finished)) && m.active == nil)

        // The sentence comes only when the sound is already gone.
        var late = talking()
        #expect(late.handle(.audioInterrupted) == [])
        #expect(late.handle(say(2, .nothing, "Görüşürüz.")).last == .schedule(.farewell, seconds: 60))
        #expect(late.handle(.timer(.farewell)).contains(end(.finished)) && late.active == nil)
    }

    @Test(arguments: [(CallEnd.Reason.finished, "Bu soru artık açık değil."), (.busy, "Mac'in şu an başka bir aramada.")])
    func theMacMayRefuse(reason: CallEnd.Reason, text: String) {
        var m = CallMachine()
        _ = m.handle(.dial(ring, talks: false), now: 1000)
        _ = m.handle(.dialed, now: 1100)
        guard case .ended(let s) = m.handle(.macEnded(CallEnd(callId: ring.callId, reason: reason)), now: 1200).last else { Issue.record("no summary"); return }
        #expect(s.notice == text)
    }

    @Test func aRingWhileDialingGivesWay() {
        var m = CallMachine(), other = ring
        _ = m.handle(.dial(ring, talks: false), now: 1000)
        other.callId = "22222222-2222-4222-8222-222222222222"
        #expect(m.handle(.ring(other, mustReport: nil), now: 1100) == [.send(.callEnd(CallEnd(callId: other.callId, reason: .busy)))])
        #expect(m.handle(.dial(other, talks: false), now: 1200) == [] && m.active?.ring == ring)
        // Given up before CallKit even started it: the Mac never heard of it, and nobody declined anything.
        #expect(!m.handle(.userEnded, now: 1300).contains { if case .send = $0 { true } else { false } })
    }

    /// The Mac decides what comes up first, so the question on the phone is only named when nothing else may be said.
    @Test func aCallToSaySomethingNamesNoRequest() {
        var m = CallMachine()
        _ = m.handle(.dial(ring, talks: true), now: 1000)
        #expect(m.handle(.dialed, now: 1100).contains(.send(.callRequest(CallRequest(callId: ring.callId, sessionId: "s")))))
        var free = ring
        free.requestId = ""
        m = CallMachine()
        _ = m.handle(.dial(free, talks: true), now: 1000)
        #expect(m.handle(.dialed, now: 1100).contains(.send(.callRequest(CallRequest(callId: ring.callId, sessionId: "s")))))
        guard case .ended(let s) = m.handle(.macEnded(CallEnd(callId: ring.callId, reason: .finished)), now: 1200).last else { Issue.record("no summary"); return }
        #expect(s.notice == "Bu sohbet artık açık değil.")
    }

    // MARK: Hanging up

    private func lastWords(_ fx: [Effect]) -> Effect? { fx.first { if case .uploadLastWords = $0 { true } else { false } } }

    @Test func wordsBeforeTheHangUpStillCount() {
        var m = talking()
        _ = m.handle(.speechFinished(id: speechId(m)))
        var silent = m
        #expect(lastWords(silent.handle(.userEnded)) == nil, "nothing was said")
        _ = m.handle(.speechStarted)
        var muted = m
        _ = muted.handle(.muted(true))
        #expect(lastWords(muted.handle(.userEnded)) == nil)
        let fx = m.handle(.userEnded)
        // Before the sound stops, or the recording is gone.
        #expect(fx.first == .uploadLastWords(callId: ring.callId, turn: 1, interrupts: false) && fx.contains(end(.hungUp)))
    }

    @Test func lastWordsOverThePhonesVoiceAreMarked() {
        var m = talking()
        _ = m.handle(.cutIn(id: speechId(m)))
        #expect(m.handle(.userEnded).first == .uploadLastWords(callId: ring.callId, turn: 1, interrupts: true))
    }

    // MARK: Thinking

    /// The answer is on its way.
    func waiting() -> CallMachine {
        var m = talking()
        _ = m.handle(.speechFinished(id: speechId(m)))
        _ = m.handle(.utterance(Data(), durationMs: 1))
        return m
    }

    @Test func thinkingGoesOnAfterTheExcuse() {
        var m = waiting()
        _ = m.handle(.timer(.thinking))
        let fx = m.handle(.timer(.reply))
        #expect(fx.first == .stopThinking && fx.contains(.schedule(.giveUp, seconds: 60)))
        #expect(m.handle(.speechFinished(id: speechId(m))) == [.think])
        var gone = m
        #expect(gone.handle(.timer(.giveUp)).contains(end(.failed)) && gone.active == nil)
        #expect(m.handle(say(2)).contains(.cancel(.giveUp)) && m.active?.notice == nil)
    }

    @Test func aLostRecordingIsNotAMacThatIsGone() {
        var m = waiting()
        _ = m.handle(.timer(.reply))
        #expect(m.handle(.uploadFailed(turn: 1)).contains(.cancel(.giveUp)))
        #expect(m.active?.isMacSilent == false && m.active?.notice == nil)
        _ = m.handle(.speechFinished(id: speechId(m)))
        #expect(m.handle(.utterance(Data(), durationMs: 1)).contains(.cancel(.giveUp)))
    }

    @Test func thinkingWaitsForTheSound() {
        var m = waiting()
        _ = m.handle(.audioInterrupted)
        #expect(m.handle(.timer(.thinking)) == [])
        #expect(m.handle(.audioResumed) == [.think])
        #expect(m.handle(.tapped).contains(.think), "the Mac still thinks after a tap")
    }

    @Test func aRefusedTapShowsThatTheMacIsThere() {
        var m = waiting()
        _ = m.handle(.timer(.reply))
        #expect(m.handle(.tapRefused("Olmadı")).contains(.cancel(.giveUp)))
        #expect(m.active?.phase == .screen && m.active?.isMacSilent == false)
    }

    /// The first sentence can be there before the sound, and so can a tap on the card.
    @Test func aTapBeforeTheSoundLosesNoSentence() {
        var m = CallMachine()
        _ = m.handle(.ring(ring, mustReport: true), now: 1000)
        _ = m.handle(.answered, now: 2000)
        _ = m.handle(say(1), now: 2100)
        #expect(m.handle(.tapped, now: 2200) == [])
        #expect(m.handle(.audioActivated, now: 2300).last == .speak(id: 1, "Göndereyim mi?"))
    }

    @Test func theToneOfTheOtherPhoneNeedsTheMacAndTheSound() {
        func dialed() -> CallMachine {
            var m = CallMachine()
            _ = m.handle(.dial(ring, talks: true), now: 1000)
            _ = m.handle(.dialed, now: 1100)
            return m
        }
        var m = dialed()
        #expect(m.handle(.audioActivated) == [.cancel(.audio), .startAudio], "nobody rings anywhere yet")
        #expect(m.handle(.macReached) == [.ringBack])
        #expect(m.handle(.macReached) == [], "the connection comes and goes")
        #expect(m.handle(.audioResumed) == [.ringBack], "the sound began anew")
        #expect(!m.handle(say(1)).contains(.ringBack))
        #expect(!m.handle(.audioResumed).contains(.ringBack))
        m = dialed()
        #expect(m.handle(.macReached) == [])
        #expect(m.handle(.audioActivated) == [.cancel(.audio), .startAudio, .ringBack])
        var incoming = CallMachine()
        _ = incoming.handle(.ring(ring, mustReport: true), now: 1000)
        _ = incoming.handle(.answered)
        _ = incoming.handle(.audioActivated)
        #expect(incoming.handle(.macReached) == [])
    }

    @Test func aHopelessCallAsksNobodyAndEndsAfterAMoment() {
        var m = CallMachine()
        #expect(m.handle(.dial(ring, talks: false, isHopeless: true), now: 1000) == [.schedule(.hopeless, seconds: 1)])
        #expect(m.active?.phase == .connecting)
        let fx = m.handle(.timer(.hopeless), now: 2000)
        #expect(!fx.contains { switch $0 { case .send, .endInCallKit: true; default: false } })
        guard case .ended(let s) = fx.last else { Issue.record("no summary"); return }
        #expect(EndedCall(s)?.outcome == .unreachable && CallRecord(s).result == .unreachable)
    }

    @Test(arguments: [(CallEnd.Reason.hungUp, true, nil as Int?, EndedCall.Outcome.over as EndedCall.Outcome?), (.finished, true, 5, .over), (.finished, true, nil, .unreachable), (.failed, true, 5, .broken),
                      (.failed, true, nil, .unreachable), (.busy, true, nil, .busy), (.answeredOnMac, true, nil, .over), (.declined, false, nil, nil), (.unanswered, false, nil, nil)])
    func howACallEndsOnTheScreen(reason: CallEnd.Reason, answered: Bool, seconds: Int?, expected: EndedCall.Outcome?) {
        #expect(EndedCall(CallMachine.Summary(ring: ring, reason: reason, wasAnswered: answered, seconds: seconds))?.outcome == expected)
    }

    @Test func theScreenKnowsWhatIsGoingOn() {
        var m = CallMachine()
        func stage(linked: Bool = true) -> CallStage? { m.active.map { CallStage($0, isLinked: linked) } }
        _ = m.handle(.dial(ring, talks: true), now: 1000)
        #expect(stage() == .connecting, "CallKit has not begun")
        _ = m.handle(.dialed, now: 1100)
        #expect(stage(linked: false) == .connecting && stage() == .ringing)
        _ = m.handle(.audioActivated)
        _ = m.handle(say(1))
        #expect(stage() == .talking(.speaking) && stage(linked: false) == .reconnecting)
        _ = m.handle(.speechFinished(id: speechId(m)))
        #expect(stage() == .talking(.listening))
        _ = m.handle(.utterance(Data(), durationMs: 1))
        #expect(stage() == .talking(nil))
        _ = m.handle(.timer(.thinking))
        #expect(stage() == .talking(.thinking))
        _ = m.handle(.timer(.reply))
        #expect(stage() == .reconnecting)
        m = CallMachine()
        _ = m.handle(.ring(ring, mustReport: true), now: 1000)
        _ = m.handle(.answered)
        #expect(stage() == .connecting, "the user rings nobody")
    }

    @Test func theScreenIsNeededOnlyWhenVoiceIsNotEnough() {
        #expect(talking().active?.needsScreen == false)
        #expect(talking(.screenApproval).active?.needsScreen == true)
        var m = talking()
        _ = m.handle(.microphoneDenied)
        #expect(m.active?.needsScreen == true)
    }

    @Test func theNewestWordAboutTheWorkCounts() {
        var m = talking()
        #expect(m.handle(.work(CallWork(callId: "another", number: 9, state: .done))) == [])
        #expect(m.active?.work == nil)
        _ = m.handle(.work(CallWork(callId: ring.callId, number: 2, state: .working)))
        _ = m.handle(.work(CallWork(callId: ring.callId, number: 1, state: .waiting)))
        #expect(m.active?.work?.state == .working)
    }
}
