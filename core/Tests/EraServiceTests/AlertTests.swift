import EraCore
import EraVoice
import Foundation
import Testing
@testable import EraService

@Suite struct AlertTests {
    private struct Shown { var content: AlertContent; var level: String?; var hasSound: Bool; var collapseId: String? }

    private func alerts(_ b: Bench) async throws -> [Shown] {
        let phone = try #require(try SettingsStore(home: b.home).load().1.pairing).channel(role: .phone)
        return try await b.pusher.sent.filter { $0.kind == .alert }.map { p in
            let v = try EraJSON.decode(JSONValue.self, from: p.payload)
            return Shown(content: try phone.openPush(AlertContent.self, #require(v["era"]?.string), kind: "alert"), level: v["aps"]?["interruption-level"]?.string,
                         hasSound: v["aps"]?["sound"] != nil, collapseId: p.collapseId)
        }
    }
    private func alert(_ b: Bench, _ n: Int = 0) async throws -> Shown {
        try await eventually("alert \(n)") { let a = try await alerts(b); return a.count > n ? a[n] : nil }
    }

    @Test func aMissedRingReplacesTheQuietNotification() async throws {
        let b = try await Bench()
        let r = try await b.request()
        let first = try await alert(b)
        #expect(first.level == "passive" && !first.hasSound && first.content.kind == .yesno && first.collapseId == r.id)
        await b.pass(6)
        _ = try await b.ring()
        await b.pass(41)
        let missed = try await alert(b, 1)
        #expect(missed.level == "active" && missed.hasSound && missed.content.kind == .missedCall && missed.collapseId == r.id && missed.content.requestId == r.id)
        #expect(missed.content.body == "Cevapsız sesli arama\nGöndereyim mi?\nForm hazır." && missed.content.actionHash == nil)
        // The phone may say itself that it did not ring, for example because of a focus.
        await b.pass(120)
        b.link.phone(.callEnd(CallEnd(callId: try await b.ring(1).callId, reason: .filtered)))
        #expect(try await alert(b, 2).content.kind == .missedCall)
    }

    /// Claude is blocked: somebody near the phone must hear it before it rings.
    @Test(arguments: [RequestKind.permission, .question, .plan]) func whatBlocksClaudeIsHeardAtOnce(_ kind: RequestKind) async throws {
        let b = try await Bench()
        let r = try await b.request(kind)
        let first = try await alert(b)
        #expect(first.level == "time-sensitive" && first.hasSound && first.collapseId == r.id)
        await b.pass(16)
        #expect(try await b.ring().requestId == r.id)
    }

    @Test func aDeclinedOrAnsweredRingIsNotMissed() async throws {
        let b = try await Bench()
        _ = try await b.request()
        await b.pass(6)
        b.link.phone(.callEnd(CallEnd(callId: try await b.ring().callId, reason: .declined)))
        #expect(try await eventually { await b.link.chats.last { $0.author == .system } }.text == "Aramayı reddettin. 30 dakika aranmayacaksın.")
        // The next question does not ring for a while, and it is no emergency.
        _ = try await b.request()
        #expect(try await alert(b, 1).level == "active")

        let c = try await Bench()
        _ = try await c.request()
        try await c.hangUp(try await c.answeredCall().callId)
        try await c.settle()
        #expect(try await alerts(c).count == 1)
    }

    @Test func onlyAQuestionThatCannotRingIsUrgent() async throws {
        let b = try await Bench(asks: false)
        var hello = b.phone.hello
        hello.voipToken = nil
        b.link.phone(.hello(hello))
        _ = try await eventually { await b.service.state.phone?.hello.voipToken == nil ? true : nil }
        _ = try await b.request()
        #expect(try await alert(b).level == "time-sensitive")
        _ = try await b.request(.stopped)
        let stopped = try await alert(b, 1)
        #expect(stopped.level == "active" && stopped.content.kind == .message && stopped.content.actionHash == nil)
    }

    @Test func whatANotificationMayDecide() async throws {
        func content(_ kind: RequestKind = .call, risk: Risk = .medium, _ change: (inout RequestInput) -> Void = { _ in }) async throws -> (AlertContent, EraRequest) {
            let b = try await Bench(risk: risk)
            var i = b.input(kind)
            change(&i)
            let id = try await b.service.createRequest(i, fromPlugin: true)
            let r = try await eventually { await b.link.requests.last { $0.id == id } }
            return (try await alert(b).content, r)
        }
        var (a, r) = try await content { $0.yesLabel = "Evet, gönder" }
        #expect(a.kind == .yesno && a.isComplete == true && a.actionHash == r.actionHash && a.yesTitle == "Evet, gönder" && a.body == "Göndereyim mi?\nForm hazır.")
        (a, r) = try await content(.permission) { $0.toolName = "Bash"; $0.detail = "npm test"; $0.prompt = nil }
        #expect(a.kind == .yesno && a.yesTitle == "İzin ver" && a.body == "İzin veriyor musun?\nnpm test" && a.actionHash == r.actionHash)
        // More than the notification can show.
        for change in [{ $0.detail = "npm test\nnpm run build" }, { $0.detail = String(repeating: "x", count: 500) }, { $0.detail = "curl -H 'Authorization: Bearer cokgizli12345' https://x" }] as [(inout RequestInput) -> Void] {
            (a, _) = try await content(.permission) { $0.toolName = "Bash"; change(&$0) }
            #expect(a.kind == .decide && a.isComplete == false && a.actionHash == nil && a.yesTitle == nil)
        }
        (a, _) = try await content { $0.detail = "Mailin tam metni" }
        #expect(a.kind == .decide && a.actionHash == nil)
        (a, _) = try await content(risk: .high)
        #expect(a.kind == .decide && a.actionHash == nil && a.yesTitle == nil)
        (a, _) = try await content { $0.prompt = "Nasıl devam edeyim?" }
        #expect(a.kind == .question && a.actionHash == nil)
        (a, _) = try await content { $0.choices = [.init(id: "a", label: "Mavi"), .init(id: "b", label: "Yeşil")] }
        #expect(a.kind == .question)
    }

    @Test func aYesFromANotificationIsAnOrdinaryDecision() async throws {
        let b = try await Bench(risk: .medium)
        let r = try await b.request()
        let a = try await alert(b).content
        // The extension knows the hash from the notification alone.
        b.link.phone(.decision(b.phone.decide(r, .allow) { $0.actionHash = a.actionHash ?? "" }))
        #expect(try await eventually { await b.link.receipts.first }.result == .accepted)
        #expect(await b.status(r.id) == .decided)

        let c = try await Bench(risk: .high)
        let risky = try await c.request()
        c.link.phone(.decision(c.phone.decide(risky, .allow)))
        let refused = try await eventually { await c.link.receipts.first }
        #expect(refused.result == .rejected && refused.message == "Bu geri alınamaz. Sohbeti açıp onayla.")
        #expect(await c.status(risky.id) == .open)
        c.link.phone(.decision(c.phone.decide(risky, .deny)))
        #expect(try await eventually { await c.link.receipts.last { $0.result == .accepted } }.requestId == risky.id)
    }

    @Test func aNoteOfThePluginIsASystemMessage() async throws {
        let b = try await Bench()
        try await b.online()
        _ = try await eventually("name") { await b.service.session("s1")?.info.name == "Ödeme sayfası" ? true : nil }
        let args = try JSONValue(encoding: ["sessionId": "s1", "cwd": "/tmp/proje", "text": "Kullanım sınırına ulaşıldı."])
        guard case .object(var o) = args else { return }
        o["isNote"] = .bool(true)
        _ = try await b.service.handle(SocketCommand(cmd: "plugin.message", args: .object(o)))
        let m = try await eventually { await b.link.chats.last { $0.author == .system } }
        #expect(m.text == "Kullanım sınırına ulaşıldı." && m.requestId == nil)
        let a = try await alert(b)
        #expect(a.level == "active" && a.content.kind == .message && a.content.title == "Ödeme sayfası" && a.content.body == m.text)
        #expect(await b.link.requests.isEmpty)
    }

    // MARK: Clocks

    private func write(_ b: Bench, _ text: String, ahead: Millis) async throws -> ChatMessage {
        let m = ChatMessage(sessionId: "s1", author: .user, text: text, createdAt: b.clock.now + ahead)
        b.link.phone(.chat(m))
        return try await eventually { await b.link.chats.last { $0.id == m.id } }
    }

    @Test func anAnswerStandsBelowWhatItAnswers() async throws {
        let b = try await Bench()
        try await b.online()
        let question = try await write(b, "Nasıl gidiyor?", ahead: 120_000)
        #expect(question.createdAt == b.clock.now + 120_000)
        _ = try await b.service.reply(sessionId: "s1", cwd: "/tmp/proje", text: "İyi.")
        _ = try await b.service.reply(sessionId: "s1", cwd: "/tmp/proje", text: "Bitti.")
        let r = try await b.request()
        let shown = try await eventually { let c = await b.link.chats.filter { $0.author == .agent }; return c.count == 3 ? c.map(\.createdAt) : nil }
        #expect(shown.min()! > question.createdAt && Set(shown).count == 3 && shown.max()! < question.createdAt + 10)
        // The Mac's own schedule does not move with it.
        #expect(r.createdAt == b.clock.now)
        // Another chat is not touched, and neither is this one once the time has caught up.
        try await b.online("s2")
        let other = try await b.service.reply(sessionId: "s2", cwd: "/tmp/proje", text: "Merhaba.")
        #expect(try await eventually { await b.link.chats.last { $0.id == other } }.createdAt == b.clock.now)
        b.clock.advance(300)
        let later = try await b.service.reply(sessionId: "s1", cwd: "/tmp/proje", text: "Hazır.")
        #expect(try await eventually { await b.link.chats.last { $0.id == later } }.createdAt == b.clock.now)
    }

    @Test func theReplyStandsBelowATappedAnswer() async throws {
        let b = try await Bench()
        try await b.online()
        let r = try await b.request()
        let d = b.phone.decide(r, .allow) { $0.createdAt = b.clock.now + 120_000 }
        b.link.phone(.decision(d))
        _ = try await eventually { await b.status(r.id) == .decided ? true : nil }
        let id = try await b.service.reply(sessionId: "s1", cwd: "/tmp/proje", text: "Gönderdim.")
        #expect(try await eventually { await b.link.chats.last { $0.id == id } }.createdAt == d.createdAt + 1)
    }

    @Test func aWrongClockDoesNotPoisonTheChat() async throws {
        let b = try await Bench()
        try await b.online()
        let m = try await write(b, "Selam", ahead: 365 * 86_400_000)
        #expect(m.createdAt == b.clock.now + 600_000)
        b.clock.advance(660)
        let id = try await b.service.reply(sessionId: "s1", cwd: "/tmp/proje", text: "Selam.")
        #expect(try await eventually { await b.link.chats.last { $0.id == id } }.createdAt == b.clock.now)
    }

    /// The danger in an earlier message of the turn counts, whatever time that message bears.
    @Test func theRiskIsJudgedByTheWholeTurnWithAClockAhead() async throws {
        let b = try await Bench { $0.assessRisk = Dependencies.live.assessRisk; $0.needsAnswer = Dependencies.live.needsAnswer }
        try await b.online()
        _ = try await write(b, "Devam et", ahead: 120_000)
        try await b.online(working: true)
        _ = try await b.service.reply(sessionId: "s1", cwd: "/tmp/proje", text: "Eski tabloları silmem gerekiyor.")
        var i = b.input(.stopped)
        i.summary = "Hazırım."; i.prompt = "Devam edeyim mi?"; i.detail = "Hazırım. Devam edeyim mi?"
        let id = try await b.service.createRequest(i, fromPlugin: true)
        #expect(try await eventually { await b.link.requests.last { $0.id == id } }.risk == .high)
    }

    // MARK: Older apps

    @Test func anOlderSideIsUnderstood() throws {
        struct Old: Codable { var title, body, sessionId: String; var requestId: String? }
        let new = AlertContent(title: "a", body: "b", sessionId: "s", requestId: "r", kind: .yesno, isComplete: true, actionHash: "h", yesTitle: "Evet")
        #expect(try EraJSON.decode(Old.self, from: EraJSON.encode(new)).requestId == "r")
        let old = try EraJSON.decode(AlertContent.self, from: EraJSON.encode(Old(title: "a", body: "b", sessionId: "s")))
        let later = String(decoding: try EraJSON.encode(new), as: UTF8.self).replacingOccurrences(of: "yesno", with: "somethingNew")
        #expect(try EraJSON.decode(AlertContent.self, from: Data(later.utf8)).kind == .message)
        #expect(old.kind == nil && old.isComplete == nil && old.actionHash == nil && old.yesTitle == nil)
    }
}
