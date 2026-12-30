import EraCore
import EraVoice
import Foundation
import Testing
@testable import EraService

@Suite struct LifecycleTests {
    @Test func aRequestReachesThePhoneAndATapReachesTheSession() async throws {
        let b = try await Bench()
        let r = try await b.request(.permission, risk: .medium)
        #expect(r.sessionName == "Ödeme sayfası" && r.status == .open && r.risk == .medium)
        #expect(await b.link.chats.contains { $0.requestId == r.id && $0.author == .agent })
        #expect(b.awake.value)
        let alerts = try await eventually { let s = await b.pusher.sent; return s.isEmpty ? nil : s }
        #expect(alerts.map(\.kind) == [.alert] && alerts[0].token == "bb22")

        let waiting = Task { try await b.service.wait(r.id, timeoutMs: 60_000) }
        try await b.settle()
        let d = b.phone.decide(r, .allow)
        b.link.phone(.decision(d))
        #expect(try await waiting.value == WaitResult(status: "decided", outcome: Outcome(verdict: .allow, spoken: false)))
        #expect(await b.status(r.id) == .decided)
        await b.service.markApplied(r.id)
        #expect(await b.status(r.id) == .applied)
        let receipt = try await eventually { await b.link.receipts.first }
        #expect(receipt.result == .accepted && receipt.decisionId == d.id)
        #expect(try await eventually { await b.link.requests.last { $0.status == .applied } }.outcome == "Onayladın")
        #expect(!b.awake.value)
        // A second reader still gets the same answer.
        #expect(try await b.service.wait(r.id, timeoutMs: 0).status == "decided")
    }

    @Test func onlyTheFirstDecisionCountsAndRepeatsAreHarmless() async throws {
        let b = try await Bench()
        let r = try await b.request()
        let first = b.phone.decide(r, .deny)
        b.link.phone(.decision(first))
        b.link.phone(.decision(b.phone.decide(r, .allow)))
        b.link.phone(.decision(first))
        let receipts = try await eventually { let x = await b.link.receipts; return x.count == 3 ? x : nil }
        #expect(receipts.map(\.result) == [.accepted, .alreadyDecided, .accepted])
        #expect(try await b.service.wait(r.id, timeoutMs: 0).outcome?.verdict == .deny)
    }

    @Test func highRiskTapWithoutFaceIDDoesNothing() async throws {
        let b = try await Bench(risk: .high)
        let r = try await b.request()
        b.link.phone(.decision(b.phone.decide(r, .allow)))
        #expect(try await eventually { await b.link.receipts.first }.result == .rejected)
        #expect(await b.status(r.id) == .open)
        b.link.phone(.decision(b.phone.decide(r, .allow, channel: .biometric)))
        _ = try await eventually { await b.link.receipts.last { $0.result == .accepted } }
        #expect(await b.status(r.id) == .decided)
    }

    @Test func callersCannotLowerTheRisk() async throws {
        let b = try await Bench(risk: .high)
        #expect(try await b.request(risk: .low).risk == .high)
        // Even if the policy itself were careless, a raised risk stays raised.
        let c = try await Bench(adjust: { $0.assessRisk = { _ in .low } })
        #expect(try await c.request(risk: .high).risk == .high)
    }

    @Test func optionsAndQuestionsAreAssessedToo() async throws {
        let seen = Shared<RiskInput?>(nil)
        let b = try await Bench(adjust: { $0.assessRisk = { seen.value = $0; return .low } })
        var i = b.input(.question)
        i.questions = [try EraJSON.decode(RequestInput.QuestionInput.self, from: Data(#"{"id":"Ne yapayım?","choices":["Kalsın",{"label":"Hepsini sil"}]}"#.utf8))]
        _ = try await b.service.createRequest(i, fromPlugin: true)
        #expect(seen.value!.prompt.contains("Ne yapayım?") && seen.value!.summary.contains("Hepsini sil"))
    }

    @Test func localAnswerStopsTheRinging() async throws {
        let b = try await Bench()
        let r = try await b.request()
        await b.pass(4)
        #expect(await b.link.rings.isEmpty)
        try await b.service.cancel(requestId: r.id, sessionId: nil, reason: .resolvedLocally)
        await b.pass(60)
        #expect(await b.link.rings.isEmpty)

        let second = try await b.request()
        await b.pass(6)
        let ring = try await b.ring()
        #expect(ring.requestId == second.id && ring.callerName == "Ödeme sayfası")
        try await b.service.cancel(requestId: nil, sessionId: "s1", reason: .resolvedLocally)
        #expect(try await eventually { await b.link.ends.first } == CallEnd(callId: ring.callId, reason: .answeredOnMac))
        #expect(try await b.service.wait(second.id, timeoutMs: 0) == WaitResult(status: "resolvedLocally"))
    }

    @Test func requestsExpireAfterADay() async throws {
        let b = try await Bench()
        let r = try await b.request(.stopped)
        let waiting = Task { try await b.service.wait(r.id, timeoutMs: 86_400_000) }
        try await b.settle()
        // The session stays in touch the whole time.
        b.clock.advance(24 * 3600 + 1)
        await b.service.tick()
        #expect(try await waiting.value.status == "expired")
        b.link.phone(.decision(b.phone.decide(r, .allow)))
        #expect(try await eventually { await b.link.receipts.first }.result == .expired)
    }

    @Test func waitTimesOutAndCanBeCancelled() async throws {
        let b = try await Bench()
        let r = try await b.request()
        let short = Task { try await b.service.wait(r.id, timeoutMs: 1000) }
        let cut = Task { try await b.service.wait(r.id, timeoutMs: 500_000) }
        try await b.settle()
        cut.cancel()
        #expect(try await cut.value.status == "waiting")
        await b.pass(1)
        #expect(try await short.value.status == "waiting")
        #expect(await b.status(r.id) == .open)
        await #expect(throws: EraFailure.self) { try await b.service.wait("yok", timeoutMs: 0) }
    }

    @Test func offlineSessionKeepsRequestsForAMinute() async throws {
        let b = try await Bench()
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: true, online: true)
        let r = try await b.request(.permission)
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: true, online: false)
        await b.pass(59)
        #expect(await b.status(r.id) == .open)
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: true, online: true)
        await b.pass(30)
        #expect(await b.status(r.id) == .open)
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: true, online: false)
        await b.pass(60)
        #expect(await b.status(r.id) == .cancelled)
    }

    @Test func aSilentPluginCountsAsGoneButASleepingMacDoesNot() async throws {
        let b = try await Bench()
        let r = try await b.request(.permission)
        await b.pass(3 * 3600)
        #expect(await b.status(r.id) == .open)
        for _ in 0..<5 { await b.pass(60) }
        #expect(await b.status(r.id) == .cancelled)
    }

    @Test func switchingOffWithdrawsRequests() async throws {
        let b = try await Bench()
        let r = try await b.request(.permission)
        let reply = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: false, online: true)
        #expect(reply == .init(enabled: false, phonePaired: true))
        #expect(await b.status(r.id) == .cancelled)
        // A session that never switched it on leaves no trace.
        _ = try await b.service.updateSession(id: "other", cwd: "/tmp", name: nil, enabled: false, online: true)
        #expect(await b.service.state.sessions.map(\.info.id) == ["s1"])
    }

    /// The user can write to a session before it has asked anything.
    @Test func thePhoneLearnsOfANewSession() async throws {
        let b = try await Bench(name: nil)
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: true, online: true)
        let s = try await eventually("session on the phone") { await b.link.sent.compactMap { if case .session(let s) = $0 { s } else { nil } }.last }
        #expect(s.id == "s1" && s.name == "proje" && s.isEnabled && s.isOnline)
    }

    @Test func thePhoneSeesThatClaudeIsWorking() async throws {
        let b = try await Bench(name: nil)
        func isWorking() async -> Bool? { await b.service.state.sessions.first?.info.isWorking }
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: true, online: true, working: true)
        _ = try await eventually { await b.link.sent.last { if case .session(let s) = $0 { s.isWorking == true } else { false } } }
        #expect(await isWorking() == true)
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: true, online: true)
        #expect(await isWorking() == false)
        // Nobody works in a session that went away.
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: true, online: false, working: true)
        #expect(await isWorking() == false)
    }

    @Test func aNewStopReplacesTheOldOne() async throws {
        let b = try await Bench()
        let old = try await b.request(.stopped), new = try await b.request(.stopped)
        #expect(await b.status(old.id) == .cancelled)
        #expect(await b.status(new.id) == .open)
    }

    @Test func aVanishedCommandWithdrawsItsRequest() async throws {
        let b = try await Bench()
        let id = try await b.service.createRequest(b.input(session: "yerel:/tmp"), fromPlugin: false, needsWaiter: true)
        let waiting = Task { try await b.service.wait(id, timeoutMs: 600_000) }
        try await b.settle()
        await b.pass(80); await b.pass(80)
        #expect(await b.status(id) == .open)
        waiting.cancel()
        _ = try await waiting.value
        await b.pass(61)
        #expect(await b.status(id) == .cancelled)
    }

    // MARK: Chat

    @Test func chatGoesThroughTheInbox() async throws {
        let b = try await Bench()
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: "x", enabled: true, online: true)
        let reading = Task { await b.service.inbox("s1", timeoutMs: 60_000) }
        try await b.settle()
        let m = ChatMessage(sessionId: "s1", author: .agent, text: "  rengi mavi yap ", isSpoken: true, delivery: .sending)
        b.link.phone(.chat(m))
        #expect(await reading.value == [InboxMessage(id: m.id, text: "rengi mavi yap", requestId: nil)])
        let echo = try await eventually { await b.link.chats.last { $0.id == m.id } }
        #expect(echo.author == .user && echo.delivery == .queued && !echo.isSpoken)
        // Handed out once; offered again only when nobody confirms it.
        #expect(await b.service.inbox("s1", timeoutMs: 0).isEmpty)
        await b.pass(80); await b.pass(41)
        #expect(await b.service.inbox("s1", timeoutMs: 0).map(\.id) == [m.id])
        await b.service.acknowledge(messageId: m.id, delivered: true)
        _ = try await eventually { await b.link.chats.last { $0.id == m.id && $0.delivery == .delivered } }
        await b.pass(80); await b.pass(80)
        #expect(await b.service.inbox("s1", timeoutMs: 0).isEmpty)
        // The phone may send the same message again after a lost connection.
        b.link.phone(.chat(m))
        try await b.settle()
        #expect(await b.service.inbox("s1", timeoutMs: 0).isEmpty)
    }

    @Test func highRiskNeedsFaceIDInTextToo() async throws {
        let b = try await Bench(risk: .high)
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: true, online: true)
        let r = try await b.request(.permission)
        b.link.phone(.chat(ChatMessage(sessionId: "s1", author: .user, text: "Evet, sil")))
        let m = try await eventually { await b.service.inbox("s1", timeoutMs: 0).first }
        #expect(m.text == "Evet, sil " + ApprovalNote.text)
        b.link.phone(.decision(b.phone.decide(r, .instruct, text: "Evet, sil")))
        _ = try await eventually { await b.link.receipts.last }
        #expect(try await b.service.wait(r.id, timeoutMs: 0).outcome?.text == "Evet, sil " + ApprovalNote.text)
        #expect(await b.link.requests.last { $0.id == r.id }?.outcome == "Notun: Evet, sil")
        // The note was no approval, so a "Tamam" after it is none either.
        await b.service.acknowledge(messageId: m.id, delivered: true)
        b.clock.advance(1)
        b.link.phone(.chat(ChatMessage(sessionId: "s1", author: .user, text: "Tamam")))
        #expect(try await eventually { await b.service.inbox("s1", timeoutMs: 0).first }.text == "Tamam " + ApprovalNote.text)
    }

    /// A session that stopped has no button. What the user types there is the answer, as if typed on the Mac.
    @Test(arguments: [
        ["Eski üç tabloyu sileyim mi?", "Yedeklerini aldım, istediğin an geri yükleyebilirim."], ["Hepsi hazır.", "Production ortamına deploy edeyim mi?"], ["Testler geçti."],
    ]) func aTypedAnswerToAStoppedSessionStaysAsItIs(words: [String]) async throws {
        let b = try await Bench { $0.assessRisk = Dependencies.live.assessRisk; $0.needsAnswer = Dependencies.live.needsAnswer }
        try await b.online()
        for w in words { _ = try await b.service.reply(sessionId: "s1", cwd: "/tmp/proje", text: w) }
        func write(_ text: String, about: String? = nil) async throws {
            b.link.phone(.chat(ChatMessage(sessionId: "s1", author: .user, text: text, requestId: about)))
            let m = try await b.inbox()
            #expect(m.text == text)
            await b.service.acknowledge(messageId: m.id, delivered: true)
        }
        try await write("evet yap")
        var i = b.input(.stopped)
        i.detail = "Eski tabloyu sileyim mi?"; i.prompt = i.detail
        let id = try await b.service.createRequest(i, fromPlugin: true)
        #expect(try await eventually { await b.link.requests.last { $0.id == id } }.risk == .high)
        try await write("evet, sil", about: id)
        b.clock.advance(1)
        try await b.service.cancel(requestId: id, sessionId: nil, reason: .resolvedLocally, byChat: true)
        try await write("evet, sil hepsini")
    }

    /// The words that the chat shows already still count: "Göndereyim mi?" alone would not tell what is sent.
    @Test func theRiskIsJudgedByTheWholeAnswer() async throws {
        let b = try await Bench { $0.assessRisk = Dependencies.live.assessRisk; $0.needsAnswer = Dependencies.live.needsAnswer }
        var i = b.input(.stopped)
        i.detail = "Ahmet Bey'e gidecek teklif maili hazır, taslağı masaüstüne koydum.\n\nFiyatı 40 bin lira olarak yazdım.\n\nGöndereyim mi?"
        i.summary = i.detail?.replacingOccurrences(of: "\n\n", with: " ")
        i.newDetail = " Göndereyim mi?\n"
        let id = try await b.service.createRequest(i, fromPlugin: true)
        let r = try await eventually { await b.link.requests.last { $0.id == id } }
        #expect(r.risk == .high && r.detail == i.detail && r.newDetail == "Göndereyim mi?")
    }

    @Test func manyMessagesMakeOneSound() async throws {
        let b = try await Bench()
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: true, online: true)
        func levels() async -> [String] {
            await b.pusher.sent.filter { $0.kind == .alert }.compactMap { try? EraJSON.decode(JSONValue.self, from: $0.payload)["aps"]?["interruption-level"]?.string }
        }
        func say(_ isLast: Bool = false) async throws {
            let n = await levels().count
            _ = try await b.service.reply(sessionId: "s1", cwd: "/tmp/proje", text: "Bakıyorum.", isLast: isLast)
            _ = try await eventually { await levels().count > n ? true : nil }
        }
        try await say(); try await say(); try await say(true)
        #expect(await levels() == ["active", "passive", "passive"])
        for _ in 0..<2 { b.clock.advance(40); try await say() }
        try await say(true)
        #expect(await levels().suffix(3) == ["passive", "passive", "active"], "the end of a long turn is heard")
        // The ring that follows is the interruption.
        let n = await levels().count
        _ = try await b.request()
        #expect(try await eventually { let l = await levels(); return l.count > n ? l.last : nil } == "passive")
    }

    @Test func anAnswerByChatIsNotCalledAnAnswerOnTheMac() async throws {
        let b = try await Bench()
        let r = try await b.request()
        try await b.service.cancel(requestId: r.id, sessionId: nil, reason: .resolvedLocally, byChat: true)
        let closed = try await eventually { await b.link.requests.last { $0.id == r.id && !$0.status.isOpen } }
        #expect(closed.status == .resolvedLocally && closed.outcome == "Sohbetten cevapladın")
    }

    @Test func chatToASessionThatCannotListenFails() async throws {
        let b = try await Bench()
        let m = ChatMessage(sessionId: "yok", author: .user, text: "selam")
        b.link.phone(.chat(m))
        #expect(try await eventually { await b.link.chats.last { $0.id == m.id } }.delivery == .failed)
    }

    /// `era call` outside Claude Code: no plugin reads the chat, but the command waits for the answer.
    @Test func chatAboutAnOpenQuestionAnswersASessionWithoutThePlugin() async throws {
        for risk in [Risk.low, .high] {
            let b = try await Bench(risk: risk)
            let id = try await b.service.createRequest(b.input(session: "yerel:/tmp/proje"), fromPlugin: false, needsWaiter: true)
            _ = try await eventually { await b.link.requests.last { $0.id == id } }
            let waiting = Task { try await b.service.wait(id, timeoutMs: 60_000) }
            func write(_ text: String, session: String = "yerel:/tmp/proje", about: String?) async throws -> ChatMessage.Delivery {
                let m = ChatMessage(sessionId: session, author: .user, text: text, requestId: about)
                b.link.phone(.chat(m))
                return try await eventually { await b.link.chats.last { $0.id == m.id } }.delivery
            }
            // Without a subject, without words or from another chat it answers nothing.
            #expect(try await write("evet", about: nil) == .failed)
            #expect(try await write("  ", about: id) == .failed)
            #expect(try await write("evet", session: "s2", about: id) == .failed)
            #expect(await b.status(id) == .open)
            #expect(try await write(" evet, mavi olsun ", about: id) == .delivered)
            let note = risk == .high ? " " + ApprovalNote.text : ""
            #expect(try await waiting.value == WaitResult(status: "decided", outcome: Outcome(verdict: .instruct, text: "evet, mavi olsun" + note, spoken: false)))
            #expect(try await eventually { await b.link.requests.last { $0.id == id && !$0.status.isOpen } }.outcome == "Notun: evet, mavi olsun")
            #expect(try await write("bir de kırmızı", about: id) == .failed)
        }
    }

    @Test func chatToThePluginDoesNotCloseTheRequest() async throws {
        let b = try await Bench()
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: true, online: true)
        let r = try await b.request()
        b.link.phone(.chat(ChatMessage(sessionId: "s1", author: .user, text: "mavi olsun", requestId: r.id)))
        #expect(try await eventually { await b.service.inbox("s1", timeoutMs: 0).first }.requestId == r.id)
        #expect(await b.status(r.id) == .open)
    }

    // MARK: Files

    @Test func attachmentsAreUploadedWithRetries() async throws {
        let b = try await Bench()
        let file = b.home.root.deletingLastPathComponent().appendingPathComponent("not-\(UUID().uuidString).txt")
        try Data("merhaba".utf8).write(to: file)
        await b.link.failUploads([RelayError.offline, RelayError.http(500)])
        let r = try await b.request(images: [file.path])
        #expect(r.attachments.map(\.number) == [1])
        #expect(await b.link.blobs[r.attachments[0].id] == Data("merhaba".utf8))
        // The relay's "too large" is final: the request goes out without the file and says so.
        await b.link.failUploads([RelayError.http(413)])
        let second = try await b.request(images: [file.path])
        #expect(second.attachments.isEmpty)
        _ = try await eventually { await b.link.chats.last { $0.author == .system } }
        try await b.service.cancel(requestId: nil, sessionId: "s1", reason: .cancelled)
        #expect(try FileManager.default.contentsOfDirectory(atPath: b.home.files.path).isEmpty)
        await #expect(throws: EraFailure.self) { try await b.request(images: ["/yok.png"]) }
    }

    @Test func pushTextIsRedactedAndDeadTokensAreDropped() async throws {
        let b = try await Bench()
        var i = b.input(.permission)
        i.detail = "curl -H 'Authorization: Bearer cokgizli12345' https://x"
        _ = try await b.service.createRequest(i, fromPlugin: true)
        let p = try await eventually { await b.pusher.sent.first }
        let box = try EraJSON.decode(JSONValue.self, from: p.payload)["era"]!.string!
        let key = try SettingsStore(home: b.home).load().1.pairing!
        let shown = try key.channel(role: .phone).openPush(AlertContent.self, box, kind: "alert")
        #expect(shown.body.contains("curl") && !shown.body.contains("cokgizli"))
        #expect(!String(decoding: p.payload, as: UTF8.self).contains("curl"))

        await b.pusher.answer(.tokenGone)
        _ = try await b.request()
        _ = try await eventually { await b.service.state.phone?.hello.alertToken == nil ? true : nil }
        #expect(await b.service.status().problem != nil)
    }

    // MARK: Pairing

    @Test func otherKeysAreIgnoredUntilPairingAgain() async throws {
        let b = try await Bench()
        b.link.phone(.hello(Phone().hello))
        var renamed = b.phone.hello
        renamed.deviceName = "Yeni ad"
        b.link.phone(.hello(renamed))
        _ = try await eventually { await b.service.state.phone?.hello.deviceName == "Yeni ad" ? true : nil }
        #expect(await b.service.state.phone?.hello.tapKey == b.phone.hello.tapKey)

        let r = try await b.request()
        let offer = try await b.service.pair()
        let code = try PairingCode(url: #require(URL(string: offer.url)))
        #expect(code.room == "r2" && code.code == "c2" && code.macName == "Test Mac")
        #expect(await b.service.state.phone == nil)
        #expect(try SettingsStore(home: b.home).load().1.pairing?.rootKey == code.key)
        // The open request moves on to the next phone.
        #expect(await b.status(r.id) == .open)
    }

    @Test func nothingIsAcceptedBeforeHello() async throws {
        let b = try await Bench(paired: false)
        let id = try await b.service.createRequest(b.input(), fromPlugin: true)
        let r = try #require(await b.service.state.requests.first?.request)
        b.link.phone(.decision(b.phone.decide(r, .allow)))
        try await b.settle()
        #expect(await b.status(id) == .open)
        await b.pass(20)
        #expect(await b.link.rings.isEmpty)
    }

    @Test func snapshotStaysBelowTheRelaysLimit() async throws {
        let b = try await Bench()
        for n in 0..<8 {
            var i = b.input(.plan, session: "s\(n)")
            i.detail = String(repeating: "ğüşiöç ", count: 4200)
            _ = try await b.service.createRequest(i, fromPlugin: true)
        }
        _ = try await eventually { await b.service.state.requests.allSatisfy(\.isPublished) ? true : nil }
        await b.link.clear()
        b.link.phone(.syncRequest)
        _ = try await eventually { await b.link.snapshots.first }
        try await b.settle()
        for m in await b.link.sent { #expect(try EraJSON.encode(m).count <= Service.maxMessageBytes) }
        let ids = await Set(b.link.snapshots.flatMap(\.requests).map(\.id) + b.link.requests.map(\.id))
        #expect(ids.count == 8)
    }

    // MARK: Answers that arrive late

    @Test func theLastDecisionWinsWhenSeveralArriveLate() async throws {
        let b = try await Bench(risk: .high)
        let r = try await b.request()
        let old = b.phone.decide(r, .allow, channel: .biometric) { $0.createdAt = b.clock.now - 3_600_000 }
        b.link.phone(.decision(old))
        let new = b.phone.decide(r, .deny) { $0.createdAt = b.clock.now - 60_000 }
        b.link.phone(.decision(new))
        _ = try await eventually { await b.link.receipts.first }
        await b.pass(2)
        let receipts = try await eventually { let x = await b.link.receipts; return x.count == 2 ? x : nil }
        #expect(receipts.map(\.decisionId) == [old.id, new.id] && receipts.map(\.result) == [.alreadyDecided, .accepted])
        #expect(try await b.service.wait(r.id, timeoutMs: 0).outcome?.verdict == .deny)
        await b.pass(3)
        #expect(await b.link.receipts.count == 2)
    }

    /// The phone offers "Değiştir" 5 s after an answer: from then on the second answer has to win, whichever way it goes.
    @Test(arguments: [5, 6, 10, 25, 31, 40], [true, false]) func aChangedAnswerWins(age: Int, endsWithNo: Bool) async throws {
        let b = try await Bench()
        let r = try await b.request()
        let given = b.clock.now - Millis(age) * 1000
        let first = b.phone.decide(r, endsWithNo ? .allow : .deny) { $0.createdAt = given }
        let second = b.phone.decide(r, endsWithNo ? .deny : .allow) { $0.createdAt = given + 5_000 }
        b.link.phone(.decision(first))
        // The phone sends the second one only once the relay has stored the first.
        _ = try await eventually { await b.service.isHeld(r.id) ? true : nil }
        await b.pass(1.5)
        b.link.phone(.decision(second))
        _ = try await eventually { await b.link.receipts.first { $0.decisionId == first.id && $0.result == .alreadyDecided } }
        await b.pass(2)
        #expect(try await b.service.wait(r.id, timeoutMs: 0).outcome?.verdict == (endsWithNo ? .deny : .allow))
        #expect(try await eventually { await b.link.receipts.first { $0.decisionId == second.id } }.result == .accepted)
    }

    /// Face ID and a slow connection take a moment; no fresh answer waits.
    @Test func aFreshAnswerCountsAtOnce() async throws {
        for (age, risk) in [(0, Risk.low), (1_000, .high), (3_500, .high)] {
            let b = try await Bench(risk: risk)
            let r = try await b.request()
            b.link.phone(.decision(b.phone.decide(r, .allow, channel: risk == .high ? .biometric : .tap) { $0.createdAt = b.clock.now - Millis(age) }))
            #expect(try await eventually { await b.link.receipts.first }.result == .accepted)
            #expect(await b.status(r.id) == .decided)
        }
    }

    @Test func aSingleLateApprovalStillCounts() async throws {
        let b = try await Bench(risk: .high)
        let r = try await b.request()
        b.link.phone(.decision(b.phone.decide(r, .allow, channel: .biometric) { $0.createdAt = b.clock.now - 3_600_000 }))
        _ = try await eventually { await b.service.isHeld(r.id) ? true : nil }
        #expect(await b.status(r.id) == .open)
        #expect(await b.service.nextWake() == b.clock.now + 2_000)
        // It must not ring for something that is about to be settled.
        await b.pass(1.9)
        #expect(await b.status(r.id) == .open)
        await b.pass(0.1)
        #expect(await b.status(r.id) == .decided)
        #expect(try await eventually { await b.link.receipts.first }.result == .accepted)
        #expect(await b.link.rings.isEmpty)
    }

    @Test func ofTwoLateApprovalsTheNewerCounts() async throws {
        let b = try await Bench()
        var i = b.input()
        i.choices = [.init(label: "Mavi"), .init(label: "Yeşil")]
        let id = try await b.service.createRequest(i, fromPlugin: true)
        let r = try await eventually { await b.link.requests.last { $0.id == id } }
        for (choice, age) in [("1", 90_000), ("2", 60_000)] {
            b.link.phone(.decision(b.phone.decide(r, .answer, choice: choice) { $0.createdAt = b.clock.now - Millis(age) }))
        }
        _ = try await eventually { await b.link.receipts.first { $0.result == .alreadyDecided } }
        await b.pass(2)
        #expect(try await b.service.wait(id, timeoutMs: 0).outcome?.choiceId == "2")
    }

    /// A newer "no" may be waiting at the relay, so an old "yes" does not count before the connection is back.
    @Test func aLateApprovalWaitsForTheConnection() async throws {
        let b = try await Bench(risk: .high)
        let r = try await b.request()
        b.link.phone(.decision(b.phone.decide(r, .allow, channel: .biometric) { $0.createdAt = b.clock.now - 60_000 }))
        _ = try await eventually { await b.service.isHeld(r.id) ? true : nil }
        b.link.event(.disconnected)
        _ = try await eventually { await b.service.isLinkUp ? nil : true }
        await b.pass(10)
        #expect(await b.status(r.id) == .open)
        #expect(await b.service.nextWake() > b.clock.now + 20)
        b.link.event(.connected)
        _ = try await eventually { await b.service.isLinkUp ? true : nil }
        await b.pass(2.9)
        #expect(await b.status(r.id) == .open)
        b.link.phone(.decision(b.phone.decide(r, .deny) { $0.createdAt = b.clock.now - 20_000 }))
        _ = try await eventually { await b.link.receipts.first { $0.result == .alreadyDecided } }
        await b.pass(2)
        _ = try await eventually { await b.status(r.id) == .decided ? true : nil }
        #expect(try await b.service.wait(r.id, timeoutMs: 0).outcome?.verdict == .deny)
    }

    @Test func aLateApprovalSurvivesARestartAndWaitsForTheConnection() async throws {
        let b = try await Bench(risk: .high)
        let r = try await b.request()
        b.link.phone(.decision(b.phone.decide(r, .allow, channel: .biometric) { $0.createdAt = b.clock.now - 60_000 }))
        _ = try await eventually { await b.service.isHeld(r.id) ? true : nil }
        await b.service.stop()
        // The second service gets a link that connects only when told.
        let link = QuietLink()
        let again = try await Bench(home: b.home, paired: false, risk: .high) { $0.makeLink = { _, _, _ in link } }
        await again.pass(10)
        #expect(await again.status(r.id) == .open)
        link.yield.yield(.connected)
        _ = try await eventually { await again.service.isLinkUp ? true : nil }
        await again.pass(2.9)
        #expect(await again.status(r.id) == .open)
        await again.pass(0.1)
        #expect(await again.status(r.id) == .decided)
    }

    /// The connection may have died while the Mac slept, and the service does not know yet.
    @Test func aLateApprovalDoesNotCountRightAfterSleep() async throws {
        for changesMind in [true, false] {
            let b = try await Bench(risk: .high)
            let r = try await b.request()
            b.link.phone(.decision(b.phone.decide(r, .allow, channel: .biometric) { $0.createdAt = b.clock.now - 60_000 }))
            _ = try await eventually { await b.service.isHeld(r.id) ? true : nil }
            await b.pass(60)
            #expect(await b.status(r.id) == .open)
            #expect(await b.service.nextWake() <= b.clock.now + 30_000)
            await b.pass(29)
            #expect(await b.status(r.id) == .open)
            if changesMind {
                b.link.phone(.decision(b.phone.decide(r, .deny) { $0.createdAt = b.clock.now - 20_000 }))
                _ = try await eventually { await b.link.receipts.first { $0.result == .alreadyDecided } }
                await b.pass(2)
            } else { await b.pass(1) }
            _ = try await eventually { await b.status(r.id) == .decided ? true : nil }
            #expect(try await b.service.wait(r.id, timeoutMs: 0).outcome?.verdict == (changesMind ? .deny : .allow))
        }
    }

    /// "Hangi dosyalar bunlar?" answers the call but approves nothing, and "evet, sil" is what follows.
    @Test func chatAfterAQuestionAboutADangerApprovesNothing() async throws {
        for (byChat, isMarked) in [(true, true), (false, false)] {
            let b = try await Bench(risk: .high)
            _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: true, online: true)
            let r = try await b.request()
            try await b.service.cancel(requestId: r.id, sessionId: nil, reason: .resolvedLocally, byChat: byChat)
            b.clock.advance(1)
            b.link.phone(.chat(ChatMessage(sessionId: "s1", author: .user, text: "Evet, sil hepsini")))
            let text = try await eventually { await b.service.inbox("s1", timeoutMs: 0).first }.text
            #expect(text == "Evet, sil hepsini" + (isMarked ? " " + ApprovalNote.text : ""))
        }
    }

    @Test func aRefusalThatSoundsLikeAnOrderIsMarked() async throws {
        let b = try await Bench(risk: .high)
        let r = try await b.request()
        b.link.phone(.decision(b.phone.decide(r, .deny, text: "Yok arşivleme, sil hepsini")))
        _ = try await eventually { await b.link.receipts.first }
        #expect(try await b.service.wait(r.id, timeoutMs: 0).outcome?.text == "Yok arşivleme, sil hepsini " + ApprovalNote.text)
        let second = try await b.request()
        b.link.phone(.decision(b.phone.decide(second, .instruct, text: "Hepsini sil", channel: .biometric)))
        _ = try await eventually { await b.link.receipts.count == 2 ? true : nil }
        #expect(try await b.service.wait(second.id, timeoutMs: 0).outcome?.text == "Hepsini sil")
    }

    @Test func chatAfterARefusedDangerApprovesNothing() async throws {
        let note = " " + ApprovalNote.text
        func chat(_ b: Bench, _ text: String, about: String? = nil) async throws -> String {
            b.clock.advance(1)
            b.link.phone(.chat(ChatMessage(sessionId: "s1", author: .user, text: text, requestId: about)))
            let m = try await eventually { await b.service.inbox("s1", timeoutMs: 0).first }
            await b.service.acknowledge(messageId: m.id, delivered: true)
            return m.text
        }
        func bench() async throws -> (Bench, EraRequest) {
            let b = try await Bench()
            _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: true, online: true)
            return (b, try await b.request(risk: .high))
        }
        let (denied, r) = try await bench()
        denied.link.phone(.decision(denied.phone.decide(r, .deny)))
        _ = try await eventually { await denied.link.receipts.first }
        #expect(try await chat(denied, "Evet sil hepsini") == "Evet sil hepsini" + note)
        // The next question ends it, unless the message names the old one.
        denied.clock.advance(1)
        _ = try await denied.request(.stopped)
        #expect(try await chat(denied, "Evet") == "Evet")
        #expect(try await chat(denied, "Evet sil", about: r.id) == "Evet sil" + note)

        // To answer "Hangi dosyalar bunlar?" Claude may need a harmless permission: the question before it still stands.
        let (asked, q) = try await bench()
        try await asked.service.cancel(requestId: q.id, sessionId: nil, reason: .resolvedLocally, byChat: true)
        asked.clock.advance(1)
        let look = try await asked.request(.permission, risk: .medium)
        #expect(try await chat(asked, "Olur", about: look.id) == "Olur" + note)
        asked.link.phone(.decision(asked.phone.decide(look, .allow)))
        _ = try await eventually { await asked.link.receipts.first }
        #expect(try await chat(asked, "Evet sil hepsini") == "Evet sil hepsini" + note)
        // A risky permission is a question of its own, and Face ID settles it.
        asked.clock.advance(1)
        let risky = try await asked.request(.permission, risk: .high)
        asked.link.phone(.decision(asked.phone.decide(risky, .allow, channel: .biometric)))
        _ = try await eventually { await asked.link.receipts.count == 2 ? true : nil }
        #expect(try await chat(asked, "Teşekkürler") == "Teşekkürler")

        // "Hangi dosyalar?" to a session that stopped leaves nothing behind: there the words are the answer.
        let (stopped, _) = try await bench()
        stopped.clock.advance(1)
        _ = try await stopped.request(.stopped, risk: .high)
        try await stopped.service.cancel(requestId: nil, sessionId: "s1", reason: .resolvedLocally, byChat: true)
        #expect(try await chat(stopped, "Evet sil") == "Evet sil")

        let (withdrawn, w) = try await bench()
        try await withdrawn.service.cancel(requestId: w.id, sessionId: nil, reason: .cancelled)
        #expect(try await chat(withdrawn, "Evet sil") == "Evet sil" + note)

        let (expired, _) = try await bench()
        expired.clock.advance(24 * 3600 + 1)
        await expired.service.tick()
        #expect(try await chat(expired, "Evet sil") == "Evet sil" + note)

        let (local, l) = try await bench()
        try await local.service.cancel(requestId: l.id, sessionId: nil, reason: .resolvedLocally)
        #expect(try await chat(local, "Evet sil") == "Evet sil")

        let (approved, a) = try await bench()
        approved.link.phone(.decision(approved.phone.decide(a, .allow, channel: .biometric)))
        _ = try await eventually { await approved.link.receipts.first }
        #expect(try await chat(approved, "Evet sil") == "Evet sil")
    }

    // MARK: Plugin and phone

    @Test func theNewestReaderGetsTheMessageAndSwitchingOffEndsThemAll() async throws {
        let b = try await Bench()
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: true, online: true)
        let old = Task { await b.service.inbox("s1", timeoutMs: 500_000) }
        try await b.settle()
        let new = Task { await b.service.inbox("s1", timeoutMs: 500_000) }
        try await b.settle()
        b.link.phone(.chat(ChatMessage(sessionId: "s1", author: .user, text: "devam et")))
        #expect(await new.value.map(\.text) == ["devam et"])
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: false, online: true)
        #expect(await old.value.isEmpty)
    }

    @Test func switchingOffWhileARequestIsBeingCreated() async throws {
        let gate = AsyncStream.makeStream(of: Void.self)
        let b = try await Bench(adjust: { $0.sessionName = { _, _ in for await _ in gate.stream { break }; return nil } })
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: "x", enabled: true, online: false)
        let creating = Task { try await b.service.createRequest(b.input(), fromPlugin: true) }
        _ = try await eventually { await b.service.session("s1")?.info.isOnline == true ? true : nil }
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: "x", enabled: false, online: true)
        gate.continuation.finish()
        await #expect(throws: EraFailure("Bu sohbette aramalar kapatıldı.")) { try await creating.value }
        #expect(await b.service.state.requests.isEmpty)
    }

    @Test func commandsNeedAPhone() async throws {
        let b = try await Bench(paired: false), refusal = EraFailure("Eşleşmiş telefon yok. Önce: era pair")
        for (cmd, args) in [("plugin.request", try JSONValue(encoding: b.input(.permission))),
                            ("call", try JSONValue(encoding: Service.CallArgs(request: b.input(), waits: true))),
                            ("message", try JSONValue(encoding: Service.MessageArgs(sessionId: "s", cwd: "/", text: "x", images: [])))] {
            await #expect(throws: refusal) { _ = try await b.service.handle(SocketCommand(cmd: cmd, args: args)) }
        }
        #expect(await b.service.state.requests.isEmpty)
    }

    @Test func aStartingAppDoesNotLoseItsAlertTokenAndAnUnpairedOneLosesBoth() async throws {
        let b = try await Bench()
        var h = b.phone.hello
        h.alertToken = nil; h.appVersion = "2"
        b.link.phone(.hello(h))
        _ = try await eventually { await b.service.state.phone?.hello.appVersion == "2" ? true : nil }
        #expect(await b.service.state.phone?.hello.alertToken == "bb22")
        h.voipToken = nil; h.appVersion = "3"
        b.link.phone(.hello(h))
        _ = try await eventually { await b.service.state.phone?.hello.appVersion == "3" ? true : nil }
        #expect(await b.service.state.phone?.hello.alertToken == nil)
    }

    @Test func refusedRingsStayVisibleWhileNotificationsWork() async throws {
        let b = try await Bench()
        _ = try await b.request()
        try await b.settle()
        await b.pusher.answer(.failed("TopicDisallowed"))
        await b.pass(6)
        _ = try await eventually { await b.service.status().problem }
        await b.pusher.answer(.sent(.sandbox))
        let before = await b.pusher.sent.count
        _ = try await b.request()
        _ = try await eventually { await b.pusher.sent.count > before ? true : nil }
        try await b.settle()
        #expect(await b.service.status().problem == "Arama bildirimi gönderilemedi (TopicDisallowed).")
    }
}

@Suite struct RecoveryTests {
    @Test func everythingSurvivesARestart() async throws {
        let home = try tempHome()
        let a = try await Bench(home: home)
        _ = try await a.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: true, online: true)
        let open = try await a.request(), decided = try await a.request(.permission)
        a.link.phone(.decision(a.phone.decide(decided, .deny, text: "hayır")))
        let m = ChatMessage(sessionId: "s1", author: .user, text: "bekle")
        a.link.phone(.chat(m))
        _ = try await eventually { await a.link.chats.last { $0.id == m.id } }
        await a.pass(70)
        let ring = try await a.ring()
        // No goodbye: the process is simply gone.

        let b = try await Bench(home: home, paired: false)
        #expect(await b.service.state.phone?.hello.tapKey == a.phone.hello.tapKey)
        #expect(await b.status(open.id) == .open)
        #expect(try await b.service.wait(decided.id, timeoutMs: 0).outcome == Outcome(verdict: .deny, text: "hayır", spoken: false))
        #expect(await b.service.inbox("s1", timeoutMs: 0).map(\.text) == ["bekle"])
        #expect(try await eventually { await b.link.ends.first } == CallEnd(callId: ring.callId, reason: .failed))
        #expect(try await eventually { await b.link.snapshots.first }.requests.contains { $0.id == open.id })
        // The interrupted ring counts as an attempt, and the retry is still planned.
        #expect(await b.service.state.requests.first { $0.request.id == open.id }?.ringAt != nil)
        // The old phone keeps working without pairing again.
        b.link.phone(.decision(a.phone.decide(open, .allow)))
        _ = try await eventually { await b.status(open.id) == .decided ? true : nil }
    }

    @Test func anInterruptedUploadContinues() async throws {
        let home = try tempHome()
        let file = home.root.deletingLastPathComponent().appendingPathComponent("not-\(UUID().uuidString).txt")
        try Data("dosya".utf8).write(to: file)
        let a = try await Bench(home: home, adjust: { $0.uploadRetry = 60 })
        await a.link.failUploads([RelayError.offline])
        let id = try await a.service.createRequest(a.input(images: [file.path]), fromPlugin: true)
        try await a.settle()
        #expect(await a.link.requests.isEmpty)
        let b = try await Bench(home: home, paired: false)
        let r = try await eventually { await b.link.requests.last { $0.id == id } }
        #expect(await b.link.blobs[r.attachments[0].id] == Data("dosya".utf8))
    }

    @Test func aDamagedStateFileIsSetAside() async throws {
        let home = try tempHome()
        try Data("{yarım".utf8).write(to: home.state)
        let b = try await Bench(home: home, paired: false)
        #expect(await b.service.state.requests.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.root.path).contains { $0.contains("bozuk") })
    }

    @Test func oldEntriesArePruned() {
        var s = ServiceState()
        for n in 0..<500 { s.messages.append(StoredMessage(message: ChatMessage(id: "\(n)", sessionId: "s", author: .agent, text: "x"))) }
        func session(_ id: String, _ settings: ChatSettings?) -> StoredSession {
            StoredSession(info: SessionInfo(id: id, name: id, project: id, isEnabled: true, isOnline: false, lastActivityAt: 0, settings: settings), cwd: "/", hasPlugin: true)
        }
        s.sessions = [session("old", nil), session("unpinned", ChatSettings(name: "x")), session("pinned", ChatSettings(isPinned: true, pinnedMessages: ["7"]))]
        s.inbox = [InboxItem(messageId: "3", sessionId: "s", receivedAt: 0)]
        s.prune(now: .now)
        #expect(s.sessions.map(\.info.id) == ["pinned"])
        #expect(s.messages.count == ServiceState.maxMessages + 2 && s.messages.prefix(2).map(\.message.id) == ["3", "7"] && s.messages.last?.message.id == "499")
    }
}
