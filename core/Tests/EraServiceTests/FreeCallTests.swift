import EraCore
import EraVoice
import Foundation
import Testing
@testable import EraService

/// The user calls a session on their own, with or without something that waits for them.
@Suite struct FreeCallTests {
    /// Remembers which request each conversation was about.
    private func bench(_ risk: Risk = .low) async throws -> (Bench, Shared<[EraRequest]>) {
        let about = Shared<[EraRequest]>([]), waiting = Shared<Shared<[FakeConversation]>?>(nil)
        let b = try await Bench(risk: risk) { d in
            d.makeConversation = { r, _, _, _ in
                about.value.append(r)
                guard let all = waiting.value, !all.value.isEmpty else { return FakeConversation() }
                return all.value.removeFirst()
            }
        }
        waiting.value = b.conversations
        try await b.online()
        return (b, about)
    }

    private func call(_ b: Bench, _ conversations: FakeConversation..., session: String = "s1") async throws -> CallSay {
        b.conversations.value = conversations
        b.link.phone(.callRequest(CallRequest(callId: "free", sessionId: session)))
        return try await b.say(1, call: "free")
    }

    private func speak(_ b: Bench, turn: Int) async throws {
        let blob = await b.link.put(wav)
        b.link.phone(.callUtterance(CallUtterance(callId: "free", turn: turn, audioBlobId: blob, durationMs: 900)))
    }

    private let hello = Step(text: "Merhaba, seni dinliyorum.", expects: .reply)

    private func told(_ words: String, _ text: String = "Tamam. Başka bir şey var mı?") -> Step {
        var s = Step(text: text, expects: .reply, heard: words)
        s.toldSoFar = Outcome(verdict: .instruct, text: words, spoken: true)
        s.asideSoFar = words
        return s
    }

    @Test func workGoesToTheSessionAsAMessage() async throws {
        let (b, about) = try await bench()
        let c = FakeConversation(opening: hello, steps: [told("Testleri çalıştır."),
            Step(text: "Tamam, ikisini de yapıyorum.", expects: .nothing, heard: "rengi de mavi yap", commit: Outcome(verdict: .instruct, text: "Testleri çalıştır. Rengi mavi yap.", spoken: true))])
        let first = try await call(b, c)
        #expect(first.text == "Merhaba, seni dinliyorum." && first.requestId == "" && first.expects == .reply)
        #expect(about.value.map(\.kind) == [.talk] && about.value[0].prompt == "Merhaba, seni dinliyorum." && about.value[0].summary.contains("idle"))
        try await speak(b, turn: 1)
        _ = try await b.say(2)
        // Nothing goes out before the user is finished.
        #expect(await b.service.inbox("s1", timeoutMs: 0).isEmpty)
        try await speak(b, turn: 2)
        #expect(try await b.say(3).text == "Tamam, ikisini de yapıyorum. Görüşmek üzere.")
        #expect(try await b.inbox() == InboxMessage(id: try #require(await b.service.state.inbox.first?.messageId), text: "[Telefonda söyledi] Testleri çalıştır. Rengi mavi yap.", requestId: nil))
        // The invented request never shows up anywhere.
        #expect(await b.link.requests.isEmpty)
        #expect(await b.service.state.requests.isEmpty)
        #expect(await b.link.chats.contains { $0.isSpoken && $0.text == "rengi de mavi yap" && $0.requestId == nil })
        #expect(await b.link.rings.isEmpty)
    }

    @Test func theCallKnowsWhetherTheSessionWorksOrIsAway() async throws {
        let (b, about) = try await bench()
        try await b.online(working: true)
        _ = try await call(b)
        #expect(about.value[0].summary.contains("working right now") && about.value[0].prompt == "Merhaba, seni dinliyorum.")
        try await b.hangUp("free")

        let (c, other) = try await bench()
        _ = try await c.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: true, online: false)
        _ = try await call(c, FakeConversation(steps: [Step(text: "Tamam.", expects: .nothing, heard: "x", commit: Outcome(verdict: .instruct, text: "Testleri çalıştır.", spoken: true))]))
        #expect(other.value[0].prompt.contains("kapalı") && other.value[0].summary.contains("closed"))
        try await speak(c, turn: 1)
        _ = try await c.say(2)
        // It waits until the session is back.
        for _ in 0..<30 { await c.pass(60) }
        try await c.online()
        #expect(try await c.inbox().text == "[Telefonda söyledi] Testleri çalıştır.")
    }

    @Test func aSessionThatIsSwitchedOffOrUnknownDoesNotAnswer() async throws {
        let (b, about) = try await bench()
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: false, online: true)
        for (id, session) in [("a", "s1"), ("b", "nobody")] { b.link.phone(.callRequest(CallRequest(callId: id, sessionId: session))) }
        #expect(try await eventually { let e = await b.link.ends; return e.count == 2 ? e : nil } == [CallEnd(callId: "a", reason: .finished), CallEnd(callId: "b", reason: .finished)])
        #expect(await b.service.call == nil)
        #expect(about.value.isEmpty)
    }

    @Test func whatWaitsIsSettledFirst() async throws {
        let (b, about) = try await bench()
        let r = try await b.request()
        let one = FakeConversation(steps: [Step(text: "Tamam, ilettim.", expects: .nothing, heard: "evet", commit: Outcome(verdict: .allow, spoken: true))])
        let two = FakeConversation(opening: Step(text: "Başka bir şey var mı?", expects: .reply),
                                   steps: [Step(text: "Tamam.", expects: .nothing, heard: "x", commit: Outcome(verdict: .instruct, text: "Rengi mavi yap.", spoken: true))])
        #expect(try await call(b, one, two).requestId == r.id)
        try await speak(b, turn: 1)
        let next = try await b.say(2)
        #expect(next.text == "Tamam, ilettim. Başka bir şey var mı?" && next.requestId == "" && next.expects == .reply)
        #expect(await b.status(r.id) == .decided)
        #expect(await one.greeted == true)
        #expect(await two.greeted == false)
        #expect(about.value.map(\.kind) == [.call, .talk])
        try await speak(b, turn: 2)
        #expect(try await b.say(3).expects == .nothing)
        #expect(try await b.inbox().text == "[Telefonda söyledi] Rengi mavi yap.")
    }

    /// They called to say something else: "I'll look at that later" does not end that.
    @Test func puttingOffWhatWaitsLeavesRoomForTheRest() async throws {
        let (b, _) = try await bench()
        let r = try await b.request()
        var later = Step(text: "Tamam, sonra bakarsın.", expects: .nothing, heard: "ona sonra bakarım")
        later.endsCall = true
        _ = try await call(b, FakeConversation(steps: [later]), FakeConversation(opening: Step(text: "Başka bir şey var mı?", expects: .reply)))
        try await speak(b, turn: 1)
        let next = try await b.say(2)
        #expect(next.text == "Tamam, sonra bakarsın. Başka bir şey var mı?" && next.expects == .reply && next.requestId == "")
        #expect(await b.status(r.id) == .open)
        try await b.hangUp("free")
        await b.pass(200)
        #expect(await b.link.rings.isEmpty)
    }

    @Test func aStoppedSessionThatAskedNothingIsNotBroughtUp() async throws {
        let b = try await Bench(asks: false)
        try await b.online()
        _ = try await b.request(.stopped)
        b.link.phone(.callRequest(CallRequest(callId: "free", sessionId: "s1")))
        #expect(try await b.say(1, call: "free").requestId == "")
    }

    @Test func hangingUpKeepsTheWork() async throws {
        // Between two sentences.
        let (b, _) = try await bench()
        _ = try await call(b, FakeConversation(opening: hello, steps: [told("Testleri çalıştır.")]))
        try await speak(b, turn: 1)
        _ = try await b.say(2)
        try await b.hangUp("free")
        #expect(try await b.inbox().text == "[Telefonda söyledi] Testleri çalıştır.")

        // While the last one is still being understood.
        let (c, _) = try await bench()
        let held = FakeConversation(opening: hello, steps: [told("Testleri çalıştır."), told("Testleri çalıştır. Rengi mavi yap.")])
        _ = try await call(c, held)
        try await speak(c, turn: 1)
        _ = try await c.say(2)
        await held.hold()
        try await speak(c, turn: 2)
        _ = try await eventually { await held.heard.count == 2 ? true : nil }
        try await c.hangUp("free")
        #expect(await c.service.inbox("s1", timeoutMs: 0).isEmpty)
        await held.release()
        #expect(try await c.inbox().text == "[Telefonda söyledi] Testleri çalıştır. Rengi mavi yap.")
        #expect(await c.service.inbox("s1", timeoutMs: 0).isEmpty)
    }

    /// Down again before the first sentence: nothing was said, nothing is left behind.
    @Test func hangingUpDuringTheOpening() async throws {
        for hasRequest in [false, true] {
            let gate = AsyncStream.makeStream(of: Void.self), made = Shared<[FakeConversation]>([])
            let b = try await Bench { d in
                d.makeConversation = { _, _, _, _ in
                    for await _ in gate.stream { break }
                    let c = FakeConversation()
                    made.value.append(c)
                    return c
                }
            }
            try await b.online()
            let r = hasRequest ? try await b.request() : nil
            b.link.phone(.callRequest(CallRequest(callId: "free", sessionId: "s1")))
            _ = try await eventually { await b.service.call }
            try await b.hangUp("free")
            gate.continuation.finish()
            _ = try await eventually("the late conversation is closed") { await made.value.first?.isClosed == true ? true : nil }
            #expect(await b.link.says.isEmpty)
            #expect(await b.service.state.inbox.isEmpty)
            #expect(await b.service.leaving.isEmpty)
            if let r { #expect(await b.status(r.id) == .open) }
        }
    }

    @Test func silenceEndsTheCallWithoutAMessage() async throws {
        let (b, _) = try await bench()
        _ = try await call(b, FakeConversation(opening: hello))
        // The phone never sends anything again.
        await b.pass(120)
        #expect(await b.service.call == nil)
        #expect(await b.service.inbox("s1", timeoutMs: 0).isEmpty)
        // It is there but hears nothing.
        let (c, _) = try await bench()
        var end = Step(text: "Seni duyamadım. İstersen sohbete yazabilirsin.", expects: .nothing)
        end.endsCall = true
        _ = try await call(c, FakeConversation(opening: hello, steps: [end]))
        try await speak(c, turn: 1)
        #expect(try await c.say(2).text.hasSuffix("Görüşmek üzere."))
        #expect(await c.service.inbox("s1", timeoutMs: 0).isEmpty)
    }

    /// While the session waits in a dialog the words would be taken for its answer.
    @Test func workWaitsForAnOpenDialog() async throws {
        let (b, _) = try await bench()
        let r = try await b.request(.permission, risk: .high)
        var later = Step(text: "Tamam, sonra bakarsın.", expects: .nothing, heard: "sonra")
        later.endsCall = true
        _ = try await call(b, FakeConversation(steps: [later]), FakeConversation(steps: [Step(text: "Tamam.", expects: .nothing, heard: "x", commit: Outcome(verdict: .instruct, text: "Testleri çalıştır.", spoken: true))]))
        try await speak(b, turn: 1); _ = try await b.say(2)
        try await speak(b, turn: 2); _ = try await b.say(3)
        await b.pass(30)
        #expect(await b.service.inbox("s1", timeoutMs: 0).isEmpty)
        let reading = Task { await b.service.inbox("s1", timeoutMs: 60_000) }
        try await b.settle()
        b.link.phone(.decision(b.phone.decide(r, .deny)))
        _ = try await eventually { await b.status(r.id) == .decided ? true : nil }
        #expect(await b.service.nextWake() == b.clock.now + 3_000)
        await b.pass(2.9)
        #expect(await b.service.state.inbox.first?.handedOutAt == nil)
        await b.pass(0.1)
        #expect(await reading.value.map(\.text) == ["[Telefonda söyledi] Testleri çalıştır."])
    }

    /// A chat message is something else: typed on purpose, and it names what it answers.
    @Test func aStoppedSessionBlocksNothing() async throws {
        let (b, _) = try await bench()
        _ = try await b.request(.stopped)
        await b.service.passAside("Testleri çalıştır.", session: "s1", isTalk: true)
        #expect(try await b.inbox().text == "[Telefonda söyledi] Testleri çalıştır.")
    }

    /// A question came up during the call. Handed out while it is being talked about, the words would pass for its answer.
    @Test func wordsWaitWhileTheCallIsAboutAQuestion() async throws {
        let (b, _) = try await bench()
        let work = Step(text: "Tamam.", expects: .nothing, heard: "x", commit: Outcome(verdict: .instruct, text: "Testleri çalıştır.", spoken: true))
        let yes = Step(text: "Tamam, ilettim.", expects: .nothing, heard: "evet", commit: Outcome(verdict: .allow, spoken: true))
        _ = try await call(b, FakeConversation(opening: hello, steps: [work]), FakeConversation(steps: [yes]))
        let r = try await b.request(.stopped)
        let reading = Task { await b.service.inbox("s1", timeoutMs: 60_000) }
        try await b.settle()
        try await speak(b, turn: 1)
        #expect(try await b.say(2).requestId == r.id)
        await b.pass(1)
        #expect(await b.service.state.inbox.map(\.handedOutAt) == [nil])
        try await speak(b, turn: 2)
        _ = try await b.say(3)
        #expect(await b.status(r.id) == .decided)
        // First the decision, then the words.
        await b.pass(2.9)
        #expect(await b.service.state.inbox.map(\.handedOutAt) == [nil])
        await b.pass(0.2)
        #expect(await reading.value.map(\.text) == ["[Telefonda söyledi] Testleri çalıştır."])
    }

    /// Put off, the question stays open, and the words need not wait for it.
    @Test func wordsGoOutWhenTheCallIsOver() async throws {
        let (b, _) = try await bench()
        let work = Step(text: "Tamam.", expects: .nothing, heard: "x", commit: Outcome(verdict: .instruct, text: "Testleri çalıştır.", spoken: true))
        _ = try await call(b, FakeConversation(opening: hello, steps: [work]), FakeConversation())
        let r = try await b.request(.stopped)
        try await speak(b, turn: 1)
        #expect(try await b.say(2).requestId == r.id)
        #expect(await b.service.inbox("s1", timeoutMs: 0).isEmpty)
        try await b.hangUp("free")
        #expect(try await b.inbox().text == "[Telefonda söyledi] Testleri çalıştır.")
        #expect(await b.status(r.id) == .open)
    }

    private func notices(_ b: Bench) async -> [String] { await b.link.chats.filter { $0.author == .system && $0.text.contains("iletemedim") }.map(\.text) }
    private let notice = "Telefonda söylediğin şunu iletemedim: “Testleri çalıştır.”"

    /// The session was closed over the weekend.
    @Test func wordsWaitAWeekAndAreNeverDroppedInSilence() async throws {
        let (b, _) = try await bench()
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: true, online: false)
        await b.service.passAside("Testleri \(ApprovalNote.text) çalıştır. \(ApprovalNote.text)", session: "s1", isTalk: true)
        await b.pass(3 * 86_400)
        #expect(await b.service.state.inbox.count == 1)
        #expect(await notices(b).isEmpty)
        await b.pass(5 * 86_400)
        #expect(await b.service.state.inbox.isEmpty)
        #expect(try await eventually { let n = await notices(b); return n.isEmpty ? nil : n } == [notice])
    }

    /// Cleaning up at the start must not take away the chat the words belong to.
    @Test func aSessionWithWaitingWordsIsKept() {
        var s = ServiceState()
        for id in ["old", "waiting"] { s.sessions.append(StoredSession(info: SessionInfo(id: id, name: id, project: "p", isEnabled: true, isOnline: false, lastActivityAt: 0), cwd: "/tmp", hasPlugin: true)) }
        s.inbox = [InboxItem(messageId: "m", sessionId: "waiting", receivedAt: 0, text: "x")]
        s.prune(now: 30 * 86_400_000)
        #expect(s.sessions.map(\.info.id) == ["waiting"])
    }

    @Test func theSessionCouldNotTakeTheWords() async throws {
        let (b, _) = try await bench()
        await b.service.passAside("Testleri çalıştır.", session: "s1", isTalk: true)
        let id = try await b.inbox().id
        await b.service.acknowledge(messageId: id, delivered: false)
        // Repeating it changes nothing.
        await b.service.acknowledge(messageId: id, delivered: false)
        #expect(try await eventually { let n = await notices(b); return n.isEmpty ? nil : n } == [notice])
        await b.service.passAside("Rengi mavi yap.", session: "s1", isTalk: true)
        try await b.service.acknowledge(messageId: await b.inbox().id, delivered: true)
        try await b.settle()
        #expect(await notices(b).count == 1)
    }

    /// The request closes because its session is gone. Closed for now, it gets the words later; switched off, the user hears about it.
    @Test(arguments: [true, false]) func wordsOutliveTheirSession(_ isOn: Bool) async throws {
        let (b, _) = try await bench()
        let r = try await b.request(.permission)
        await b.service.keep("Testleri çalıştır.", for: r.id)
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: isOn, online: false)
        for _ in 0..<30 { await b.pass(60) }
        #expect(await b.status(r.id) == .cancelled)
        if isOn {
            try await b.online()
            #expect(try await b.inbox().text == "[Telefonda söyledi] Testleri çalıştır.")
            #expect(await notices(b).isEmpty)
        } else {
            #expect(try await eventually { let n = await notices(b); return n.isEmpty ? nil : n } == [notice])
        }
    }

    /// An early "evet" must not count for words that the phone had not reached.
    @Test func onlyWhatThePhoneCanHaveSaidWasHeard() async throws {
        let (b, _) = try await bench()
        let text = "Canlı veritabanındaki eski fatura tablosunu ve bütün yedeklerini siliyorum. Onaylıyor musun?"
        var on = Step(text: text, expects: .confirmation)
        on.resumes = true
        let c = FakeConversation(opening: Step(text: text, expects: .confirmation), steps: [on, on, Step(text: "Tamam.", expects: .reply)])
        _ = try await call(b, c)
        for (turn, seconds) in [(1, 1.9), (2, 1.9), (3, 30.0)] {
            await b.pass(seconds)
            b.link.phone(.callUtterance(CallUtterance(callId: "free", turn: turn, audioBlobId: await b.link.put(wav), durationMs: 900, interrupts: true)))
            _ = try await b.say(turn + 1, call: "free")
        }
        // One second each time, and the second one goes on where the first stopped.
        #expect(await c.over == [String(text.prefix(22)), String(text.prefix(44)), text])
    }

    /// "Yes, and one more thing." The decision counts at once, and the call goes on.
    @Test func aDecisionWithMoreToCome() async throws {
        for goesOn in [true, false] {
            let (b, _) = try await bench()
            let r = try await b.request(.stopped)
            var yes = Step(text: "Tamam, devam ediyorum.", expects: .nothing, heard: "evet", commit: Outcome(verdict: .allow, spoken: true))
            yes.goesOn = goesOn
            let ring = try await b.answeredCall(FakeConversation(steps: [yes]), after: 16)
            b.conversations.value = [FakeConversation(opening: Step(text: "Başka bir şey var mı?", expects: .reply))]
            await b.speak(ring, turn: 1)
            #expect(try await b.say(2).text == "Tamam, devam ediyorum. \(goesOn ? "Başka bir şey var mı?" : "Görüşmek üzere.")")
            #expect(await b.status(r.id) == .decided)
        }
    }

    /// "Let's talk later" hands over what was told and is still a goodbye, unless they called to say something of their own.
    @Test func aGoodbyeWithWordsEndsTheCall() async throws {
        for isOwnCall in [false, true] {
            let (b, _) = try await bench()
            let r = try await b.request(.stopped)
            var later = Step(text: "Tamam, söylediklerini ilettim.", expects: .nothing, heard: "sonra", commit: Outcome(verdict: .instruct, text: "Yazıyı büyüt.", spoken: true))
            later.endsCall = true
            let c = FakeConversation(steps: [later]), other = FakeConversation(opening: Step(text: "Başka bir şey var mı?", expects: .reply))
            if isOwnCall {
                _ = try await call(b, c, other)
                try await speak(b, turn: 1)
                #expect(try await b.say(2).text == "Tamam, söylediklerini ilettim. Başka bir şey var mı?")
            } else {
                let ring = try await b.answeredCall(c, after: 16)
                _ = try await b.request(.call)
                await b.speak(ring, turn: 1)
                #expect(try await b.say(2).text == "Tamam, söylediklerini ilettim. Görüşmek üzere.")
            }
            #expect(try await b.service.wait(r.id, timeoutMs: 0).outcome?.text == "Yazıyı büyüt.")
        }
    }
}
