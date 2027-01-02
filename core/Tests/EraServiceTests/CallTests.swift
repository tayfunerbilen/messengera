import EraCore
import EraVoice
import Foundation
import Testing
@testable import EraService

@Suite struct RingTests {
    @Test func ringsAfterTheGracePeriodAndTwiceMore() async throws {
        let b = try await Bench()
        let r = try await b.request()
        await b.pass(4.9)
        #expect(await b.link.rings.isEmpty)
        await b.pass(0.2)
        let first = try await b.ring()
        #expect(first.requestId == r.id && first.expiresAt == b.clock.now + 35_000 && !first.hasImages)
        let push = try await eventually { await b.pusher.sent.last { $0.kind == .voip } }
        #expect(push.token == "aa11" && push.expiresAt == first.expiresAt)
        await b.pass(36)
        #expect(await b.link.ends.isEmpty)
        await b.pass(5)
        #expect(try await eventually { await b.link.ends.first } == CallEnd(callId: first.callId, reason: .unanswered))
        await b.pass(60); await b.pass(59)
        #expect(await b.link.rings.count == 1)
        await b.pass(2)
        let second = try await b.ring(1)
        b.link.phone(.callEnd(CallEnd(callId: second.callId, reason: .unanswered)))
        _ = try await eventually { await b.service.call == nil ? true : nil }
        for _ in 0..<9 { await b.pass(60); _ = try await b.service.wait(r.id, timeoutMs: 0) }
        #expect(await b.link.rings.count == 2)
        await b.pass(61)
        let third = try await b.ring(2)
        b.link.phone(.callEnd(CallEnd(callId: third.callId, reason: .unanswered)))
        for _ in 0..<60 { await b.pass(60); _ = try await b.service.wait(r.id, timeoutMs: 0) }
        #expect(await b.link.rings.count == 3)
        #expect(await b.status(r.id) == .open)
    }

    @Test func decliningMutesTheSessionUntilTheUserWrites() async throws {
        let b = try await Bench()
        _ = try await b.request()
        await b.pass(6)
        b.link.phone(.callEnd(CallEnd(callId: try await b.ring().callId, reason: .declined)))
        _ = try await eventually { await b.service.call == nil ? true : nil }
        _ = try await b.request(.permission)
        await b.pass(30)
        #expect(await b.link.rings.count == 1)
        // Other sessions still ring.
        _ = try await b.request(session: "s2")
        await b.pass(6)
        let other = try await b.ring(1)
        #expect(other.sessionId == "s2")
        b.link.phone(.callEnd(CallEnd(callId: other.callId, reason: .unanswered)))
        _ = try await eventually { await b.service.call == nil ? true : nil }

        b.link.phone(.chat(ChatMessage(sessionId: "s1", author: .user, text: "buradayım")))
        _ = try await eventually { await b.service.session("s1")?.mutedUntil == nil ? true : nil }
        await b.pass(30)
        #expect(await b.link.rings.count == 2)
        await b.pass(31)
        #expect(try await b.ring(2).sessionId == "s1")
    }

    @Test func riskierRequestsRingFirstAndOnlyOneAtATime() async throws {
        let b = try await Bench()
        _ = try await b.request(session: "s1")
        let high = try await b.request(session: "s2", risk: .high)
        await b.pass(6); await b.pass(1)
        try await b.settle()
        #expect(await b.link.rings.map(\.requestId) == [high.id])
    }

    @Test func stoppedWithoutAQuestionNeverRings() async throws {
        let b = try await Bench(asks: false)
        _ = try await b.request(.stopped)
        await b.pass(60)
        #expect(await b.link.rings.isEmpty)
        _ = try await b.request(.call)
        await b.pass(6)
        _ = try await b.ring()
        #expect(await b.link.rings.count == 1)
    }

    @Test func withoutPushItWaitsForTheApp() async throws {
        let b = try await Bench(push: false)
        b.link.event(.peer(online: false))
        let r = try await b.request()
        _ = try await eventually { await b.service.status().phone?.online == false ? true : nil }
        await b.pass(80)
        #expect(await b.link.rings.isEmpty)
        b.link.event(.peer(online: true))
        _ = try await eventually { await b.service.status().phone?.online == true ? true : nil }
        await b.pass(1)
        #expect(await b.link.rings.isEmpty)
        await b.pass(5)
        #expect(try await b.ring().requestId == r.id)
    }

    @Test func aLateAnswerIsToldThatTheCallIsOver() async throws {
        let b = try await Bench()
        b.link.phone(.callAnswer(CallRef(callId: "eski")))
        #expect(try await eventually { await b.link.ends.first } == CallEnd(callId: "eski", reason: .unanswered))
        let blob = await b.link.put(wav)
        b.link.phone(.callUtterance(CallUtterance(callId: "eski", turn: 1, audioBlobId: blob, durationMs: 1)))
        _ = try await eventually { await b.link.deleted.contains(blob) ? true : nil }
    }

    @Test func nextWakeFollowsThePlan() async throws {
        let b = try await Bench()
        #expect(await b.service.nextWake() == b.clock.now + 30_000)
        _ = try await b.request()
        #expect(await b.service.nextWake() == b.clock.now + 5_000)
        await b.pass(5)
        #expect(await b.service.nextWake() == b.clock.now + 30_000)
        await b.pass(30)
        #expect(await b.service.nextWake() == b.clock.now + 10_000)
    }

    @Test func anOutageCostsNoRings() async throws {
        let b = try await Bench()
        let r = try await b.request()
        b.link.event(.disconnected)
        _ = try await eventually { await b.service.status().link == "offline" ? true : nil }
        for _ in 0..<16 { await b.pass(60); _ = try await b.service.wait(r.id, timeoutMs: 0) }
        #expect(await b.link.rings.isEmpty)
        #expect(await b.pusher.sent.allSatisfy { $0.kind == .alert })
        b.link.event(.connected)
        _ = try await eventually { await b.service.status().link == "connected" ? true : nil }
        // The phone's own answer may be on its way.
        #expect(await b.service.nextWake() == b.clock.now + 3_000)
        await b.pass(2.9)
        #expect(await b.link.rings.isEmpty)
        await b.pass(0.1)
        #expect(try await b.ring().requestId == r.id)
        #expect(await b.service.state.requests.first?.attempts == 1)
    }

    @Test func aClosedSessionDoesNotRingUntilItReturns() async throws {
        let b = try await Bench()
        _ = try await b.request(.stopped)
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: true, online: false)
        await b.pass(30)
        #expect(await b.link.rings.isEmpty)
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: true, online: true)
        await b.pass(1)
        _ = try await b.ring()
    }

    @Test func aDeclineThatComesTooLateStillCounts() async throws {
        let b = try await Bench()
        let r = try await b.request()
        await b.pass(6)
        let first = try await b.ring()
        await b.pass(41); await b.pass(80); await b.pass(41)
        let second = try await b.ring(1)
        b.link.phone(.callEnd(CallEnd(callId: first.callId, reason: .declined)))
        // It usually arrives when the next ring wakes the app.
        #expect(try await eventually { await b.link.ends.last { $0.callId == second.callId } }.reason == .declined)
        #expect(await b.service.session("s1")?.mutedUntil == b.clock.now + 30 * 60_000)
        #expect(await b.link.chats.contains { $0.author == .system && $0.text.hasPrefix("Aramayı reddettin") })
        for _ in 0..<29 { await b.pass(60); _ = try await b.service.wait(r.id, timeoutMs: 0) }
        #expect(await b.link.rings.count == 2)
        #expect(await b.status(r.id) == .open)
    }
}

@Suite struct CallTests {
    @Test func aSpokenYesDecides() async throws {
        let b = try await Bench()
        let r = try await b.request()
        let c = FakeConversation(steps: [Step(text: "Tamam, ilettim.", expects: .nothing, heard: "evet gönder", commit: Outcome(verdict: .allow, text: "evet gönder", spoken: true))])
        let ring = try await b.answeredCall(c)
        let first = try await b.say(1)
        #expect(first.text == "Form hazır. Göndereyim mi?" && first.expects == .reply)
        let blob = await b.speak(ring, turn: 1)
        let last = try await b.say(2)
        #expect(last.expects == .nothing && last.text == "Tamam, ilettim." && last.heard == "evet gönder")
        #expect(try await b.service.wait(r.id, timeoutMs: 0).outcome == Outcome(verdict: .allow, text: "evet gönder", spoken: true))
        #expect(await c.heard == [wav])
        #expect(await b.link.deleted == [blob])
        #expect(await b.link.chats.contains { $0.isSpoken && $0.author == .user && $0.text == "evet gönder" && $0.requestId == r.id })
        #expect(try FileManager.default.contentsOfDirectory(atPath: b.home.temp.path).isEmpty)
        // The call ends only after there was time to speak: 2.1 s for these words, and 6 s more.
        await b.pass(8)
        #expect(await b.link.ends.isEmpty)
        await b.pass(3)
        #expect(try await eventually { await b.link.ends.first } == CallEnd(callId: ring.callId, reason: .finished))
        #expect(await c.isClosed)
    }

    @Test func aHighRiskYesCountsOnceItWasReadOut() async throws {
        for kind in [RequestKind.call, .permission, .plan, .stopped] {
            let b = try await Bench(risk: .high)
            let r = try await b.request(kind)
            let ring = try await b.answeredCall(FakeConversation(steps: [Step(text: "Tabloyu siliyorum. Onaylıyor musun?", expects: .confirmation, heard: "onaylıyorum"),
                                                                         Step(text: "Tamam.", expects: .nothing, heard: "evet", commit: Outcome(verdict: .allow, text: "Onaylıyorum.", spoken: true))]), after: 16)
            await b.speak(ring, turn: 1)
            _ = try await b.say(2)
            await b.speak(ring, turn: 2)
            #expect(try await b.say(3).expects == .nothing)
            #expect(try await b.service.wait(r.id, timeoutMs: 0).outcome == Outcome(verdict: .allow, text: "Onaylıyorum.", spoken: true))
        }
    }

    @Test func aHighRiskYesThatWasNotReadOutDoesNotCount() async throws {
        let b = try await Bench(risk: .high)
        let r = try await b.request()
        let ring = try await b.answeredCall(FakeConversation(steps: [Step(text: "Tamam.", expects: .nothing, heard: "evet", commit: Outcome(verdict: .allow, spoken: true))]))
        await b.speak(ring, turn: 1)
        let s = try await b.say(2)
        #expect(s.expects == .screenApproval && s.text == "Neyi onayladığından emin olamadım. Lütfen ekrandan cevapla.")
        #expect(await b.status(r.id) == .open)
        // Face ID during the call finishes it.
        b.link.phone(.decision(b.phone.decide(r, .allow, channel: .biometric)))
        let bye = try await b.say(3)
        #expect(bye.expects == .nothing && bye.text.hasPrefix("Onayını aldım"))
        #expect(await b.status(r.id) == .decided)

        // A session that stopped has no button to be sent to.
        let c = try await Bench(risk: .high)
        let stopped = try await c.request(.stopped)
        let other = try await c.answeredCall(FakeConversation(steps: [Step(text: "Tamam.", expects: .nothing, heard: "evet", commit: Outcome(verdict: .allow, spoken: true))]), after: 16)
        await c.speak(other, turn: 1)
        #expect(try await c.say(2).text == "Neyi onayladığından emin olamadım. Sohbete yazabilirsin.")
        #expect(await c.status(stopped.id) == .open)
    }

    @Test func onlyHighRiskNeedsAReadBack() async throws {
        let yes = Outcome(verdict: .allow, spoken: true)
        let b = try await Bench(risk: .high)
        let r = try await b.request()
        let ring = try await b.answeredCall(FakeConversation(steps: [Step(text: "Gönderiyorum, onaylıyor musun?", expects: .confirmation, heard: "gönder"),
                                                                     Step(text: "Tamam.", expects: .nothing, heard: "evet", commit: yes)]))
        await b.speak(ring, turn: 1)
        #expect(try await b.say(2).expects == .confirmation)
        #expect(await b.status(r.id) == .open)
        await b.speak(ring, turn: 2)
        _ = try await b.say(3)
        #expect(await b.status(r.id) == .decided)

        let c = try await Bench(risk: .high)
        let other = try await c.request()
        await c.speak(try await c.answeredCall(FakeConversation(steps: [Step(text: "Tamam.", expects: .nothing, commit: yes)])), turn: 1)
        #expect(try await c.say(2).expects == .screenApproval)
        #expect(await c.status(other.id) == .open)

        let d = try await Bench(risk: .medium)
        let plain = try await d.request()
        await d.speak(try await d.answeredCall(FakeConversation(steps: [Step(text: "Tamam.", expects: .nothing, heard: "evet", commit: yes)])), turn: 1)
        _ = try await d.say(2)
        #expect(await d.status(plain.id) == .decided)
    }

    /// "I'll check and let you know": the next end of a turn does not ring, a real call does, and a word of the user ends it.
    @Test func whoComesBackByThemselvesIsNotCalled() async throws {
        let b = try await Bench()
        _ = try await b.request(.stopped)
        var later = Step(text: "Tamam, izleyince haber verirsin.", expects: .nothing, heard: "izleyip haber vereceğim")
        later.endsCall = true; later.putsOff = .promise
        let ring = try await b.answeredCall(FakeConversation(steps: [later]), after: 16)
        await b.speak(ring, turn: 1)
        _ = try await b.say(2)
        await b.pass(60)
        let rings = await b.link.rings.count
        _ = try await b.request(.stopped)
        for _ in 0..<5 { await b.pass(60) }
        #expect(await b.link.rings.count == rings)
        #expect(await b.service.state.sessions.first?.putOffUntil != nil)
        let real = try await b.request(.call)
        for _ in 0..<3 { await b.pass(10) }
        #expect(await b.link.rings.last?.requestId == real.id)
    }

    /// The user was just on the phone about it: the question waits in the chat, and comes up when they talk again.
    @Test func whatWasJustTalkedAboutDoesNotRing() async throws {
        let b = try await Bench()
        var i = RequestInput(sessionId: "s1", cwd: "/tmp/proje", kind: .stopped)
        i.prompt = "Devam edeyim mi?"; i.quiet = true
        let id = try await b.service.createRequest(i, fromPlugin: true)
        let r = try #require(await b.service.state.requests.first { $0.request.id == id })
        #expect(r.request.status == .open)
        #expect(r.isPutOff == true)
        #expect(r.isAlertQuiet == nil)
        for _ in 0..<3 { await b.pass(10) }
        #expect(await b.link.rings.isEmpty)
        // The same one without the mark rings.
        i.quiet = nil
        let loud = try await b.service.createRequest(i, fromPlugin: true)
        for _ in 0..<3 { await b.pass(10) }
        #expect(await b.link.rings.last?.requestId == loud)
    }

    /// The same promise in the chat. Writing on the Mac ends it.
    @Test func aWrittenPromiseCountsUntilTheyWriteOnTheMac() async throws {
        let b = try await Bench()
        try await b.online()
        b.link.phone(.chat(ChatMessage(sessionId: "s1", author: .user, text: "Tamam, izleyip haber vereceğim.", createdAt: b.clock.now)))
        _ = try await eventually { await b.service.state.sessions.first?.putOffUntil }
        _ = try await b.request(.stopped)
        for _ in 0..<5 { await b.pass(60) }
        #expect(await b.link.rings.isEmpty)
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: true, online: true, isHere: true)
        #expect(await b.service.state.sessions.first?.putOffUntil == nil)
        _ = try await b.request(.stopped)
        for _ in 0..<5 { await b.pass(60) }
        #expect(await !b.link.rings.isEmpty)
    }

    @Test func hangingUpIsNoDecision() async throws {
        let b = try await Bench()
        let r = try await b.request()
        let ring = try await b.answeredCall()
        try await b.hangUp(ring.callId)
        #expect(await b.status(r.id) == .open)
        for _ in 0..<20 { await b.pass(60); _ = try await b.service.wait(r.id, timeoutMs: 0) }
        #expect(await b.link.rings.count == 1)
    }

    /// Speaks, and hangs up while that is still being understood.
    private func leave(_ b: Bench, _ last: Step, before: [Step] = [], kind: RequestKind = .call, reason: CallEnd.Reason = .hungUp) async throws -> (EraRequest, FakeConversation) {
        if kind != .call { try await b.online() }
        let r = try await b.request(kind)
        let c = FakeConversation(steps: before + [last])
        let ring = try await b.answeredCall(c, after: 16)
        for i in before.indices {
            await b.speak(ring, turn: i + 1)
            _ = try await b.say(i + 2)
        }
        await c.hold()
        await b.speak(ring, turn: before.count + 1)
        _ = try await eventually { await c.heard.count == before.count + 1 ? true : nil }
        try await b.hangUp(ring.callId, reason)
        #expect(await !c.isClosed)
        await c.release()
        _ = try await eventually("the conversation ends after its work") { await c.isClosed ? true : nil }
        try await b.settle()
        return (r, c)
    }

    /// "Okay, do it" and down goes the phone.
    @Test(arguments: [CallEnd.Reason.hungUp, .failed]) func theLastWordsCountAfterHangingUp(_ reason: CallEnd.Reason) async throws {
        let b = try await Bench()
        let (r, _) = try await leave(b, Step(text: "Tamam.", expects: .nothing, heard: "gönder", commit: Outcome(verdict: .allow, text: "Gönder.", spoken: true)), reason: reason)
        #expect(try await b.service.wait(r.id, timeoutMs: 0).outcome == Outcome(verdict: .allow, text: "Gönder.", spoken: true))
        #expect(await b.link.chats.contains { $0.isSpoken && $0.text == "gönder" })
        #expect(await b.link.says.count == 1)
    }

    @Test func aYesAfterTheReadBackCountsAfterHangingUp() async throws {
        let b = try await Bench(risk: .high)
        let (r, _) = try await leave(b, Step(text: "Tamam.", expects: .nothing, heard: "evet", commit: Outcome(verdict: .allow, spoken: true)),
                                     before: [Step(text: "Siliyorum. Onaylıyor musun?", expects: .confirmation, heard: "sil")], kind: .permission)
        #expect(try await b.service.wait(r.id, timeoutMs: 0).outcome?.verdict == .allow)
    }

    @Test func hangingUpNeverApprovesWhatWasNotReadOut() async throws {
        for (risk, last) in [(Risk.high, Step(text: "Tamam.", expects: .nothing, heard: "evet", commit: Outcome(verdict: .allow, spoken: true))),
                             (.high, Step(text: "Siliyorum. Onaylıyor musun?", expects: .confirmation, heard: "evet")),
                             (.high, Step(text: "Tamam.", expects: .nothing, heard: "evet", commit: Outcome(verdict: .allow, spoken: true)))] {
            let b = try await Bench(risk: risk)
            let (r, _) = try await leave(b, last)
            #expect(await b.status(r.id) == .open)
            #expect(await !b.link.chats.contains { $0.author == .system })
        }
    }

    private func told(_ text: String, words: String, answers: Bool) -> Step {
        var s = Step(text: text, expects: .reply, heard: words)
        s.asideSoFar = words
        if answers { s.toldSoFar = Outcome(verdict: .instruct, text: words, spoken: true) }
        return s
    }

    @Test func toldWordsSurviveHangingUp() async throws {
        // As the answer, where words are one.
        let b = try await Bench()
        let (r, _) = try await leave(b, told("Başka?", words: "Testleri çalıştır.", answers: true))
        #expect(try await b.service.wait(r.id, timeoutMs: 0).outcome == Outcome(verdict: .instruct, text: "Testleri çalıştır.", spoken: true))
        // Beside a permission they wait for its decision, and what was said before the last words counts too when those fail.
        let c = try await Bench()
        var deaf = Step(text: "Sesin bana ulaşmadı.", expects: .reply)
        deaf.keepsTold = true
        let (p, _) = try await leave(c, deaf, before: [told("Tamam. İzin veriyor musun?", words: "Testleri çalıştır.", answers: false)], kind: .permission)
        #expect(await c.status(p.id) == .open)
        #expect(await c.service.inbox("s1", timeoutMs: 0).isEmpty)
        c.link.phone(.decision(c.phone.decide(p, .allow)))
        _ = try await eventually { await c.status(p.id) == .decided ? true : nil }
        // First the decision, then the words.
        await c.pass(2.9)
        #expect(await c.service.inbox("s1", timeoutMs: 0).isEmpty)
        await c.pass(0.2)
        #expect(try await c.inbox().text == "[Telefonda söyledi] Testleri çalıştır.")
    }

    @Test func aTapAfterHangingUpLeavesTheLastWordsWithoutTheYes() async throws {
        for (commit, expected) in [(Outcome(verdict: .allow, text: "Evet.", spoken: true), nil), (Outcome(verdict: .instruct, text: "Rengi mavi yap.", spoken: true), "[Telefonda söyledi] Rengi mavi yap.")] {
            let b = try await Bench()
            try await b.online()
            let r = try await b.request()
            let c = FakeConversation(steps: [Step(text: "Tamam.", expects: .nothing, heard: "x", commit: commit)], isHeld: true)
            let ring = try await b.answeredCall(c)
            await b.speak(ring, turn: 1)
            _ = try await eventually { await c.heard.isEmpty ? nil : true }
            try await b.hangUp(ring.callId)
            b.link.phone(.decision(b.phone.decide(r, .deny)))
            _ = try await eventually { await b.status(r.id) == .decided ? true : nil }
            await c.release()
            _ = try await eventually { await c.isClosed ? true : nil }
            await b.pass(4)
            #expect(await b.service.inbox("s1", timeoutMs: 0).map(\.text) == [expected].compactMap { $0 })
            #expect(try await b.service.wait(r.id, timeoutMs: 0).outcome?.verdict == .deny)
        }
    }

    @Test func aRestartOfTheServiceKeepsWhatWasTold() async throws {
        let b = try await Bench()
        try await b.online()
        let r = try await b.request()
        let ring = try await b.answeredCall(FakeConversation(steps: [told("Başka?", words: "Testleri çalıştır.", answers: true)]))
        await b.speak(ring, turn: 1)
        _ = try await b.say(2)
        await b.service.stop()
        let again = try await Bench(home: b.home, paired: false)
        #expect(try await again.service.wait(r.id, timeoutMs: 0).outcome?.text == "Testleri çalıştır.")
    }

    /// Settled another way in the middle of the talk: what was told besides still reaches the session, once.
    @Test(arguments: ["tap", "mac", "cancel", "expiry"]) func toldWordsSurviveTheEndOfTheRequest(_ how: String) async throws {
        for isListening in [false, true] {
            let b = try await Bench()
            try await b.online()
            let r = try await b.request(.permission)
            let c = FakeConversation(steps: [told("Tamam. İzin veriyor musun?", words: "Testleri çalıştır.", answers: false),
                                             told("Tamam.", words: "Testleri çalıştır. Rengi mavi yap.", answers: false)])
            let ring = try await b.answeredCall(c, after: 16)
            await b.speak(ring, turn: 1)
            _ = try await b.say(2)
            if isListening {
                await c.hold()
                await b.speak(ring, turn: 2)
                _ = try await eventually { await c.heard.count == 2 ? true : nil }
            }
            switch how {
            case "tap": b.link.phone(.decision(b.phone.decide(r, .allow)))
            case "mac": try await b.service.cancel(requestId: r.id, sessionId: nil, reason: .resolvedLocally)
            case "cancel": try await b.service.cancel(requestId: r.id, sessionId: nil, reason: .cancelled)
            default:
                b.clock.advance(24 * 3600 + 1)
                await b.service.tick()
            }
            #expect(try await b.say(3).expects == .nothing)
            await c.release()
            _ = try await eventually { await c.isClosed ? true : nil }
            await b.pass(4)
            #expect(try await b.inbox().text == "[Telefonda söyledi] Testleri çalıştır." + (isListening ? " Rengi mavi yap." : ""))
            #expect(await b.service.inbox("s1", timeoutMs: 0).isEmpty)
            #expect(await b.service.call?.ending != nil)
        }
    }

    @Test func aHangingInterpreterKeepsWhatWasToldBefore() async throws {
        let b = try await Bench()
        try await b.online()
        let r = try await b.request(.stopped)
        let c = FakeConversation(steps: [told("Başka?", words: "Testleri çalıştır.", answers: true)])
        let ring = try await b.answeredCall(c, after: 16)
        await b.speak(ring, turn: 1)
        _ = try await b.say(2)
        await c.hold()
        await b.speak(ring, turn: 2)
        _ = try await eventually { await c.heard.count == 2 ? true : nil }
        await b.pass(91)
        #expect(try await b.say(3).text == "Cevabını şu an işleyemiyorum. Sohbete yazabilirsin.")
        #expect(try await b.service.wait(r.id, timeoutMs: 0).outcome?.text == "Testleri çalıştır.")
        await c.release()
    }

    @Test func utterancesForOldTurnsAreIgnored() async throws {
        let b = try await Bench()
        _ = try await b.request()
        let c = FakeConversation(steps: [Step(text: "Tekrar eder misin?", expects: .reply, heard: "hı")])
        let ring = try await b.answeredCall(c)
        await b.speak(ring, turn: 1)
        _ = try await b.say(2)
        let stale = await b.speak(ring, turn: 1)
        _ = try await eventually { await b.link.deleted.contains(stale) ? true : nil }
        try await b.settle()
        #expect(await c.heard.count == 1)
        #expect(await b.link.says.map(\.turn).max() == 2)
    }

    @Test func aTapDuringRecognitionWins() async throws {
        let b = try await Bench()
        let r = try await b.request()
        let c = FakeConversation(steps: [Step(text: "Tamam.", expects: .nothing, heard: "evet", commit: Outcome(verdict: .allow, spoken: true))], isHeld: true)
        let ring = try await b.answeredCall(c)
        await b.speak(ring, turn: 1)
        _ = try await eventually { await c.heard.isEmpty ? nil : true }
        b.link.phone(.decision(b.phone.decide(r, .deny)))
        #expect(try await b.say(2).text.hasPrefix("Tamam, bunu yapmıyorum"))
        await c.release()
        try await b.settle()
        #expect(try await b.service.wait(r.id, timeoutMs: 0).outcome?.verdict == .deny)
        #expect(await b.link.says.map(\.turn).max() == 2)
    }

    @Test func aLocalAnswerEndsTheCall() async throws {
        let b = try await Bench()
        let r = try await b.request()
        let ring = try await b.answeredCall()
        try await b.service.cancel(requestId: r.id, sessionId: nil, reason: .resolvedLocally)
        #expect(try await b.say(2).text == "Bunu Mac'inde cevaplamışsın.")
        await b.pass(20)
        #expect(try await eventually { await b.link.ends.first } == CallEnd(callId: ring.callId, reason: .answeredOnMac))
    }

    @Test func theNextRequestContinuesInTheSameCall() async throws {
        let b = try await Bench()
        let first = try await b.request(session: "s1")
        b.clock.advance(1)
        let second = try await b.request()
        // Another session calls by itself.
        let other = try await b.request(session: "s2")
        let one = FakeConversation(steps: [Step(text: "Tamam, ilettim.", expects: .nothing, heard: "evet", commit: Outcome(verdict: .allow, spoken: true))])
        let two = FakeConversation(opening: Step(text: "Plan hazır. Başlayayım mı?", expects: .reply),
                                   steps: [Step(text: "Tamam, yapmıyorum.", expects: .nothing, heard: "hayır", commit: Outcome(verdict: .deny, spoken: true))])
        b.conversations.value = [one, two]
        await b.pass(6)
        let ring = try await b.ring()
        #expect(ring.requestId == first.id)
        b.link.phone(.callAnswer(CallRef(callId: ring.callId)))
        _ = try await b.say(1)
        await b.speak(ring, turn: 1)
        let bridge = try await b.say(2)
        #expect(bridge.text == "Tamam, ilettim. Bir konu daha var. Plan hazır. Başlayayım mı?")
        #expect(bridge.expects == .reply && bridge.heard == "evet" && bridge.requestId == second.id)
        #expect(await one.greeted == true)
        #expect(await two.greeted == false)
        #expect(await b.link.chats.filter { $0.text == "evet" }.count == 1)
        await b.speak(ring, turn: 2)
        #expect(try await b.say(3).expects == .nothing)
        #expect(await b.status(first.id) == .decided)
        #expect(try await b.service.wait(second.id, timeoutMs: 0).outcome?.verdict == .deny)
        #expect(await b.link.rings.count == 1)
        #expect(await one.isClosed)
        try await b.hangUp(ring.callId, .finished)
        await b.pass(6)
        #expect(try await b.ring(1).requestId == other.id)
    }

    @Test func bothDevicesDisappearing() async throws {
        let b = try await Bench()
        let r = try await b.request()
        let c = FakeConversation()
        let ring = try await b.answeredCall(c)
        b.link.event(.disconnected)
        _ = try await eventually { await b.service.call?.lostSince == nil ? nil : true }
        await b.pass(20)
        // Back in time: the call goes on.
        b.link.event(.connected); b.link.event(.peer(online: true))
        _ = try await eventually { await b.service.call?.lostSince == nil ? true : nil }
        await b.pass(20)
        #expect(await b.service.call != nil)
        b.link.event(.peer(online: false))
        _ = try await eventually { await b.service.call?.lostSince == nil ? nil : true }
        await b.pass(31)
        #expect(await b.service.call == nil)
        #expect(try await eventually { await b.link.ends.first } == CallEnd(callId: ring.callId, reason: .failed))
        #expect(await b.status(r.id) == .open)
        _ = try await eventually { await c.isClosed ? true : nil }
        // A lost connection is not a "no": it calls again.
        b.link.event(.peer(online: true))
        _ = try await b.service.wait(r.id, timeoutMs: 0)
        await b.pass(60); await b.pass(61)
        #expect(try await b.ring(1).requestId == r.id)
    }

    @Test func aSilentPhoneAndAHangingInterpreterEnd() async throws {
        let b = try await Bench()
        let r = try await b.request()
        let c = FakeConversation(isHeld: true)
        let ring = try await b.answeredCall(c)
        await b.speak(ring, turn: 1)
        _ = try await eventually { await c.heard.isEmpty ? nil : true }
        await b.pass(89)
        #expect(await b.link.says.count == 1)
        await b.pass(2)
        #expect(try await b.say(2).expects == .screenApproval)
        await c.release()
        try await b.settle()
        #expect(await b.link.says.count == 2)
        for _ in 0..<3 { await b.pass(80); _ = try await b.service.wait(r.id, timeoutMs: 0) }
        #expect(await b.service.call == nil)
        #expect(await b.link.ends.count == 1)
    }

    /// Muted, or away from the phone: that is no broken connection, and nobody wants to be rung again for it.
    @Test func whoSaysNothingIsNotCalledAgain() async throws {
        let b = try await Bench()
        let r = try await b.request()
        let ring = try await b.answeredCall()
        await b.pass(60); await b.pass(60)
        #expect(await b.service.call == nil)
        #expect(try await eventually { await b.link.ends.first } == CallEnd(callId: ring.callId, reason: .finished))
        for _ in 0..<15 { await b.pass(60); _ = try await b.service.wait(r.id, timeoutMs: 0) }
        #expect(await b.link.rings.count == 1)
        #expect(await b.status(r.id) == .open)
    }

    @Test func aBrokenRecordingAsksForATap() async throws {
        let b = try await Bench()
        let r = try await b.request()
        let ring = try await b.answeredCall()
        b.link.phone(.callUtterance(CallUtterance(callId: ring.callId, turn: 1, audioBlobId: "yok", durationMs: 1)))
        #expect(try await b.say(2).expects == .screenApproval)
        #expect(await b.status(r.id) == .open)
    }

    @Test func aRepeatedAnswerRepeatsTheLastSentence() async throws {
        let b = try await Bench()
        _ = try await b.request()
        let ring = try await b.answeredCall()
        b.link.phone(.callAnswer(CallRef(callId: ring.callId)))
        _ = try await eventually { await b.link.says.count == 2 ? true : nil }
        #expect(await b.link.says.map(\.turn) == [1, 1])
    }

    /// Answers the first request; the call goes on with the second one.
    func joined(_ b: Bench, _ second: FakeConversation = FakeConversation()) async throws -> (EraRequest, CallRing) {
        _ = try await b.request()
        b.clock.advance(1)
        let next = try await b.request()
        let one = FakeConversation(steps: [Step(text: "Tamam.", expects: .nothing, heard: "evet", commit: Outcome(verdict: .allow, spoken: true))])
        b.conversations.value = [one, second]
        await b.pass(5)
        let ring = try await b.ring()
        b.link.phone(.callAnswer(CallRef(callId: ring.callId)))
        _ = try await b.say(1)
        await b.speak(ring, turn: 1)
        #expect(try await b.say(2).requestId == next.id)
        return (next, ring)
    }

    @Test func aDroppedCallRingsAgainForTheRequestThatJoined() async throws {
        let b = try await Bench()
        let (r, ring) = try await joined(b)
        b.link.phone(.callEnd(CallEnd(callId: ring.callId, reason: .failed)))
        _ = try await eventually { await b.service.call == nil ? true : nil }
        await b.pass(60); await b.pass(59)
        #expect(await b.link.rings.count == 1)
        await b.pass(2)
        #expect(try await b.ring(1).requestId == r.id)
    }

    @Test func aRequestThatWasTalkedAboutDoesNotRingAfterTheCall() async throws {
        let b = try await Bench()
        let (r, _) = try await joined(b, FakeConversation(opening: Step(text: "Ekrandan onayla.", expects: .screenApproval)))
        for _ in 0..<4 { await b.pass(60); _ = try await b.service.wait(r.id, timeoutMs: 0) }
        #expect(await b.service.call == nil)
        for _ in 0..<15 { await b.pass(60); _ = try await b.service.wait(r.id, timeoutMs: 0) }
        #expect(await b.link.rings.count == 1)
        #expect(await b.status(r.id) == .open)
    }

    @Test(arguments: [true, false]) func aRestartDuringTheCallRingsAgain(isClean: Bool) async throws {
        let home = try tempHome()
        let a = try await Bench(home: home)
        let r = try await a.request()
        _ = try await a.answeredCall()
        if isClean { await a.service.stop() }
        let b = try await Bench(home: home, paired: false)
        _ = try await eventually { await b.service.status().link == "connected" ? true : nil }
        for _ in 0..<3 { await b.pass(60); _ = try await b.service.wait(r.id, timeoutMs: 0) }
        #expect(try await b.ring().requestId == r.id)
    }

    @Test func onlyAWholeNoCountsAsARefusal() async throws {
        #expect(Service.isRefusal("Hayır") && Service.isRefusal("Vazgeç"))
        for label in ["Hayır, yedek almadan gönder", "Vazgeçme, hemen gönder", "İptal edilenleri sil", "", "Gönder"] { #expect(!Service.isRefusal(label)) }
        let b = try await Bench(risk: .high)
        let r = try await b.request()
        let commit = Outcome(verdict: .answer, choiceId: "2", choiceLabel: "Hayır, yedek almadan gönder", spoken: true)
        await b.speak(try await b.answeredCall(FakeConversation(steps: [Step(text: "Tamam.", expects: .nothing, commit: commit)])), turn: 1)
        #expect(try await b.say(2).expects == .screenApproval)
        #expect(await b.status(r.id) == .open)
    }

    @Test func aConversationProblemIsRecorded() async throws {
        let b = try await Bench()
        _ = try await b.request()
        var failed = Step(text: "Ekrandan yanıtla.", expects: .reply, heard: "şöyle yap")
        failed.problem = "interpreter: refused"
        let ring = try await b.answeredCall(FakeConversation(steps: [failed, Step(text: "Tekrar eder misin?", expects: .reply, heard: "hı")]))
        await b.speak(ring, turn: 1)
        _ = try await b.say(2)
        #expect(await b.service.status().voiceProblem == "interpreter: refused")
        let log = try String(contentsOf: b.home.log, encoding: .utf8)
        #expect(log.contains("interpreter: refused") && !log.contains("şöyle yap"))
        await b.speak(ring, turn: 2)
        _ = try await b.say(3)
        #expect(await b.service.status().voiceProblem == nil)
    }
}

/// The user calls the Mac about an open request.
@Suite struct CallBackTests {
    func call(_ b: Bench, _ request: String, id: String = "out") { b.link.phone(.callRequest(CallRequest(callId: id, sessionId: "s1", requestId: request))) }

    @Test func startsAtOnceWithoutRingOrPush() async throws {
        let b = try await Bench()
        let r = try await b.request()
        b.conversations.value = [FakeConversation(steps: [Step(text: "Tamam.", expects: .nothing, commit: Outcome(verdict: .allow, spoken: true))])]
        call(b, r.id)
        #expect(try await b.say(1, call: "out").requestId == r.id)
        // A message that arrives twice does not end the call.
        call(b, r.id)
        let blob = await b.link.put(wav)
        b.link.phone(.callUtterance(CallUtterance(callId: "out", turn: 1, audioBlobId: blob, durationMs: 900)))
        #expect(try await b.say(2, call: "out").expects == .nothing)
        #expect(await b.status(r.id) == .decided)
        #expect(await b.link.rings.isEmpty)
        #expect(await b.link.ends.isEmpty)
        #expect(await !b.pusher.sent.contains { $0.kind == .voip })
    }

    /// The card was out of date: the user has called, so they can still say something.
    @Test func aClosedRequestBecomesATalk() async throws {
        let b = try await Bench()
        let r = try await b.request()
        b.link.phone(.decision(b.phone.decide(r, .deny)))
        _ = try await eventually { await b.status(r.id) == .decided ? true : nil }
        call(b, r.id)
        #expect(try await b.say(1, call: "out").requestId == "")
        #expect(await b.service.call?.talk != nil)
    }

    @Test func nobodyAnswersForASessionThatCannotListen() async throws {
        let b = try await Bench()
        call(b, "unknown")
        // `era call` outside Claude Code: only its open request can be talked about.
        let id = try await b.service.createRequest(b.input(), fromPlugin: false)
        call(b, "", id: "out2")
        #expect(try await eventually { let e = await b.link.ends; return e.count == 2 ? e : nil }
                == [CallEnd(callId: "out", reason: .finished), CallEnd(callId: "out2", reason: .finished)])
        #expect(await b.service.call == nil)
        #expect(await b.link.says.isEmpty)
        call(b, id, id: "out3")
        #expect(try await b.say(1, call: "out3").requestId == id)
    }

    @Test func replacesARingButNotARunningCall() async throws {
        let b = try await Bench()
        let r = try await b.request()
        await b.pass(6)
        let ring = try await b.ring()
        call(b, r.id)
        _ = try await b.say(1, call: "out")
        #expect(await b.link.ends == [CallEnd(callId: ring.callId, reason: .finished)])
        call(b, r.id, id: "second")
        #expect(try await eventually { await b.link.ends.last { $0.callId == "second" } }.reason == .busy)
        #expect(await b.service.call?.id == "out")
    }

    @Test func aDroppedCallRingsAgain() async throws {
        let b = try await Bench()
        let r = try await b.request()
        call(b, r.id)
        _ = try await b.say(1, call: "out")
        b.link.phone(.callEnd(CallEnd(callId: "out", reason: .failed)))
        _ = try await eventually { await b.service.call == nil ? true : nil }
        await b.pass(130)
        #expect(try await b.ring().requestId == r.id)
    }
}

@Suite struct YesLabelTests {
    func label(_ given: String?, risk: Risk = .low, change: (inout RequestInput) -> Void = { _ in }) async throws -> String? {
        let b = try await Bench(risk: risk)
        var i = b.input()
        i.yesLabel = given
        change(&i)
        let id = try await b.service.createRequest(i, fromPlugin: true)
        return try await eventually { await b.link.requests.last { $0.id == id } }.yesLabel
    }

    @Test func onlyAShortLineForAYesOrNoQuestion() async throws {
        #expect(try await label("  Evet, gönder ") == "Evet, gönder")
        #expect(try await label("Evet, gönder", risk: .high) == nil)
        #expect(try await label("Evet, gönder") { $0.choices = [.init(id: "1", label: "Mavi"), .init(id: "2", label: "Yeşil")] } == nil)
        for bad in [nil, "", "Evet\ngönder", "Hayır", "Gönder", String(repeating: "a", count: 25)] { #expect(try await label(bad) == nil) }
    }

    /// The button approves, whatever stands on it.
    @Test(arguments: ["Hayır, silme", "Hayır, bekle", "Hayır yapma", "Gönderme", "Silme", "Reddet", "Şimdi değil", "Bekle", "Dur", "İptal et", "Vazgeç",
                      "Evet, silme", "Evet, iptal et", "Evet değil", "Evet, göndermeyelim", "Kalsın", "Sonra"])
    func aLabelThatSaysNoIsDropped(_ given: String) { #expect(RequestTexts.yesLabel(given) == nil) }

    @Test(arguments: ["Evet", "Evet, gönder", "Evet, yayına al", "Evet, ödeme yap", "Evet, denemeyi başlat", "EVET, SİL", "Evet, uygulamayı kur"])
    func aLabelThatSaysYesStays(_ given: String) { #expect(RequestTexts.yesLabel(given) == given) }

    /// A label must not hide what the button does.
    @Test func countsForTheRisk() async throws {
        let b = try await Bench { $0.assessRisk = { $0.summary.contains("yayına al") ? .high : .low } }
        var i = b.input()
        i.yesLabel = "Evet, yayına al"
        let id = try await b.service.createRequest(i, fromPlugin: true)
        let r = try await eventually { await b.link.requests.last { $0.id == id } }
        #expect(r.risk == .high && r.yesLabel == nil)
    }
}
