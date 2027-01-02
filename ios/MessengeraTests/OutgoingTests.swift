import EraCore
import Foundation
import Testing
@testable import Messengera

/// What the user sends and changes: nothing is lost, sent twice or out of order.
@Suite struct OutgoingStateTests {
    private func mine(_ id: String, _ at: Millis, _ delivery: ChatMessage.Delivery = .sending) -> ChatMessage {
        ChatMessage(id: id, sessionId: "s", author: .user, text: id, delivery: delivery, createdAt: at)
    }
    private func session(_ settings: ChatSettings? = nil) -> SessionInfo {
        SessionInfo(id: "s", name: "fatura-api", project: "fatura-api", isEnabled: true, isOnline: true, settings: settings)
    }

    @Test func theQueueKeepsItsOrder() {
        var s = ChatState()
        s.addUnsent(mine("a", 10))
        s.addUnsent(mine("b", 20))
        #expect(s.nextUnsent?.id == "a")
        s.markSent("a")
        #expect(s.nextUnsent?.id == "b")
        s.markFailed("b", in: "s")
        #expect(s.nextUnsent == nil && s.message("b", in: "s")?.delivery == .failed)
    }

    /// The app was stopped between sending and remembering it.
    @Test func whatTheMacHasIsNotSentAgain() {
        var s = ChatState()
        s.addUnsent(mine("a", 10))
        s.addUnsent(mine("b", 20))
        s.apply(.chat(mine("a", 10, .queued)))
        #expect(s.unsent == ["b"])
    }

    @Test func aMessageThatIsGoneDoesNotBlockTheQueue() {
        var s = ChatState()
        s.apply(.chat(ChatMessage(id: "1", sessionId: "s", author: .agent, text: "", createdAt: 5000)))
        s.delete("s")
        s.addUnsent(mine("lost", 10))  // older than the deleting, so it is not kept
        s.addUnsent(mine("a", 6000))
        #expect(s.nextUnsent?.id == "a")
    }

    /// The clock of the Mac is ahead.
    @Test func aNewMessageStandsBelowEverything() {
        var s = ChatState()
        #expect(s.nextTime("s", now: 100) == 100)
        s.apply(.chat(ChatMessage(id: "1", sessionId: "s", author: .agent, text: "", createdAt: 5000)))
        #expect(s.nextTime("s", now: 100) == 5001 && s.nextTime("s", now: 9000) == 9000)
        s.delete("s")
        s.add(mine("a", s.nextTime("s", now: 100)))
        #expect(s.messages["s"]?.map(\.id) == ["a"], "also right after deleting the chat")
    }

    @Test func theLimitSparesPinnedAndWaitingMessages() {
        var s = ChatState()
        s.apply(.session(session()))
        s.apply(.chat(ChatMessage(id: "pin", sessionId: "s", author: .agent, text: "", createdAt: 1)))
        s.addUnsent(mine("photo", 2))
        _ = s.change("s") { $0.pinnedMessages = ["pin"] }
        for i in 0..<(ChatState.keptMessages + 5) { s.apply(.chat(ChatMessage(id: "\(i)", sessionId: "s", author: .agent, text: "", createdAt: Millis(10 + i)))) }
        #expect(s.messages["s"]?.prefix(3).map(\.id) == ["pin", "photo", "5"])
        #expect(s.nextUnsent?.id == "photo")
    }

    // MARK: Changes to a chat

    @Test func theNewestChangeCounts() {
        var s = ChatState()
        s.apply(.session(session(ChatSettings(name: "Mac'teki", changedAt: 1000))))
        // The clock of the phone is behind, and still the user's change is the newer one.
        let change = s.change("s", now: 500) { $0.isPinned = true }
        #expect(change.changedAt == 1001 && change.name == "Mac'teki" && change.isPinned)
        #expect(s.settings("s") == change)
        s.apply(.session(session(ChatSettings(name: "Mac'teki", changedAt: 1000))))
        #expect(s.settings("s").isPinned, "an older state of the Mac takes nothing back")
        s.apply(.session(session(change)))
        #expect(s.changes.isEmpty && s.settings("s") == change)
        s.apply(.session(session(ChatSettings(name: "Yeni", changedAt: 2000))))
        #expect(s.settings("s").name == "Yeni")
    }

    /// Out of the list, and still there with everything in it, also after something new has arrived.
    @Test @MainActor func anArchivedChatLeavesTheList() {
        var state = ChatState()
        for id in ["s", "other"] { state.apply(.session(SessionInfo(id: id, name: id, project: "p", isEnabled: true, isOnline: true, lastActivityAt: 1))) }
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, demo: state)
        let id = "s", count = 2
        m.setPinned(true, chat: id)
        m.setArchived(true, chat: id)
        #expect(m.store.rows.count == count && m.store.rows.archived.map(\.id) == [id] && !m.store.rows.listed.contains { $0.id == id })
        #expect(!m.store.state.settings(id).isPinned)
        m.store.update { $0.add(ChatMessage(id: "new", sessionId: id, author: .agent, text: "x", createdAt: .now)) }
        #expect(m.store.rows.archived.map(\.id) == [id])
        m.setArchived(false, chat: id)
        #expect(m.store.rows.archived.isEmpty && m.store.state.settings(id).isArchived == nil)
    }

    /// It never answers a change, so the phone keeps it and offers it again.
    @Test func anOlderMacForgetsNoChange() {
        var s = ChatState()
        s.apply(.session(session()))
        _ = s.change("s", now: 500) { $0.name = "Fatura" }
        s.apply(.snapshot(Snapshot(macName: "Mac", sessions: [session()], requests: [], messages: [])))
        #expect(s.changes["s"]?.name == "Fatura" && s.settings("s").name == "Fatura")
    }

    @Test func muteEndsByItself() {
        var s = ChatState()
        _ = s.change("s", now: 500) { $0.mutedUntil = 2000 }
        #expect(s.isMuted("s", now: 1999) && !s.isMuted("s", now: 2000))
    }

    @Test func newFieldsSurviveARestart() throws {
        var s = ChatState()
        s.addUnsent(ChatMessage(id: "a", sessionId: "s", author: .user, text: "", delivery: .sending, createdAt: 1,
                                quote: Quote(messageId: "q", author: .agent, text: "Göndereyim mi?"), voice: VoiceNote(durationMs: 900, levels: [1, 50])))
        _ = s.change("s") { $0.name = "Fatura" }
        s.setAvatar(ChatAvatar(emoji: "🧾", color: 2), of: "s")
        s.removeMessage("b", in: "s")
        #expect(try EraJSON.decode(ChatState.self, from: EraJSON.encode(s)) == s)
    }
}

/// What the chat and the list show of it.
@MainActor @Suite struct OutgoingStoreTests {
    let store = ChatStore(url: nil)
    private func say(_ id: String, _ author: ChatMessage.Author, _ at: Millis, session: String = "s") {
        store.update { $0.apply(.chat(ChatMessage(id: id, sessionId: session, author: author, text: "Söz \(id)", createdAt: at))) }
    }

    @Test func theLineAboveNewMessagesStaysWhileTheChatIsOpen() {
        say("1", .agent, 1000)
        store.update { $0.markRead("s") }
        say("2", .agent, 2000)
        say("3", .agent, 3000)
        store.visible = "s"
        let t = store.thread("s")
        #expect(t.unread?.first == "2" && t.unread?.count == 2)
        #expect(t.items.map(\.id).dropFirst() == ["1", "unread", "2", "3"])
        say("4", .agent, 4000)
        #expect(t.items.map(\.id).dropFirst() == ["1", "unread", "2", "3", "4"], "it does not move")
        store.forgetUnread("s")
        #expect(t.items.map(\.id).dropFirst() == ["1", "2", "3", "4"])
        store.visible = nil
        store.visible = "s"
        #expect(t.unread == nil)
    }

    @Test func ownNamePinAndMuteReachTheList() {
        say("1", .agent, 1000)
        say("2", .agent, 9000, session: "s2")
        store.update {
            $0.apply(.session(SessionInfo(id: "s", name: "fatura-api", project: "fatura-api", isEnabled: true, isOnline: true)))
            _ = $0.change("s") { ($0.name, $0.isPinned, $0.mutedUntil, $0.pinnedMessages) = ("Fatura", true, .now + 60_000, ["gone", "1"]) }
        }
        #expect(store.rows.map(\.id) == ["s", "s2"] && store.rows[0].name == "Fatura" && store.rows[0].isPinned && store.rows[0].isMuted)
        let t = store.thread("s")
        #expect(t.name == "Fatura" && t.project == "fatura-api" && t.canCall && t.pinned == [PinnedMessage(id: "1", isMine: false, text: "Söz 1", at: 1000)])
    }

    @Test func aVoiceMessageHasAPreview() {
        store.update {
            $0.add(ChatMessage(id: "v", sessionId: "s", author: .user, text: "", attachments: [EraCore.Attachment(id: "x", number: 1, name: "a.m4a", mime: VoiceNote.mime, size: 1)],
                               delivery: .sending, createdAt: 1, voice: VoiceNote(durationMs: 900, levels: [])))
        }
        #expect(store.rows[0].preview == ChatPreview(kind: .own(.onPhone), text: "0:01", symbol: "mic"))
    }

    /// As the version before the chat settings wrote it.
    @Test func theFileOfTheVersionBeforeStillOpens() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
        let old = """
        {"macName":"Mac","sessions":{"s":{"id":"s","name":"Fatura","project":"fatura-api","isEnabled":true,"isOnline":true,"lastActivityAt":5}},
         "requests":{"r":{"id":"r","sessionId":"s","sessionName":"Fatura","kind":"call","status":"applied","risk":"low","title":"t","summary":"","prompt":"p","choices":[],"questions":[],"attachments":[],"actionHash":"h","createdAt":3,"expiresAt":9}},
         "lastRead":{"s":1},"markedUnread":["s"],"drafts":{"s":"yarım"},"deletedAt":{"x":7},
         "calls":[{"id":"c","requestId":"r","sessionId":"s","name":"Fatura","at":4,"isOutgoing":false,"result":"answered","seconds":65}],
         "decisions":{"r":{"id":"d","verdict":"allow","sentAt":5,"text":"Evet"}},
         "messages":{"s":[{"id":"m","sessionId":"s","author":"user","text":"Merhaba","isSpoken":false,"attachments":[],"delivery":"sending","createdAt":2}]}}
        """
        try Data(old.utf8).write(to: url)
        let s = ChatStore(url: url).state
        #expect(s.sessions["s"]?.settings == nil && s.calls.count == 1 && s.drafts["s"] == Draft(text: "yarım") && s.markedUnread == ["s"] && s.deletedAt["x"] == 7)
        #expect(s.messages["s"]?.first?.text == "Merhaba" && s.unsent.isEmpty && s.avatars.isEmpty && s.changes.isEmpty && s.nextUnsent == nil)
    }
}

/// The file with the chats is damaged, or was written by a newer version.
@MainActor @Suite struct DamagedFileTests {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID())/chats.json")
    var damaged: URL { url.deletingLastPathComponent().appending(path: "chats.damaged.json") }
    init() throws { try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true) }

    @Test func oneBadEntryTakesNothingElseAlong() throws {
        var s = ChatState()
        for id in ["good", "bad"] {
            s.apply(.request(EraRequest(id: "r-\(id)", sessionId: "s", sessionName: "S", kind: .call, risk: .low, title: "t", summary: "", prompt: "p", expiresAt: .now + 60_000)))
            s.apply(.chat(ChatMessage(id: "m-\(id)", sessionId: "s", author: .agent, text: id, createdAt: 1)))
            s.add(CallRecord(id: "c-\(id)", requestId: "", sessionId: "s", name: "S", at: 1, result: .answered))
        }
        s.setDraft("yarım", in: "s")
        var file = try #require(JSONSerialization.jsonObject(with: EraJSON.encode(s)) as? [String: Any])
        var requests = file["requests"] as! [String: [String: Any]], messages = file["messages"] as! [String: [[String: Any]]], calls = file["calls"] as! [[String: Any]]
        requests["r-bad"]!["kind"] = "hologram"
        messages["s"]![1]["author"] = "somebody"
        calls[1]["at"] = "yesterday"
        (file["requests"], file["messages"], file["calls"], file["lastRead"]) = (requests, messages, calls, 5)
        try JSONSerialization.data(withJSONObject: file).write(to: url)

        let read = ChatStore(url: url).state
        #expect(read.requests.keys.sorted() == ["r-good"] && read.messages["s"]?.map(\.id) == ["m-good"] && read.calls.map(\.id) == ["c-good"])
        #expect(read.drafts["s"]?.text == "yarım" && read.lastRead.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: damaged.path))
    }

    @Test func whatCannotBeReadIsPutAside() throws {
        let broken = Data("{\"messages\":{\"s\":[{\"id\"".utf8)
        try broken.write(to: url)
        let store = ChatStore(url: url)
        store.setDraft("yeni", in: "s")
        store.flush()
        #expect(try Data(contentsOf: damaged) == broken)
        #expect(ChatStore(url: url).draft("s") == "yeni")
        store.reset()
        #expect(!FileManager.default.fileExists(atPath: damaged.path), "the chats of a Mac that is gone")
    }
}

/// `AppModel` without a connection: everything must wait, also over a restart.
@MainActor @Suite(.serialized) struct OutgoingModelTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "outgoing-\(UUID())")
    let defaults = UserDefaults(suiteName: "outgoing-\(UUID())")!
    let keys = try! DeviceKeys.create()
    let pairing = Pairing(config: RelayConfig(relay: "http://127.0.0.1:1", room: "oda", token: "t", rootKey: SecureChannel.newRootKey().base64url), macName: "Mac")

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: folder.appending(path: "relay-oda.json"))
    }
    func model() -> AppModel { AppModel(folder: folder, audio: ScriptedAudio(), useCallKit: false, defaults: defaults, secrets: { [pairing, keys] in (pairing, keys) }, permissions: Permissions(microphone: .granted)) }
    let photo = OutgoingPhoto(data: Data([1, 2, 3]), width: 4, height: 3)

    @Test func aPhotoAndWhatFollowsItSurviveARestart() async throws {
        let first = model()
        #expect(await first.send("Şuna bak", photos: [photo], to: "s") == nil)
        #expect(await first.send("Sonra bunu yap", to: "s") == nil)
        // The app is stopped here; nothing else is saved.
        let second = model()
        #expect(second.store.state.messages["s"]?.map(\.text) == ["Şuna bak", "Sonra bunu yap"])
        #expect(second.store.state.unsent == second.store.state.messages["s"]?.map(\.id), "the text does not overtake the photo")
        let picture = try #require(second.store.state.nextUnsent?.attachments.first)
        #expect(picture.mime == "image/jpeg" && picture.width == 4)
        #expect(await second.images.waiting(picture.id) == photo.data)
        #expect(try await second.images.data(picture.id) == photo.data, "it can be shown before it is sent")
    }

    /// Writing the files takes a while; the text is sent in that time.
    @Test func nothingOvertakesPhotosThatAreBeingWritten() async throws {
        let m = model()
        let photos = (0..<10).map { _ in OutgoingPhoto(data: Data(count: 4 << 20), width: 4, height: 3) }
        // They begin in this order, which `async let` does not promise.
        let first = Task { @MainActor in await m.send("Şunlara bak", photos: photos, to: "s") }, second = Task { @MainActor in await m.send("Hangisi daha iyi?", to: "s") }
        #expect(await [first.value, second.value] == [nil, nil])
        #expect(m.store.state.messages["s"]?.map(\.text) == ["Şunlara bak", "Hangisi daha iyi?"])
        #expect(m.store.state.unsent == m.store.state.messages["s"]?.map(\.id))
    }

    @Test func aTextThatIsTooLongNeverBecomesAMessage() async throws {
        let m = model()
        let long = String(repeating: "a", count: ChatMessage.maxText + 1)
        #expect(await m.send(long, photos: [photo], to: "s") == AppModel.tooLong)
        #expect(m.store.state.messages["s"] == nil && m.store.state.nextUnsent == nil)
        #expect(await m.images.waiting(photo.id) == nil)
        #expect(await m.send(String(long.dropLast()), to: "s") == nil)
        // Few characters can still be too many bytes.
        #expect(await m.send(String(repeating: "👨‍👩‍👧‍👦", count: 15_000), to: "s") == AppModel.tooLong)
        // An older version let it through; sending it again must not lose it.
        let old = ChatMessage(id: "old", sessionId: "s", author: .user, text: long, delivery: .failed, createdAt: 1)
        m.store.update { $0.add(old) }
        m.resend(old)
        try await Task.sleep(for: .milliseconds(200))
        #expect(m.store.state.message("old", in: "s") == old && m.store.state.messages["s"]?.count == 2)
    }

    @Test func aVoiceMessageWaitsToo() async throws {
        let m = model()
        #expect(await m.send(VoiceRecorder.Recording(data: Data([9]), note: VoiceNote(durationMs: 1200, levels: [3])), to: "s") == nil)
        let sent = try #require(m.store.state.nextUnsent)
        #expect(sent.voice?.durationMs == 1200 && sent.text.isEmpty && sent.attachments.first?.mime == VoiceNote.mime)
        #expect(await m.images.waiting(sent.attachments[0].id) == Data([9]))
    }

    @Test func theFilesOfADeletedChatAreDeleted() async throws {
        let m = model()
        _ = await m.send("", photos: [photo], to: "s")
        m.delete(chat: "s")
        #expect(m.store.state.nextUnsent == nil)
        for _ in 0..<50 where await m.images.waiting(photo.id) != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(await m.images.waiting(photo.id) == nil)
    }

    @Test func aFailedPhotoIsSentAgainOnce() async throws {
        let m = model()
        _ = await m.send("", photos: [photo], to: "s")
        let id = try #require(m.store.state.nextUnsent?.id)
        m.store.update { $0.markFailed(id, in: "s") }
        let failed = try #require(m.store.state.message(id, in: "s"))
        m.resend(failed)
        m.resend(failed)
        #expect(m.store.state.message(id, in: "s") != nil, "it stays until the new one is there")
        for _ in 0..<50 where m.store.state.nextUnsent == nil { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(100))
        let again = try #require(m.store.state.nextUnsent)
        #expect(m.store.state.messages["s"]?.count == 1 && again.id != id && again.attachments[0].id != photo.id)
        #expect(await m.images.waiting(again.attachments[0].id) == photo.data)
        #expect(await m.images.waiting(photo.id) == nil)
    }

    @Test func theQuoteGoesAlongOnce() async throws {
        let m = model()
        m.store.update { $0.apply(.chat(ChatMessage(id: "q", sessionId: "s", author: .agent, text: "**Hazır**", createdAt: 1))) }
        m.reply(to: try #require(m.store.state.message("q", in: "s")))
        _ = await m.send("Bunu gönder", to: "s")
        _ = await m.send("Teşekkürler", to: "s")
        #expect(m.store.state.messages["s"]?.suffix(2).map(\.quote) == [Quote(messageId: "q", author: .agent, text: "Hazır"), nil])
    }

    @Test func changesToAChat() {
        let m = model()
        m.store.update { $0.apply(.session(SessionInfo(id: "s", name: "fatura-api", project: "", isEnabled: true, isOnline: true))) }
        m.rename("s", to: "fatura-api")
        #expect(m.store.state.changes.isEmpty, "nothing was changed")
        m.rename("s", to: "  Fatura\nişleri ")
        #expect(m.store.thread("s").name == "Fatura işleri")
        m.rename("s", to: "")
        #expect(m.store.thread("s").name == "fatura-api")
        for i in 0..<25 { m.setPinned(true, message: "\(i)", in: "s") }
        m.setPinned(true, message: "10", in: "s")
        m.setPinned(false, message: "24", in: "s")
        let pinned = m.store.state.settings("s").pinnedMessages
        #expect(pinned.count == ChatSettings.maxPinnedMessages - 1 && pinned.last == "10")
    }

    @Test func aChatCanBeCalledWithoutAQuestion() {
        let m = model()
        m.store.update { $0.apply(.session(SessionInfo(id: "s", name: "Fatura", project: "", isEnabled: true, isOnline: false))) }
        m.call("s")
        #expect(m.calls.call?.isOutgoing == true && m.calls.call?.ring.requestId == "" && m.callRequestId == nil)
        m.calls.hangUp()
        #expect(m.calls.call == nil)
    }
}

@Suite struct OutgoingFileTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    @Test func aSentFileIsFoundUnderItsNewName() async throws {
        let store = ImageStore(folder: folder) { _ in throw RelayError.offline }
        let id = UUID().uuidString.lowercased(), blob = UUID().uuidString.lowercased()
        try await store.keep(Data([7]), as: id)
        await store.uploaded(id, as: blob)
        await store.forget(waiting: id)
        #expect(await store.waiting(id) == nil)
        #expect(try await store.data(blob) == Data([7]))
        await #expect(throws: ImageStore.Failure.offline) { try await store.data(id) }
    }

    @Test func onlyOldFilesOfNoMessageAreSwept() async throws {
        let store = ImageStore(folder: folder) { _ in throw RelayError.offline }
        try await store.keep(Data([1]), as: "a")
        try await store.keep(Data([2]), as: "b")
        await store.sweep(keeping: [])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "outgoing").path).count == 2, "their message may be in the making")
        await store.sweep(keeping: ["a"], olderThan: -1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "outgoing").path) == ["a"])
    }
}
