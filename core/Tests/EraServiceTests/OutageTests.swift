import EraCore
import Foundation
import Testing
@testable import EraService

/// Connections that break, processes that end, and files of an older version.
@Suite struct OutageTests {
    private func alerts(_ b: Bench) async throws -> [(content: AlertContent, level: String?, push: Push)] {
        let phone = try #require(try SettingsStore(home: b.home).load().1.pairing).channel(role: .phone)
        return try await b.pusher.sent.filter { $0.kind == .alert }.map { p in
            let v = try EraJSON.decode(JSONValue.self, from: p.payload)
            return (try phone.openPush(AlertContent.self, #require(v["era"]?.string), kind: "alert"), v["aps"]?["interruption-level"]?.string, p)
        }
    }
    private func link(_ b: Bench, _ e: RelayEvent, is state: String) async throws {
        b.link.event(e)
        _ = try await eventually(state) { await b.service.status().link == state ? true : nil }
    }

    /// The ring was promised, but without the relay it cannot come.
    @Test func aQuestionIsHeardWhenTheRelayStaysAway() async throws {
        let b = try await Bench()
        try await link(b, .disconnected, is: "offline")
        let r = try await b.request()
        _ = try await eventually { try await alerts(b).first }
        await b.pass(16)
        await b.pass(15)
        try await b.settle()
        #expect(try await alerts(b).map(\.level) == ["passive"], "a short gap is bridged by the ring")
        await b.pass(20)
        let heard = try await eventually { let a = try await alerts(b); return a.count == 2 ? a[1] : nil }
        #expect(heard.level == "time-sensitive" && heard.content.requestId == r.id && heard.push.collapseId == r.id && heard.content.kind == .yesno)
        for _ in 0..<5 { await b.pass(60); _ = try await b.service.wait(r.id, timeoutMs: 0) }
        try await b.settle()
        #expect(try await alerts(b).count == 2, "once is enough")
        try await link(b, .connected, is: "connected")
        await b.pass(4)
        #expect(try await b.ring().requestId == r.id)
    }

    @Test func aRestartDoesNotCountAsAnOutage() async throws {
        let home = try tempHome()
        let a = try await Bench(home: home)
        _ = try await a.request()
        _ = try await eventually { try await alerts(a).first }
        a.clock.advance(600)
        let b = try await Bench(home: home, paired: false) { $0.now = { a.clock.now } }
        await b.service.tick()
        try await b.settle()
        #expect(try await alerts(b).isEmpty)
    }

    /// The Mac had no internet for a while: the relay client keeps the message, so its notification must not be lost either.
    @Test func aNotificationWaitsForTheInternet() async throws {
        let b = try await Bench()
        try await b.online()
        try await link(b, .disconnected, is: "offline")
        await b.pusher.answer(.unreachable("ağ hatası -1009"))
        let id = try await b.service.reply(sessionId: "s1", cwd: "/tmp/proje", text: "Bitti.", isLast: true)
        let asked = try await b.request(), closed = try await b.request(session: "s2")
        _ = try await eventually { let n = try await alerts(b).count; return n == 3 ? true : nil }
        try await b.service.cancel(requestId: closed.id, sessionId: nil, reason: .resolvedLocally)
        await b.pusher.answer(.sent(.sandbox))
        try await link(b, .connected, is: "connected")
        let again = try await eventually { let a = try await alerts(b); return a.count >= 5 ? Array(a[3...]) : nil }
        #expect(Set(again.compactMap(\.push.collapseId)) == [id, asked.id])
        #expect(again.first { $0.push.collapseId == id }?.level == "active" && again.first { $0.push.collapseId == asked.id }?.level == "passive")
        try await link(b, .disconnected, is: "offline")
        try await link(b, .connected, is: "connected")
        try await b.settle()
        #expect(try await alerts(b).count == 5)
    }

    /// The next ring is two minutes away: until then the missed one must not turn into a silent question again.
    @Test func aMissedRingIsToldOnceAppleIsBack() async throws {
        let b = try await Bench()
        let r = try await b.request()
        _ = try await eventually { try await alerts(b).first }
        await b.pusher.answer(.unreachable("ağ hatası -1009"))
        await b.pass(6)
        _ = try await b.ring()
        await b.pass(60)
        _ = try await eventually { try await alerts(b).first { $0.content.kind == .missedCall } }
        try await b.settle()
        let before = try await alerts(b).count
        await b.pusher.answer(.sent(.sandbox))
        await b.pass(1)
        let again = try await eventually { let a = try await alerts(b); return a.count > before ? a.last : nil }
        #expect(again.level == "active" && again.content.kind == .missedCall && again.push.collapseId == r.id)
    }

    /// Apple may have the push although its answer got lost. The repeated one has to replace it.
    @Test func aRepeatedPushOfAMessageReplacesTheFirst() async throws {
        let b = try await Bench()
        try await b.online()
        let id = try await b.service.reply(sessionId: "s1", cwd: "/tmp/proje", text: "Bitti.")
        #expect(try await eventually { try await alerts(b).first }.push.collapseId == id)
    }

    /// Family emoji take 25 bytes each, and Apple refuses more than 4 KB.
    @Test(arguments: ["👨‍👩‍👧‍👦", "\"", "a" + String(repeating: "\u{301}", count: 3_000), "ş"]) func aNotificationFitsWhateverIsInIt(_ part: String) async throws {
        let b = try await Bench(name: String(repeating: part, count: 40))
        try await b.online()
        _ = try await b.service.reply(sessionId: "s1", cwd: "/tmp/proje", text: String(repeating: part, count: 500))
        let a = try await eventually { try await alerts(b).first }
        #expect(a.push.payload.count <= 4_096 && !a.content.body.isEmpty)
    }

    @Test func theEndOfATurnAndItsErrorMakeOneSound() async throws {
        let b = try await Bench()
        try await b.online()
        _ = try await b.service.reply(sessionId: "s1", cwd: "/tmp/proje", text: "Bakıyorum.", isLast: true)
        _ = try await eventually { try await alerts(b).first }
        b.clock.advance(2)
        _ = try await b.service.note(sessionId: "s1", cwd: "/tmp/proje", text: "Kullanım sınırına ulaşıldı.")
        _ = try await eventually { let a = try await alerts(b); return a.count == 2 ? true : nil }
        #expect(try await alerts(b).map(\.level) == ["active", "passive"])
        b.clock.advance(60)
        _ = try await b.service.note(sessionId: "s1", cwd: "/tmp/proje", text: "Claude bir hatadan dolayı durdu.")
        #expect(try await eventually { let a = try await alerts(b); return a.count == 3 ? a[2] : nil }.level == "active")
    }

    /// The relay deletes what the client has received, so nobody would send it again.
    @Test func aMessageThatArrivesWhileTheServiceStopsIsKept() async throws {
        let home = try tempHome()
        let b = try await Bench(home: home)
        try await b.online()
        let m = ChatMessage(sessionId: "s1", author: .user, text: "Devam et", createdAt: b.clock.now)
        await b.link.deliverWhenStopped(.chat(m))
        await b.service.stop()
        let c = try await Bench(home: home, paired: false)
        #expect(await c.service.inbox("s1", timeoutMs: 0).map(\.text) == ["Devam et"])
    }

    @Test func anIdleSessionThatIsOpenStaysInTheList() async throws {
        let b = try await Bench()
        try await b.online()
        try await b.online("s2")
        _ = try await b.service.updateSession(id: "s2", cwd: "/tmp/proje", name: nil, enabled: true, online: false)
        for _ in 0..<(8 * 24 * 60 / 2) {
            b.clock.advance(120)
            // The plugin waits for messages all the time.
            _ = await b.service.inbox("s1", timeoutMs: 0)
        }
        await b.service.tick()
        #expect(await b.service.state.sessions.map(\.info.id) == ["s1"])
        let m = ChatMessage(sessionId: "s1", author: .user, text: "Orada mısın?", createdAt: b.clock.now)
        b.link.phone(.chat(m))
        #expect(try await eventually { await b.link.chats.last { $0.id == m.id } }.delivery == .queued)
    }

    /// Written by hand after the version before the redesign: none of the newer fields.
    @Test func theStateOfAnOlderVersionIsRead() async throws {
        let home = try tempHome()
        let phone = Phone()
        let t = phone.clock.now - 60_000, hello = phone.hello
        let request = EraRequest(id: "r1", sessionId: "s1", sessionName: "Eski", kind: .call, risk: .low, title: "Soru", summary: "Form hazır.", prompt: "Göndereyim mi?",
                                 createdAt: t, expiresAt: t + 86_400_000)
        let old = """
        {"version":1,
         "phone":{"hello":\(String(decoding: try EraJSON.encode(hello), as: UTF8.self)),"pairedAt":\(t),"lastSeenAt":\(t)},
         "requests":[{"request":{"id":"r1","sessionId":"s1","sessionName":"Eski","kind":"call","status":"open","risk":"low","title":"Soru","summary":"Form hazır.",
                      "prompt":"Göndereyim mi?","choices":[],"questions":[],"attachments":[],"actionHash":"\(request.actionHash)","createdAt":\(t),"expiresAt":\(t + 86_400_000)},
                      "files":[],"isPublished":true,"isFromPlugin":true,"needsWaiter":false,"attempts":1,"ringAt":\(t + 120_000)},
                     {"request":{"id":"r0","sessionId":"s1","sessionName":"Eski","kind":"stopped","status":"cancelled","risk":"low","title":"Claude hata verdi","summary":"",
                      "prompt":"Devam edeyim mi?","choices":[],"questions":[],"attachments":[],"actionHash":"x","createdAt":\(t),"expiresAt":\(t + 86_400_000)},
                      "files":[],"isPublished":true,"isFromPlugin":true,"needsWaiter":false,"attempts":0,"closedAt":\(t)}],
         "sessions":[{"info":{"id":"s1","name":"Eski","project":"proje","isEnabled":true,"isOnline":true,"lastActivityAt":\(t)},"cwd":"/tmp/proje","hasPlugin":true}],
         "messages":[{"message":{"id":"m1","sessionId":"s1","author":"user","text":"bekle","attachments":[],"isSpoken":false,"delivery":"queued","createdAt":\(t)},
                      "files":[],"isPublished":true},
                     {"message":{"id":"m2","sessionId":"s1","author":"agent","text":"Gönderilmemiş","attachments":[],"isSpoken":false,"delivery":"delivered","createdAt":\(t)},
                      "files":[],"isPublished":false}],
         "inbox":[{"messageId":"m1","sessionId":"s1","receivedAt":\(t)}],
         "currentCallId":"c1"}
        """
        try Data(old.utf8).write(to: home.state)
        let b = try await Bench(home: home, paired: false)
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.root.path).allSatisfy { !$0.contains("bozuk") })
        #expect(await b.service.inbox("s1", timeoutMs: 0).map(\.text) == ["bekle"])
        #expect(try await eventually { await b.link.chats.last { $0.id == "m2" } }.text == "Gönderilmemiş")
        #expect(try await eventually { await b.link.ends.first }.callId == "c1")
        await b.pass(70)
        #expect(try await b.ring().requestId == "r1")
        b.link.phone(.decision(phone.decide(request, .allow) { $0.createdAt = b.clock.now }))
        _ = try await eventually { await b.status("r1") == .decided ? true : nil }
    }
}
