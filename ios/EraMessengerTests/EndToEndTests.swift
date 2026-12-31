import EraCore
import Foundation
import Testing
@testable import EraMessenger

/// The whole phone side against a real relay, with this test playing the Mac. Runs only when a relay is given:
/// `TEST_RUNNER_ERA_E2E_RELAY=http://127.0.0.1:8799 TEST_RUNNER_ERA_E2E_SECRET=… xcodebuild test …`
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ERA_E2E_RELAY"] != nil))
struct EndToEndTests {
    /// The Mac: remembers everything the phone sends.
    @MainActor final class FakeMac {
        let client: RelayClient
        private(set) var got: [Message] = []
        init(_ client: RelayClient) {
            self.client = client
            Task { for await e in client.events { if case .message(let m) = e { got.append(m) } } }
        }
        func first<T>(sourceLocation: SourceLocation = #_sourceLocation, _ pick: (Message) -> T?) async throws -> T {
            for _ in 0..<200 {
                if let v = got.lazy.compactMap(pick).first { return v }
                try await Task.sleep(for: .milliseconds(50))
            }
            Issue.record("the phone never sent it", sourceLocation: sourceLocation)
            throw Timeout()
        }
    }
    struct Timeout: Error {}
    func until(_ what: Comment, sourceLocation: SourceLocation = #_sourceLocation, _ ok: () -> Bool) async throws {
        for _ in 0..<200 { if ok() { return }; try await Task.sleep(for: .milliseconds(50)) }
        Issue.record("timed out: \(what)", sourceLocation: sourceLocation)
        throw Timeout()
    }

    @Test func pairChatCallAndDecide() async throws {
        let env = ProcessInfo.processInfo.environment
        let relay = try #require(env["ERA_E2E_RELAY"]), secret = try #require(env["ERA_E2E_SECRET"])
        let folder = FileManager.default.temporaryDirectory.appending(path: "e2e-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        // Pairing
        let room = try await RelayClient.createRoom(relay: relay, secret: secret)
        let key = SecureChannel.newRootKey().base64url
        let mac = FakeMac(try RelayClient(config: RelayConfig(relay: relay, room: room.room, token: room.macToken, rootKey: key), role: .mac, stateURL: folder.appending(path: "mac.json")))
        await mac.client.start()
        let model = AppModel(folder: folder, audio: ScriptedAudio(), useCallKit: false)
        let code = PairingCode(relay: relay, room: room.room, code: room.code, key: key, macName: "Test Mac")
        #expect(await model.pair(code) == nil)
        let hello = try await mac.first { if case .hello(let h) = $0 { h } else { nil } }
        #expect(hello.bundleId == Bundle.main.bundleIdentifier && hello.pushEnvironment == .sandbox && hello.showsLive == true)
        #expect(await model.pair(code)?.contains("süresi dolmuş") == true, "a code works once")

        // Snapshot, chat and a picture
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
        let blob = try await mac.client.upload(png)
        let picture = Attachment(id: blob, number: 1, name: "a.png", mime: "image/png", size: png.count)
        var r = EraRequest(sessionId: "s1", sessionName: "Fatura", kind: .call, risk: .medium, title: "Form gönderilecek", summary: "Form hazır.", prompt: "Göndereyim mi?",
                           detail: "Alıcı: a@example.com", attachments: [picture], expiresAt: .now + 600_000)
        let session = SessionInfo(id: "s1", name: "Fatura", project: "fatura-api", isEnabled: true, isOnline: true)
        try await mac.client.send(.snapshot(Snapshot(macName: "Test Mac", sessions: [session], requests: [], messages: [])))
        try await mac.client.send(.request(r))
        try await mac.client.send(.chat(ChatMessage(sessionId: "s1", author: .agent, text: "Form hazır.", attachments: [picture], requestId: r.id)))
        try await until("request in the list") { model.store.state.waiting(now: .now).map(\.id) == [r.id] && model.store.rows.first?.unread == 1 }
        #expect(try await model.images.image(blob, maxPixels: 10).size.width == 1)
        #expect(await model.send("Önce bana sor", to: "s1") == nil)
        let chat = try await mac.first { if case .chat(let m) = $0 { m } else { nil } }
        #expect(chat.text == "Önce bana sor" && chat.author == .user && chat.requestId == r.id)

        // Call: ring, answer, one spoken turn
        let ring = CallRing(callId: UUID().uuidString.lowercased(), requestId: r.id, sessionId: "s1", callerName: "Fatura", hasImages: true, expiresAt: .now + 30_000)
        try await mac.client.send(.callRing(ring))
        try await until("ringing") { model.calls.call?.phase == .ringing }
        model.calls.answerWithoutCallKit()
        _ = try await mac.first { if case .callAnswer(let c) = $0, c.callId == ring.callId { c } else { nil } }
        try await mac.client.send(.callSay(CallSay(callId: ring.callId, requestId: r.id, turn: 1, text: "Form hazır.", expects: .reply)))
        let u = try await mac.first { if case .callUtterance(let u) = $0 { u } else { nil } }
        #expect(u.turn == 1 && u.callId == ring.callId)
        let wav = try await mac.client.download(u.audioBlobId)
        #expect(wav.prefix(4) == Data("RIFF".utf8) && wav.count == 32_044)
        try await mac.client.send(.callSay(CallSay(callId: ring.callId, requestId: r.id, turn: 2, text: "Ekrandan onayla.", expects: .screenApproval, heard: "Evet")))
        try await until("waiting for the screen") { model.calls.call?.phase == .screen && model.calls.call?.heard == "Evet" }

        // Tap
        #expect(await model.decide(.allow, on: r) == nil)
        let d = try await mac.first { if case .decision(let d) = $0 { d } else { nil } }
        #expect(d.isSigned(by: hello.tapKey) && d.actionHash == r.actionHash && d.verdict == .allow && d.channel == .tap)
        #expect(model.store.card(r.id)?.phase == .sent(.allow, at: d.createdAt))
        #expect(await model.decide(.allow, on: r) != nil, "a second tap sends nothing")
        r.status = .applied
        r.outcome = "Onayladın"
        try await mac.client.send(.receipt(DecisionReceipt(decisionId: d.id, requestId: r.id, result: .accepted, message: "Tamam")))
        try await mac.client.send(.request(r))

        // The call goes on with another session, and so do the buttons
        let next = EraRequest(sessionId: "s2", sessionName: "Kargo", kind: .permission, risk: .high, title: "Silinecek", summary: "", prompt: "Sileyim mi?", expiresAt: .now + 600_000)
        try await mac.client.send(.request(next))
        #expect(model.callRequestId == r.id)
        try await mac.client.send(.callSay(CallSay(callId: ring.callId, requestId: next.id, turn: 3, text: "Tamam. Bu arada Kargo oturumu da seni bekliyor. Ekrandan onayla.", expects: .screenApproval)))
        try await until("the second request on the call screen") { model.callRequestId == next.id && model.calls.call?.phase == .screen }
        try await mac.client.send(.callSay(CallSay(callId: ring.callId, requestId: next.id, turn: 4, text: "Görüşmek üzere.", expects: .nothing)))
        try await mac.client.send(.callEnd(CallEnd(callId: ring.callId, reason: .finished)))
        try await until("call over") { model.calls.call == nil }
        #expect(model.store.state.waiting(now: .now).map(\.id) == [next.id])
        #expect(!mac.got.contains { if case .callEnd = $0 { true } else { false } })

        // The same ring again stays quiet
        try await mac.client.send(.callRing(ring))
        try await Task.sleep(for: .milliseconds(400))
        #expect(model.calls.call == nil)

        // Calling back about the question that is still open
        model.call("s2")
        let wish = try await mac.first { if case .callRequest(let c) = $0 { c } else { nil } }
        #expect(wish.requestId == next.id && wish.callId == model.calls.call?.ring.callId && model.calls.call?.connectedAt == nil)
        try await mac.client.send(.callSay(CallSay(callId: wish.callId, requestId: next.id, turn: 1, text: "Sileyim mi?", expects: .screenApproval)))
        try await until("the call back is on") { model.calls.call?.phase == .screen && model.calls.call?.connectedAt != nil }
        model.calls.hangUp()
        let hungUp = try await mac.first { if case .callEnd(let e) = $0, e.callId == wish.callId { e } else { nil } }
        #expect(hungUp.reason == .hungUp && model.store.calls.first?.call.isOutgoing == true)
        #expect(model.store.state.waiting(now: .now).map(\.id) == [next.id], "hanging up decides nothing")

        // Unpairing tells the Mac to stop calling
        func hellos() -> [PhoneHello] { mac.got.compactMap { if case .hello(let h) = $0 { h } else { nil } } }
        let before = hellos().count
        await model.unpair()
        try await until("the goodbye") { hellos().count == before + 1 }
        #expect(hellos().last?.voipToken == nil && hellos().last?.alertToken == nil && hellos().last?.tapKey == hello.tapKey)
        #expect(Pairing.load() == nil && DeviceKeys.load() == nil && model.store.rows.isEmpty)
        await mac.client.stop()
    }

    /// Ticks, live states, [Hemen okusun], and what the Mac has lost.
    @Test func theChatShowsWhatTheMacKnows() async throws {
        let env = ProcessInfo.processInfo.environment
        let relay = try #require(env["ERA_E2E_RELAY"]), secret = try #require(env["ERA_E2E_SECRET"])
        let folder = FileManager.default.temporaryDirectory.appending(path: "e2e-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let room = try await RelayClient.createRoom(relay: relay, secret: secret), key = SecureChannel.newRootKey().base64url
        let mac = FakeMac(try RelayClient(config: RelayConfig(relay: relay, room: room.room, token: room.macToken, rootKey: key), role: .mac, stateURL: folder.appending(path: "mac.json")))
        await mac.client.start()
        let model = AppModel(folder: folder, audio: ScriptedAudio(), useCallKit: false)
        #expect(await model.pair(PairingCode(relay: relay, room: room.room, code: room.code, key: key, macName: "Test Mac")) == nil)
        let t = model.store.thread("s1")
        func snapshot(_ messages: [ChatMessage] = [], _ activity: SessionActivity? = nil) -> Message {
            .snapshot(Snapshot(macName: "Test Mac", sessions: [SessionInfo(id: "s1", name: "Fatura", project: "", isEnabled: true, isOnline: true, activity: activity)], requests: [], messages: messages))
        }
        func chats() -> [ChatMessage] { mac.got.compactMap { if case .chat(let m) = $0 { m } else { nil } } }
        try await until("the Mac is there") { model.link.isMacOnline }
        #expect(model.link.problem == .connecting && t.status.header == "bağlanıyor…", "nothing is known yet")
        _ = try await mac.first { if case .hello = $0 { true } else { nil } }
        try await mac.client.send(snapshot([], SessionActivity(sessionId: "s1", phase: .working, text: "Düşünüyor", since: .now - 60_000, rev: 1)))
        try await until("the state of the Mac") { t.status.header == "çalışıyor" && t.line == "Düşünüyor · 1 dk" }

        // The relay has it, the Mac has it, Claude has read it.
        #expect(await model.send("Dur", to: "s1") == nil)
        try await until("one tick") { t.items.last?.tick == .sent }
        var m = try await mac.first { if case .chat(let m) = $0 { m } else { nil } }
        m.delivery = .queued
        try await mac.client.send(.chat(m))
        try await until("why it waits") { t.items.last?.tick == .onMac && t.waiting?.text == "Bu adım bitince okuyacak." }
        model.readNow(m.id, in: "s1")
        #expect(t.waiting?.text == "Mesajın iletiliyor…")
        let urgent = try await mac.first { if case .chatUrgent(let u) = $0 { u } else { nil } }
        #expect(urgent.sessionId == "s1" && urgent.messageId == m.id)
        m.delivery = .delivered
        try await mac.client.send(.chat(m))
        try await mac.client.send(.activity(SessionActivity(sessionId: "s1", phase: .writing, since: .now, rev: 2)))
        try await until("read") { t.items.last?.tick == .read && t.waiting == nil && t.showsDots }

        // The Mac forgot a message before it wrote it down: the same one goes out again, once.
        #expect(await model.send("Sonra test et", to: "s1") == nil)
        try await until("the second message") { chats().count == 2 }
        try await Task.sleep(for: .seconds(10.5))
        try await mac.client.send(snapshot([m]))
        try await until("the second message again") { chats().count == 3 }
        #expect(chats()[2].id == chats()[1].id && t.items.count { $0.side == .mine } == 2)
        #expect(!t.showsDots && t.status.header == "çevrimiçi")

        // Without the Mac nothing is claimed, and when it is back only a new snapshot counts.
        await mac.client.stop()
        try await until("the Mac is away") { t.status.header == "Mac çevrimdışı" }
        await mac.client.start()
        try await until("the Mac is back") { model.link.problem == .connecting }
        _ = try await mac.first { if case .syncRequest = $0 { true } else { nil } }
        try await mac.client.send(snapshot([m, chats()[1]]))
        try await until("up to date") { t.status.header == "çevrimiçi" }
        await model.unpair()
        await mac.client.stop()
    }

    /// Written while there is no connection, with a restart of the app in between; then a call without a question.
    @Test func whatWaitedArrivesInOrderAndLastWordsCount() async throws {
        let env = ProcessInfo.processInfo.environment
        let relay = try #require(env["ERA_E2E_RELAY"]), secret = try #require(env["ERA_E2E_SECRET"])
        let folder = FileManager.default.temporaryDirectory.appending(path: "e2e-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let room = try await RelayClient.createRoom(relay: relay, secret: secret), key = SecureChannel.newRootKey().base64url
        let mac = FakeMac(try RelayClient(config: RelayConfig(relay: relay, room: room.room, token: room.macToken, rootKey: key), role: .mac, stateURL: folder.appending(path: "mac.json")))
        await mac.client.start()
        let first = AppModel(folder: folder, audio: ScriptedAudio(), useCallKit: false)
        #expect(await first.pair(PairingCode(relay: relay, room: room.room, code: room.code, key: key, macName: "Test Mac")) == nil)
        let session = SessionInfo(id: "s1", name: "fatura-api", project: "fatura-api", isEnabled: true, isOnline: true)
        try await mac.client.send(.snapshot(Snapshot(macName: "Test Mac", sessions: [session], requests: [], messages: [])))
        try await until("the chat") { first.store.rows.count == 1 }

        await first.link.stop()
        let photo = OutgoingPhoto(data: Data([1, 2, 3]), width: 4, height: 3)
        #expect(await first.send("Şuna bak", photos: [photo], to: "s1") == nil)
        #expect(await first.send("Sonra bunu yap", to: "s1") == nil)
        #expect(await first.send(VoiceRecorder.Recording(data: Data([9, 9]), note: VoiceNote(durationMs: 1500, levels: [5])), to: "s1") == nil)
        first.rename("s1", to: "Fatura")
        try await Task.sleep(for: .milliseconds(500))

        let audio = HangUpTests.Hand(), second = AppModel(folder: folder, audio: audio, useCallKit: false)
        await second.link.start()
        func chats() -> [ChatMessage] { mac.got.compactMap { if case .chat(let m) = $0 { m } else { nil } } }
        try await until("three messages") { chats().count == 3 }
        #expect(chats().map(\.text) == ["Şuna bak", "Sonra bunu yap", ""] && chats()[2].voice?.durationMs == 1500)
        #expect(try await mac.client.download(chats()[0].attachments[0].id) == photo.data)
        #expect(try await mac.client.download(chats()[2].attachments[0].id) == Data([9, 9]))
        try await until("nothing waits") { second.store.state.nextUnsent == nil }
        #expect(await second.images.waiting(photo.id) == nil)
        #expect(try await second.images.data(chats()[0].attachments[0].id) == photo.data)

        // The Mac never confirmed the new name, so it hears it again with every snapshot.
        func names() -> [String?] { mac.got.compactMap { if case .chatChange(let c) = $0 { c.settings.name } else { nil } } }
        try await mac.client.send(.snapshot(Snapshot(macName: "Test Mac", sessions: [session], requests: [], messages: [])))
        try await until("the name again") { names() == ["Fatura", "Fatura"] }
        #expect(second.store.thread("s1").name == "Fatura")

        // An answer from a notification waits behind a photo, and iOS stops the app as soon as this returns.
        await second.link.stop()
        _ = await second.send("", photos: [OutgoingPhoto(data: Data([4]), width: 1, height: 1)], to: "s1")
        await second.answerNotification("Tamam", in: "s1")
        #expect(second.store.state.nextUnsent == nil && second.link.status == .offline)
        try await until("the photo and the answer") { chats().count == 5 }
        #expect(chats().last?.text == "Tamam")

        // Yes below a notification, about a question that the app itself has not received yet.
        let r = EraRequest(sessionId: "s1", sessionName: "Fatura", kind: .call, risk: .medium, title: "Form gönderilecek", summary: "", prompt: "Göndereyim mi?", expiresAt: .now + 600_000)
        try await mac.client.send(.request(r))
        #expect(await mac.client.waitUntilSent(timeoutSeconds: 5))
        var alert = AlertContent(title: "Fatura", body: r.prompt, sessionId: "s1", requestId: r.id, kind: .yesno, isComplete: true, actionHash: "eski")
        #expect(await second.answerNotification(true, to: alert)?.hasPrefix("Soru değişti") == true)
        alert.actionHash = r.actionHash
        #expect(await second.answerNotification(true, to: alert) == nil)
        let d = try await mac.first { if case .decision(let d) = $0 { d } else { nil } }
        #expect(d.requestId == r.id && d.verdict == .allow && d.channel == .tap && d.isSigned(by: second.hello()?.tapKey ?? ""))
        #expect(await second.answerNotification(false, to: alert) != nil, "answered already")
        await second.link.start()
        try await until("connected again") { second.link.status == .connected && second.link.isMacOnline }

        // A call without a question. The user hangs up in the middle of a sentence and calls again at once.
        second.call("s1")
        let wish = try await mac.first { if case .callRequest(let c) = $0 { c } else { nil } }
        #expect(wish.sessionId == "s1" && wish.requestId == nil)
        try await mac.client.send(.callSay(CallSay(callId: wish.callId, requestId: "", turn: 1, text: "Seni dinliyorum.", expects: .reply)))
        try await until("the first sentence") { second.calls.call?.phase == .speaking }
        second.calls.interrupt()
        audio.onEvent(.speechStarted)
        second.calls.hangUp()
        second.call("s1")
        try await until("the next call") { mac.got.filter { if case .callRequest = $0 { true } else { false } }.count == 2 }
        let order = mac.got.compactMap { m -> String? in
            switch m {
            case .callRequest(let c): c.callId == wish.callId ? "call" : "next call"
            case .callUtterance(let u): u.callId == wish.callId && u.turn == 1 ? "last words" : "?"
            case .callEnd(let e): e.callId == wish.callId && e.reason == .hungUp ? "hung up" : "?"
            default: nil
            }
        }
        #expect(order == ["call", "last words", "hung up", "next call"])
        second.calls.hangUp()
        await second.unpair()
        await mac.client.stop()
    }
}
