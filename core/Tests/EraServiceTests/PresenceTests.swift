import EraCore
import EraVoice
import Foundation
import Testing
@testable import EraService

/// What the phone is told about a chat: what it does now, whether it can be reached, and what became of a message.
@Suite struct PresenceTests {
    private struct Shown { var body: String; var hasSound: Bool }
    private func alerts(_ b: Bench) async throws -> [Shown] {
        let phone = try #require(try SettingsStore(home: b.home).load().1.pairing).channel(role: .phone)
        return try await b.pusher.sent.filter { $0.kind == .alert }.map { p in
            let v = try EraJSON.decode(JSONValue.self, from: p.payload)
            return Shown(body: try phone.openPush(AlertContent.self, #require(v["era"]?.string), kind: "alert").body, hasSound: v["aps"]?["sound"] != nil)
        }
    }
    @discardableResult
    private func command(_ b: Bench, _ name: String, _ args: [String: JSONValue] = [:]) async throws -> JSONValue {
        try await b.service.handle(SocketCommand(cmd: "plugin.\(name)", args: .object(["sessionId": .string("s1"), "cwd": .string("/tmp/proje")].merging(args) { $1 }))).body
    }
    private func act(_ b: Bench, _ phase: String, session: String = "s1", _ more: [String: JSONValue] = [:]) async throws {
        try await command(b, "activity", ["sessionId": .string(session), "phase": .string(phase), "since": .int(b.clock.now), "pid": .int(100)].merging(more) { $1 })
    }
    /// A session with a plugin of today, which names its process.
    private func bench(_ adjust: (inout Dependencies) -> Void = { _ in }) async throws -> Bench {
        let b = try await Bench(adjust: adjust)
        b.processes.value = [100: 1, 200: 1]
        try await command(b, "session", ["enabled": .bool(true), "online": .bool(true), "pid": .int(100)])
        return b
    }
    private func activities(_ b: Bench) async -> [SessionActivity] { await b.link.sent.compactMap { if case .activity(let a) = $0 { a } else { nil } } }
    private func last(_ b: Bench, _ phase: SessionActivity.Phase) async throws -> SessionActivity {
        try await eventually("\(phase)") { await activities(b).last.flatMap { $0.phase == phase ? $0 : nil } }
    }
    private func absence(_ b: Bench) async -> SessionAbsence.Reason? { await b.service.session("s1")?.info.absence?.reason }
    private func write(_ b: Bench, _ text: String, _ change: (inout ChatMessage) -> Void = { _ in }) async throws -> ChatMessage {
        var m = ChatMessage(sessionId: "s1", author: .user, text: text, delivery: .sending, createdAt: b.clock.now)
        change(&m)
        b.link.phone(.chat(m))
        let id = m.id
        return try await eventually("message") { await b.link.chats.last { $0.id == id } }
    }
    private func message(_ b: Bench, _ id: String) async -> ChatMessage? { await b.service.state.messages.first { $0.message.id == id }?.message }
    /// A wait that is still running, as the plugin always has one.
    private func listen(_ b: Bench) async throws -> Task<InboxReply, Never> {
        let t = Task { await b.service.readInbox("s1", timeoutMs: 500_000, pid: 100) }
        _ = try await eventually("the wait") { await b.service.isConnected("s1") ? true : nil }
        return t
    }

    // MARK: Activity

    @Test func thePhoneGetsEachChangeInOrder() async throws {
        let b = try await bench()
        try await act(b, "working", ["text": .string("Şu an: Testleri çalıştırıyor"), "tool": .string("Bash")])
        try await act(b, "working", ["text": .string("Şu an: Testleri çalıştırıyor"), "tool": .string("Bash")])
        try await act(b, "writing")
        try await act(b, "somethingNew", ["text": .string("Düşünüyor")])
        try await act(b, "idle")
        _ = try await last(b, .idle)
        let all = await activities(b)
        #expect(all.map(\.phase) == [.working, .writing, .working, .idle], "the same once more is no news")
        #expect(all.map(\.text) == ["Şu an: Testleri çalıştırıyor", nil, "Düşünüyor", nil])
        #expect(zip(all, all.dropFirst()).allSatisfy { $0.rev < $1.rev } && all.allSatisfy { $0.rev >= b.clock.now && $0.at == b.clock.now })
        // An unknown session is a mistake, and nobody hears of it.
        await #expect(throws: EraFailure.self) { try await act(b, "working", session: "yok") }
        #expect(await b.service.session("yok") == nil)
    }

    @Test func secretsNeverStandInTheLine() {
        #expect(ActivityText.clean("Şu an: Testleri çalıştırıyor", tool: "Bash") == "Şu an: Testleri çalıştırıyor")
        #expect(ActivityText.clean("Şu an: password=hunter2secret ile giriyor", tool: "Bash") == "Komut çalıştırıyor")
        #expect(ActivityText.clean(nil, tool: "Read") == "Dosyalara bakıyor")
        #expect(ActivityText.clean(nil, tool: "mcp__browser__navigate") == "İnternette araştırıyor")
        #expect(ActivityText.clean(nil, tool: "mcp__x__y") == "Bir araç kullanıyor")
        #expect(ActivityText.clean(" ", tool: nil) == nil)
        #expect(ActivityText.clean("Dosyaları\ntopluyor", tool: nil) == "Dosyaları topluyor")
        // A command is no description, and what a secret is about is none either. An older plugin lets them through.
        for words in ["git push origin main", "rm -rf dist", "npm test", "kill 4312", "psql prod", "Install dependencies", "secrets.env dosyasına bakıyor", "Parolayı hunter2 yapıyor", "ŞİFREYİ değiştir",
                      "dağıtımı --force ile yap", "src/index.ts dosyasını aç", "MAX_SIZE değerini büyüt", "API anahtarını dene"] {
            #expect(ActivityText.clean("Şu an: " + words, tool: "Bash") == "Komut çalıştırıyor", "\(words)")
            #expect(ActivityText.clean(words, tool: nil) == "Çalışıyor", "\(words)")
        }
        for words in ["Testler", "Kırmızı düğmeyi ekle", "Kaldırmış olduğu satırları geri koy", "Suçlu satırı bul", "İnternetten paketi indir", "Uygulamanın bütün ekranlarını tek tek açıp her birinin…"] {
            #expect(ActivityText.clean("Şu an: " + words, tool: "Bash") == "Şu an: " + words)
        }
        for tool in ["Read", "Edit", "WebFetch", "Agent", "Bash", "x"] { #expect(ActivityText.clean(ActivityText.general(tool), tool: nil) == ActivityText.general(tool)) }
        #expect(ActivityText.clean("Düşünüyor", tool: nil) == "Düşünüyor")
    }

    @Test func olderAppsSeeOnlyWriting() async throws {
        let b = try await bench()
        func isWorking() async -> [Bool] { await b.link.sent.compactMap { if case .session(let s) = $0 { s.isWorking } else { nil } } }
        try await act(b, "working")
        _ = try await last(b, .working)
        #expect(await !isWorking().contains(true))
        try await act(b, "writing")
        _ = try await eventually { await isWorking().last == true ? true : nil }
        try await act(b, "working")
        _ = try await eventually { await isWorking().last == false ? true : nil }
    }

    /// Its steps are one list for the whole turn. The row stood where the turn began, above everything that Claude wrote since.
    @Test func theStepsOfAnOlderPluginFollowTheLastWords() async throws {
        let b = try await bench()
        let steps = JSONValue.array([.object(["id": .int(1), "kind": .string("read"), "text": .string("Dosya okudu"), "isDone": .bool(true)])]), began = b.clock.now
        func work() async throws -> StepGroup? {
            try await act(b, "working", ["text": .string("Düşünüyor"), "steps": steps, "stepsSince": .int(began)])
            return try await last(b, .working).group
        }
        #expect(try await work()?.after == nil)
        for text in ["Bakıyorum.", "Buldum."] {
            b.clock.advance(1)
            let id = try await b.service.message(sessionId: "s1", cwd: "/tmp/proje", text: text, fromPlugin: true)
            _ = try await work()
            _ = try await eventually { try await last(b, .working).group.flatMap { $0.after == id && $0.since == began ? true : nil } }
        }
    }

    @Test func anOlderPluginOnlySaysThatATurnRuns() async throws {
        let b = try await Bench()
        try await b.online(working: true)
        #expect(try await last(b, .working).text == nil)
        // It does not say it again, so it is not forgotten after 150 s.
        await b.pass(100); await b.pass(80 - 1)
        #expect(await b.service.isBusy("s1"))
        try await b.online()
        _ = try await last(b, .idle)
        #expect(await b.service.state.sessions.first?.info.isWorking == nil, "nothing of it is stored")
    }

    @Test func anActivityThatNobodyRenewsEnds() async throws {
        let b = try await bench()
        let wait = try await listen(b)
        try await act(b, "writing")
        let first = try await last(b, .writing)
        await b.pass(20)
        // The open phone gets it again, with the old beginning.
        #expect(try await eventually { let a = await activities(b); return a.count > 1 ? a.last : nil }.since == first.since)
        try await act(b, "working")
        await b.pass(59)
        try await b.settle()
        #expect(await activities(b).count == 3)
        await b.pass(1)
        _ = try await eventually { await activities(b).count == 4 ? true : nil }
        await b.pass(80)
        #expect(await b.service.isBusy("s1"))
        await b.pass(11)
        _ = try await last(b, .idle)
        #expect(await absence(b) == .silent, "it said that it works and then nothing more")
        try await act(b, "working")
        #expect(await absence(b) == nil)
        wait.cancel()
    }

    @Test func nothingPassingWaitsForAPhoneThatIsAway() async throws {
        let b = try await bench()
        b.link.event(.peer(online: false))
        _ = try await eventually { await b.service.isPhoneOnline ? nil : true }
        try await act(b, "writing")
        try await b.settle()
        #expect(await activities(b).isEmpty)
        b.link.event(.peer(online: true))
        _ = try await eventually { await b.service.isPhoneOnline ? true : nil }
        let before = await b.link.snapshots.count
        b.link.phone(.syncRequest)
        let s = try await eventually { let all = await b.link.snapshots; return all.count > before ? all.last : nil }
        #expect(s.sessions.first?.activity?.phase == .writing && s.sessions.first?.isWorking == true)
        let next = Bench.nextRev(s)
        try await act(b, "working")
        #expect(try await last(b, .working).rev > next)
    }

    @Test func aRestartForgetsTheActivityButNotTheProcess() async throws {
        let b = try await bench()
        try await act(b, "writing")
        await b.service.stop()
        let c = try await Bench(home: b.home, paired: false)
        #expect(await !c.service.isBusy("s1"))
        #expect(await c.service.session("s1")?.info.isOnline == true)
        // Claude Code ended while nobody was looking.
        await c.pass(10)
        #expect(await absence(c) == .closed)
    }

    @Test func aCallKnowsThatClaudeIsBusy() async throws {
        let kinds = Shared<[String]>([])
        let b = try await bench { d in
            let make = d.makeConversation
            d.makeConversation = { r, m, v, p in kinds.value.append(r.summary); return await make(r, m, v, p) }
        }
        try await act(b, "working")
        b.link.phone(.callRequest(CallRequest(callId: "c1", sessionId: "s1")))
        #expect(try await eventually { kinds.value.first }.contains("working right now"))
    }

    // MARK: Reachable or not

    @Test func aProcessThatEndedIsNoticedWithinSeconds() async throws {
        let b = try await bench()
        let r = try await b.request()
        b.processes.value[100] = nil
        await b.pass(9)
        await b.pass(1)
        #expect(await absence(b) == .closed)
        #expect(await b.service.nextWake() <= b.clock.now + 30_000)
        #expect(await b.status(r.id) == .open)
        await b.pass(60)
        #expect(await b.status(r.id) == .cancelled)
        // One that hangs is ended by hand.
        let hung = try await bench()
        let wait = try await listen(hung)
        wait.cancel()
        _ = try await eventually { await hung.service.isConnected("s1") ? nil : true }
        await hung.pass(16)
        #expect(await absence(hung) == .silent)
        await hung.pass(60)
        #expect(await absence(hung) == .silent, "it still runs")
        hung.processes.value[100] = nil
        #expect(await hung.service.nextWake() <= hung.clock.now + 10_000)
        await hung.pass(10)
        #expect(await absence(hung) == .closed)
        func news() async -> Int { await hung.link.sent.count { if case .session = $0 { true } else { false } } }
        try await hung.settle()
        let told = await news()
        await hung.pass(60)
        try await hung.settle()
        #expect(await news() == told, "said once")
        // Its number is used again by another program.
        let c = try await bench()
        c.processes.value[100] = 2
        await c.pass(10)
        #expect(await absence(c) == .closed)
    }

    @Test func aSessionWithoutAConnectionIsSilent() async throws {
        let b = try await bench()
        let wait = try await listen(b)
        await b.pass(100)
        #expect(await absence(b) == nil)
        wait.cancel()
        _ = try await eventually { await b.service.isConnected("s1") ? nil : true }
        #expect(await b.service.nextWake() <= b.clock.now + 15_000)
        await b.pass(14)
        #expect(await absence(b) == nil)
        await b.pass(1)
        #expect(await absence(b) == .silent)
        let told = await b.link.sent.compactMap { if case .session(let s) = $0 { s } else { nil } }.last
        #expect(told?.isOnline == false && told?.absence?.reason == .silent)
        // One sign of life is enough.
        _ = await b.service.readInbox("s1", timeoutMs: 0, pid: 100)
        #expect(await absence(b) == nil)
        #expect(await b.service.session("s1")?.info.isOnline == true)
    }

    @Test func aMessageInTheHandsOfASilentSessionIsOfferedAgain() async throws {
        let b = try await bench()
        let m = try await write(b, "Selam")
        #expect(try await b.inbox().id == m.id)
        await b.pass(89)
        #expect(await absence(b) == nil)
        await b.pass(1)
        #expect(await absence(b) == .silent)
        #expect(try await b.inbox().id == m.id, "at once, not after two minutes")
        #expect(await message(b, m.id)?.delivery == .queued)
    }

    @Test func theGoodbyeSettlesEverythingInOneCommand() async throws {
        let b = try await bench()
        let r = try await b.request()
        try await command(b, "session", ["enabled": .bool(true), "online": .bool(false), "endReason": .string("closed"), "pid": .int(100)])
        #expect(await b.status(r.id) == .cancelled)
        #expect(await absence(b) == .closed)
        // A reload is no goodbye, as long as the plugin comes back.
        let c = try await bench()
        let open = try await c.request()
        try await command(c, "session", ["online": .bool(false), "endReason": .string("reload"), "pid": .int(100)])
        #expect(await c.status(open.id) == .open)
        #expect(await absence(c) == nil)
        await c.pass(15)
        #expect(await absence(c) == .silent)
    }

    @Test func theGoodbyeOfAnOlderProcessEndsOnlyItsOwn() async throws {
        let b = try await bench()
        let old = try await b.request()
        b.clock.advance(1)
        // The conversation was resumed before the first process was gone.
        try await command(b, "session", ["enabled": .bool(true), "online": .bool(true), "pid": .int(200)])
        let new = try await b.request()
        try await command(b, "session", ["enabled": .bool(true), "online": .bool(false), "endReason": .string("closed"), "pid": .int(100)])
        #expect(await absence(b) == nil)
        #expect(await b.service.session("s1")?.process?.id == 200)
        #expect(await b.status(old.id) == .cancelled)
        #expect(await b.status(new.id) == .open)
        // Nothing runs any more that could speak against it.
        b.processes.value = [100: 1]
        try await command(b, "session", ["enabled": .bool(true), "online": .bool(false), "endReason": .string("closed"), "pid": .int(100)])
        #expect(await absence(b) == .closed)
    }

    @Test func lateCommandsDoNotBringASessionBack() async throws {
        let b = try await bench()
        let m = try await write(b, "Selam")
        _ = try await b.inbox()
        try await command(b, "session", ["enabled": .bool(true), "online": .bool(false), "endReason": .string("closed"), "pid": .int(100)])
        #expect(await absence(b) == .closed)
        b.clock.advance(1)
        // Each command is a process of its own, so what was sent before the goodbye can arrive after it.
        try await command(b, "message", ["text": .string("Son sözüm bu.")])
        try await command(b, "message", ["text": .string("Bir not."), "isNote": .bool(true)])
        try await command(b, "ack", ["messageId": .string(m.id), "delivered": .bool(true)])
        await #expect(throws: EraFailure.self) { try await act(b, "working") }
        await #expect(throws: EraFailure.self) { try await command(b, "inbox", ["timeoutMs": .int(0), "pid": .int(100)]) }
        #expect(await message(b, m.id)?.delivery == .delivered)
        #expect(await b.service.state.messages.contains { $0.message.text == "Son sözüm bu." })
        let s = try #require(await b.service.session("s1"))
        #expect(s.info.absence?.reason == .closed && !s.info.isOnline && s.process == nil && s.info.lastActivityAt == b.clock.now)
        await b.pass(600)
        #expect(await absence(b) == .closed)
        // The conversation goes on.
        try await command(b, "session", ["enabled": .bool(true), "online": .bool(true), "pid": .int(200)])
        #expect(await absence(b) == nil)
        try await act(b, "working", ["pid": .int(200)])
        #expect(await b.service.isBusy("s1"))
    }

    @Test func aNoteAboutSomethingThatWaitsIsAlwaysHeard() async throws {
        let b = try await bench()
        _ = try await b.service.reply(sessionId: "s1", cwd: "/tmp/proje", text: "Bakıyorum.")
        try await command(b, "message", ["text": .string("Bitti."), "isNote": .bool(true)])
        try await command(b, "message", ["text": .string("Mac'inde bir onay kartı açık."), "isNote": .bool(true), "isUrgent": .bool(true)])
        let all = try await eventually { let a = try await alerts(b); return a.count == 3 ? a : nil }
        #expect(all.first { $0.body == "Bitti." }?.hasSound == false && all.first { $0.body.hasPrefix("Mac'inde") }?.hasSound == true)
        #expect(await b.service.nextWake() > b.clock.now, "nothing rings")
    }

    @Test func switchingOffRefusesWhatWaits() async throws {
        let b = try await bench()
        let m = try await write(b, "Selam")
        try await command(b, "session", ["enabled": .bool(false), "online": .bool(true), "pid": .int(100)])
        #expect(await absence(b) == .off)
        let failed = await message(b, m.id)
        #expect(failed?.delivery == .failed && failed?.failure == .off)
        #expect(await b.service.state.inbox.isEmpty)
        #expect(try await write(b, "Orada mısın?").failure == .off)
        // It was already on its way into the conversation.
        await b.service.acknowledge(messageId: m.id, delivered: true)
        let read = await message(b, m.id)
        #expect(read?.delivery == .delivered && read?.failure == nil)
        try await command(b, "session", ["enabled": .bool(true), "online": .bool(true), "pid": .int(100)])
        #expect(await absence(b) == nil)
    }

    // MARK: Messages

    @Test func aMessageWaitsAWeekForItsSession() async throws {
        let b = try await bench()
        let m = try await write(b, "Selam")
        try await command(b, "session", ["online": .bool(false), "endReason": .string("closed")])
        await b.pass(6 * 86_400)
        #expect(await message(b, m.id)?.delivery == .queued)
        await b.pass(86_400)
        let old = await message(b, m.id)
        #expect(old?.delivery == .failed && old?.failure == .expired)
        let a = try await eventually { try await alerts(b).last }
        #expect(a.body == "Mesajın 7 gün boyunca okunamadı." && a.hasSound)
    }

    @Test func refusedMessagesSayWhy() async throws {
        let b = try await bench()
        let m = try await write(b, "Selam")
        _ = try await b.inbox()
        try await command(b, "ack", ["messageId": .string(m.id), "delivered": .bool(false), "reason": .string("refused")])
        #expect(await message(b, m.id)?.failure == .refused)
        let large = try await write(b, "") { $0.attachments = [Attachment(id: "a", number: 1, name: "a.jpg", mime: "image/jpeg", size: 20 << 20)] }
        #expect(large.delivery == .failed && large.failure == .tooLarge)
    }

    @Test func aFileThatDoesNotComeIsNotWaitedForForever() async throws {
        let b = try await bench { $0.uploadRetry = 0.05 }
        await b.link.failDownloads(true)
        let photo = try await write(b, "Şuna bak") { $0.attachments = [Attachment(id: "yok", number: 1, name: "a.jpg", mime: "image/jpeg", size: 1000)] }
        #expect(photo.delivery == .queued && photo.stage == .file)
        let next = try await write(b, "Bunu düzelt")
        #expect(await b.service.inbox("s1", timeoutMs: 0).isEmpty, "it means nothing without the picture")
        #expect(await b.service.nextWake() <= b.clock.now + 90_000)
        await b.pass(50); await b.pass(39)
        #expect(await b.service.inbox("s1", timeoutMs: 0).isEmpty)
        await b.pass(1)
        let failed = await message(b, photo.id)
        #expect(failed?.delivery == .failed && failed?.failure == .file && failed?.stage == nil)
        #expect(try await b.inbox().id == next.id)
    }

    @Test func aVoiceMessageSaysWhatItWaitsFor() async throws {
        let isHeld = Shared(true)
        let b = try await bench { $0.readVoice = { _, _, _, _ in
            while isHeld.value { try? await Task.sleep(for: .milliseconds(5)) }
            return "Merhaba"
        } }
        func speak() async throws -> ChatMessage {
            let blob = await b.link.put(wav)
            return try await write(b, "") { $0.voice = VoiceNote(durationMs: 2_000, levels: [1]); $0.attachments = [Attachment(id: blob, number: 1, name: "ses.m4a", mime: VoiceNote.mime, size: 44)] }
        }
        let m = try await speak()
        _ = try await eventually { await message(b, m.id)?.stage == .transcribing ? true : nil }
        let next = try await write(b, "Bir de şu")
        // It takes long, but only this message waits for it.
        await b.pass(60); await b.pass(30)
        #expect(try await b.inbox().id == next.id)
        #expect(await message(b, m.id)?.delivery == .queued)
        isHeld.value = false
        #expect(try await b.inbox().text.contains("Merhaba"))
        #expect(await message(b, m.id)?.stage == nil)
        // One that nobody finishes.
        isHeld.value = true
        let stuck = try await speak()
        _ = try await eventually { await message(b, stuck.id)?.stage == .transcribing ? true : nil }
        await b.pass(80); await b.pass(80); await b.pass(21)
        let failed = await message(b, stuck.id)
        #expect(failed?.failure == .unclear && failed?.voice?.isUnclear == true)
        isHeld.value = false
    }

    @Test func anUrgentMessageEndsTheWaitAtOnce() async throws {
        let b = try await bench()
        let m = try await write(b, "Dur!")
        _ = try await b.inbox()
        let wait = try await listen(b)
        b.link.phone(.chatUrgent(ChatUrgent(sessionId: "s1", messageId: "başka")))
        b.link.phone(.chatUrgent(ChatUrgent(sessionId: "s1", messageId: m.id)))
        let reply = await wait.value
        #expect(reply == InboxReply(messages: [], urgent: [m.id]))
        // Told once. A reader that vanished before is told again.
        #expect(await b.service.readInbox("s1", timeoutMs: 0).isEmpty)
        await b.service.returnToInbox([], urgent: [m.id])
        #expect(try await command(b, "inbox", ["timeoutMs": .int(0)])["urgent"] == .array([.string(m.id)]))
        await b.service.acknowledge(messageId: m.id, delivered: true)
        b.link.phone(.chatUrgent(ChatUrgent(sessionId: "s1", messageId: m.id)))
        try await b.settle()
        #expect(await b.service.readInbox("s1", timeoutMs: 0).isEmpty, "it is read already")
        #expect(await message(b, m.id)?.delivery == .delivered)
    }

    @Test func theSameIdAgainChangesNothing() async throws {
        let b = try await bench()
        let words: [String: JSONValue] = ["text": .string("Hazır."), "messageId": .string("11111111-aaaa")]
        async let one = command(b, "message", words)
        async let two = command(b, "message", words)
        #expect(try await [one, two] == [.object(["messageId": .string("11111111-aaaa")]), .object(["messageId": .string("11111111-aaaa")])])
        let note = try await command(b, "message", ["text": .string("Mac'te durduruldu."), "isNote": .bool(true), "messageId": .string("22222222-aaaa")])
        #expect(try await command(b, "message", ["text": .string("Mac'te durduruldu."), "isNote": .bool(true), "messageId": .string("22222222-aaaa")]) == note)
        #expect(await b.service.state.messages.map(\.message.id).sorted() == ["11111111-aaaa", "22222222-aaaa"])
        await #expect(throws: EraFailure.self) { try await command(b, "message", ["text": .string("x"), "messageId": .string("../../x")]) }

        let ask: [String: JSONValue] = ["kind": .string("call"), "prompt": .string("Göndereyim mi?"), "requestId": .string("33333333-aaaa")]
        async let first = command(b, "request", ask)
        async let second = command(b, "request", ask)
        #expect(try await [first["requestId"]?.string, second["requestId"]?.string] == ["33333333-aaaa", "33333333-aaaa"])
        #expect(try await command(b, "request", ask)["requestId"]?.string == "33333333-aaaa")
        #expect(await b.service.state.requests.count == 1)
        await #expect(throws: EraFailure.self) { try await command(b, "request", ask.merging(["sessionId": .string("s2")]) { $1 }) }
    }

    @Test func theFirstWordsAndTheEndOfATurnMakeASound() async throws {
        let b = try await bench()
        func say(_ text: String, isLast: Bool = false) async throws -> Bool {
            let before = try await alerts(b).count
            _ = try await b.service.reply(sessionId: "s1", cwd: "/tmp/proje", text: text, isLast: isLast)
            return try await eventually(text) { let a = try await alerts(b); return a.count > before ? a.last?.hasSound : nil }
        }
        try await act(b, "working")
        #expect(try await say("Bakıyorum."))
        b.clock.advance(7)
        #expect(try await !say("Az kaldı.", isLast: true), "the first one was just heard")
        b.clock.advance(1)
        #expect(try await say("Bitti.", isLast: true))
        // The next turn begins at once: its first words are no news.
        try await act(b, "idle"); try await act(b, "working")
        b.clock.advance(10)
        #expect(try await !say("Bakıyorum."))
        b.clock.advance(30)
        #expect(try await !say("Hâlâ sürüyor."))
        try await act(b, "idle")
        b.clock.advance(20)
        try await act(b, "working")
        #expect(try await say("Yeni cevap."), "a minute after the last sound")
    }

    // MARK: Awake

    @Test func theMacStaysAwakeForAChatThatHasToBeReachable() async throws {
        let b = try await bench()
        await b.pass(1)
        #expect(!b.awake.value, "on battery, and nobody waits")
        b.isOnMains.value = true
        await b.pass(1)
        #expect(b.awake.value)
        b.isOnMains.value = false
        await b.pass(1)
        #expect(!b.awake.value)
        let m = try await write(b, "Selam")
        #expect(b.awake.value)
        _ = try await b.inbox()
        await b.service.acknowledge(messageId: m.id, delivered: true)
        #expect(!b.awake.value)
        try await act(b, "working")
        #expect(b.awake.value, "a turn for the phone")
        try await act(b, "idle")
        #expect(!b.awake.value)
        try await act(b, "working")
        #expect(!b.awake.value, "a turn of the Mac")
        b.isOnMains.value = true
        try await command(b, "session", ["online": .bool(false), "endReason": .string("closed")])
        #expect(!b.awake.value)
    }

    // MARK: The permission window

    @Test func aPermissionWindowIsToldOnceAndEndsByItself() async throws {
        let b = try await bench()
        let wait = try await listen(b)
        try await command(b, "session", ["sessionId": .string("s2"), "enabled": .bool(true), "online": .bool(true), "pid": .int(200)])
        let r = try await b.request()
        try await act(b, "working", ["text": .string("Dosyalara bakıyor")])
        b.asksPermission.value = true
        #expect(await b.service.nextWake() <= b.clock.now + 3_000)
        func look() async throws {
            let before = await b.service.window.lookedAt
            await b.pass(3)
            _ = try await eventually("a look") { let w = await b.service.window; return w.lookedAt > before && !w.isLooking ? true : nil }
        }
        try await look()
        #expect(await activities(b).last?.phase == .working, "one look is not enough")
        try await look()
        let held = try await last(b, .waitingAtMac)
        #expect(held.cause == .permission && held.sessionId == "s1")
        #expect(await !activities(b).contains { $0.sessionId == "s2" }, "nothing runs there")
        // Nobody can report in while the window stands there, for however long.
        for _ in 0..<60 { try await look() }
        #expect(await absence(b) == nil)
        #expect(await activities(b).last?.phase == .waitingAtMac)
        #expect(await b.status(r.id) == .open)
        let told = try await alerts(b).filter { $0.body == "Mac'inde bir izin penceresi açık. Onaylanana kadar bekliyorum." }
        #expect(told.count == 1 && told[0].hasSound)
        b.asksPermission.value = false
        try await look()
        #expect(await activities(b).last?.phase == .waitingAtMac)
        try await look()
        #expect(try await last(b, .working).text == "Dosyalara bakıyor")
        wait.cancel()
    }

    @Test func whoGoesOnWorkingDoesNotWaitForTheWindow() async throws {
        let b = try await bench()
        try await act(b, "working")
        b.asksPermission.value = true
        for _ in 0..<2 {
            let before = await b.service.window.lookedAt
            await b.pass(3)
            _ = try await eventually { let w = await b.service.window; return w.lookedAt > before && !w.isLooking ? true : nil }
        }
        _ = try await last(b, .waitingAtMac)
        b.clock.advance(5)
        try await act(b, "writing")
        _ = try await last(b, .writing)
        try await act(b, "working")
        _ = try await last(b, .working)
    }

    @Test func onlyAQuestionOfMacOSCounts() async throws {
        let shown = Shared<Set<Int>>([7]), isAsking = Shared<Bool?>(false), reads = Shared(0)
        let w = PermissionWindow(windows: { shown.value }, questions: { reads.value += 1; return isAsking.value })
        // "EraMessenger quit unexpectedly" stands there for days: read twice, then known.
        for _ in 0..<5 { #expect(await !w.isOpen()) }
        #expect(reads.value == 2)
        shown.value = [7, 8]; isAsking.value = true
        #expect(await w.isOpen())
        // The note scrolls out of what is read, the window stays.
        isAsking.value = false
        #expect(await w.isOpen())
        #expect(reads.value == 3)
        shown.value = [7]
        #expect(await !w.isOpen())
        // Who may not read the notes has the window only.
        isAsking.value = nil; shown.value = [9]
        #expect(await w.isOpen())
        let log = """
        2026-12-30 10:00:01.000 Df tccd[1:2] [com.apple.TCC:access] AUTHREQ_PROMPTING: msgID=5.1, service=kTCCServiceSystemPolicyDocumentsFolder, subject=x,
        2026-12-30 10:00:01.100 Df tccd[1:2] [com.apple.TCC:access] AUTHREQ_RESULT: msgID=5.2, authValue=2, authReason=4
        """
        #expect(PermissionWindow.hasOpenQuestion(log))
        #expect(!PermissionWindow.hasOpenQuestion(log + "\n… AUTHREQ_RESULT: msgID=5.1, authValue=2, authReason=2"))
        #expect(!PermissionWindow.hasOpenQuestion(""))
    }

    // MARK: Files

    @Test func theServiceOpensNothingOutsideItsOwnFolder() async throws {
        let b = try await bench()
        let outside = b.home.root.deletingLastPathComponent().appendingPathComponent("\(b.home.root.lastPathComponent)-gizli.txt")
        try Data("gizli".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        await #expect(throws: (any Error).self) { try await command(b, "files", ["files": .array([.string(outside.path)])]) }
        await #expect(throws: EraFailure(Service.noPaths)) { try await command(b, "request", ["kind": .string("call"), "images": .array([.string(outside.path)])]) }
        let id = UUID(), folder = b.home.temp.appendingPathComponent("dosya-\(id.uuidString.lowercased())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("a.txt"), withDestinationURL: outside)
        for name in ["../../../\(outside.lastPathComponent)", "..", "a.txt", "yok.txt"] {
            #expect(throws: Attachments.Refusal.self) { try HandedFile(name: name, copy: id, sort: .other, isHidden: false).checked(b.home) }
        }
        // The session's own `era` makes a copy, private and gone after use.
        let handed = HandedFile.hand([outside.path], cwd: nil, home: b.home, isStrict: true)
        let copy = try handed[0].checked(b.home).url
        let mode = try FileManager.default.attributesOfItem(atPath: copy.path)[.posixPermissions] as? Int
        #expect(copy.path.hasPrefix(b.home.temp.path) && mode == 0o600)
        #expect(try await Attachments.take(handed, home: b.home).files.map(\.name) == [outside.lastPathComponent])
        #expect(!FileManager.default.fileExists(atPath: copy.path) && FileManager.default.fileExists(atPath: outside.path))
        // One bad file of several: nothing is copied.
        #expect(HandedFile.hand([outside.path, "/yok"], cwd: nil, home: b.home, isStrict: true).allSatisfy { $0.copy == nil })
    }

    // MARK: Signature

    @Test func theIdentityOfTheInstalledProgramIsKept() {
        let a = String(repeating: "A", count: 40), c = String(repeating: "C", count: 40), d = String(repeating: "D", count: 40), e = String(repeating: "E", count: 40)
        let all = Signing.identities(in: """
          1) \(a) "Apple Development: Ayşe (AAAA)"
          2) \(e) "iPhone Distribution: Ayşe (TEAM)"
          3) \(c) "Apple Development: Can (CCCC)"
          4) \(d) "Developer ID Application: Ayşe (TEAM)"
          5) \(e) "Apple Development: Eski (EEEE)" (CSSMERR_TP_CERT_EXPIRED
             5 valid identities found
        """)
        #expect(all.map(\.hash) == [a, c, d, e])
        #expect(Signing.choose(all, current: nil)?.hash == d)
        #expect(Signing.choose(all, current: "Apple Development: Can (CCCC)")?.hash == c)
        #expect(Signing.choose(Array(all.prefix(2)), current: "Developer ID Application: weg")?.hash == a)
        #expect(Signing.choose([], current: nil) == nil && Signing.identities(in: "0 valid identities found").isEmpty)
        #expect(Signing.signer(of: URL(fileURLWithPath: "/bin/echo")) == nil, "signed, but not as era")
    }
}

extension Bench {
    static func nextRev(_ s: Snapshot) -> Int64 { s.sessions.compactMap { $0.activity?.rev }.max() ?? 0 }
}
