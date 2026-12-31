import EraCore
import Foundation
import Testing
@testable import EraMessenger

private func request(_ id: String = "r", session: String = "s", risk: Risk = .medium, kind: RequestKind = .permission, status: RequestStatus = .open,
                     choices: [Choice] = [], label: String? = nil, created: Millis, prompt: String = "Göndereyim mi?") -> EraRequest {
    EraRequest(id: id, sessionId: session, sessionName: "Fatura", kind: kind, status: status, risk: risk, title: "t", summary: "s", prompt: prompt,
               choices: choices, yesLabel: label, createdAt: created, expiresAt: .now + 3_600_000)
}
private func record(_ id: String, request: String = "r", session: String = "s", at: Millis, _ result: CallRecord.Result = .missed, seconds: Int? = nil) -> CallRecord {
    CallRecord(id: id, requestId: request, sessionId: session, name: "Fatura", at: at, result: result, seconds: seconds)
}

private extension Date { var millis: Millis { Millis(timeIntervalSince1970 * 1000) } }

/// What the lists and the chat show, derived from `ChatState`.
@MainActor @Suite struct ChatListTests {
    let store = ChatStore(url: nil)
    let start = Millis.now - 60_000
    func say(_ id: String, _ author: ChatMessage.Author, _ text: String, _ at: Millis, session: String = "s", request: String? = nil,
             delivery: ChatMessage.Delivery = .delivered, pictures: Int = 0) {
        let shots = (0..<pictures).map { EraCore.Attachment(id: "\(id)-\($0)", number: $0 + 1, name: "a.png", mime: "image/png", size: 1) }
        store.update { $0.apply(.chat(ChatMessage(id: id, sessionId: session, author: author, text: text, attachments: shots, requestId: request, delivery: delivery, createdAt: start + at))) }
    }
    var row: ChatRow? { store.rows.first { $0.id == "s" } }

    @Test func thePreviewIsTheNewestThing() {
        say("1", .agent, "**Bitti**,\nbakar mısın?", 1)
        #expect(row?.preview == ChatPreview(kind: .message, text: "Bitti, bakar mısın?"))
        say("2", .user, "Tamam", 2, delivery: .queued)
        #expect(row?.preview == ChatPreview(kind: .own(.onMac), text: "Tamam"))
        say("3", .agent, "", 3, pictures: 3)
        #expect(row?.preview == ChatPreview(kind: .files(word: "fotoğraf"), text: "3 fotoğraf", symbol: "camera"))
        store.update { $0.add(record("c", at: start + 4)) }
        #expect(row?.preview == ChatPreview(kind: .missedCall, text: "Cevapsız arama") && row?.at == start + 4)
        store.update { $0.apply(.request(request(kind: .call, created: start, prompt: "**Göndereyim mi?**"))) }
        #expect(row?.preview == ChatPreview(kind: .question, text: "Göndereyim mi?") && row?.canCall == true)
        say("4", .agent, "## Sonuç\n\n- Bir\n- İki", 5, session: "s2")
        #expect(store.rows.first { $0.id == "s2" }?.preview.text == "Sonuç • Bir • İki")
    }

    @Test func theListSaysWhatAPermissionOrAPlanIsAbout() {
        func preview(_ kind: RequestKind, _ title: String, detail: String? = nil) -> String {
            EraRequest(id: "r", sessionId: "s", sessionName: "S", kind: kind, risk: .medium, title: title, summary: "", prompt: "Onaylıyor musun?", detail: detail, expiresAt: .max).preview
        }
        #expect(preview(.permission, "Menu.tsx dosyasını değiştirmek istiyor") == "Menu.tsx dosyasını değiştirmek istiyor")
        #expect(preview(.permission, "İzin isteği") == "Onaylıyor musun?")
        #expect(preview(.plan, "Plan onayı", detail: "Giriş\n# **Ödeme** sayfası planı\n## 1. Hazırlık") == "Ödeme sayfası planı")
        #expect(preview(.plan, "Ana sayfa planı", detail: "1. Ölç") == "Ana sayfa planı")
        #expect(preview(.plan, "Plan onayı", detail: "1. Ölç") == "Onaylıyor musun?")
        #expect(preview(.call, "Form gönderilecek") == "Onaylıyor musun?")
    }

    @Test func theFieldAsksForAnAnswerOnlyWhenWordsBelongToAQuestion() {
        let t = store.thread("s")
        #expect(!t.takesWords)
        store.update { $0.apply(.request(request("a", created: start))) }
        #expect(t.takesWords)
        store.update { $0.apply(.request(request("b", created: start))) }
        #expect(!t.takesWords && t.question != nil)
    }

    @Test func aTapIsPreviewedAsTheUsersOwnMessage() {
        let r = request(choices: [Choice(id: "1", label: "Mavi")], created: start)
        store.update { $0.apply(.request(r)); $0.decided(r.decision(.choice(r.choices[0]), now: start + 5)) }
        #expect(row?.preview == ChatPreview(kind: .own(.onPhone), text: "Mavi") && row?.canCall == false)
    }

    @Test func theBadgeCountsChatsWithSomethingNew() {
        store.update { for (id, s) in [("a", "s"), ("b", "s"), ("c", "s2")] { $0.apply(.request(request(id, session: s, created: start))) } }
        say("1", .agent, "a", 1, session: "s3")
        #expect(store.unreadChats == ["s", "s2", "s3"])
        #expect(Set(store.rows.filter(\.isUnread).map(\.id)) == store.unreadChats, "the badge counts what the list shows")
        store.visible = "s"
        #expect(store.unreadChats == ["s2", "s3"], "seen, not answered")
        store.visible = nil
        store.update { $0.markRead("s3"); $0.markUnread("s") }
        #expect(store.unreadChats == ["s", "s2"])
    }

    @Test func thePreviewTellsWhatWentWrongOrIsGoingOn() {
        func write(_ rev: Int64) { store.receive(.activity(SessionActivity(sessionId: "s", phase: .writing, since: .now, rev: rev))) }
        store.receive(.session(SessionInfo(id: "s", name: "Kargo", project: "kargo-bot", isEnabled: true, isOnline: true)))
        say("1", .user, "Dur", 1, delivery: .failed)
        #expect(row?.preview == ChatPreview(kind: .failed, text: "Dur") && row?.canCall == true && row?.word == nil)
        say("2", .agent, "Tamam", 2)
        write(1)
        #expect(row?.preview.kind == .typing)
        store.setDraft("yarım", in: "s")
        write(2)
        store.update { $0.markUnread("s") }
        #expect(row?.preview.kind == .draft)
        func voice(_ text: String, unclear: Bool? = nil) -> ChatPreview {
            ChatPreview(ChatMessage(sessionId: "s", author: .user, text: text, voice: VoiceNote(durationMs: 12_400, levels: [], isUnclear: unclear)))
        }
        #expect(voice("").text == "0:12" && voice("").symbol == "mic" && voice("Tamam").text == "Tamam" && voice("", unclear: true).kind == .failed)
    }

    @Test func aQuoteIsPartOfTheDraft() {
        let t = store.thread("s")
        say("1", .agent, "Form hazır", 1, request: "r")
        say("2", .agent, "Bu arada testler geçti", 2)
        store.update { $0.apply(.request(request(created: start + 1))) }
        #expect(t.takesWords)
        t.reply = Quote(messageId: "2", author: .agent, text: "")
        #expect(!t.takesWords && store.state.drafts["s"]?.quote?.messageId == "2")
        t.reply = Quote(messageId: "1", author: .agent, text: "")
        #expect(t.takesWords)
        store.update { $0.delete("s") }
        #expect(t.reply == nil)
    }

    @Test func readAndUnread() {
        say("1", .agent, "a", 1); say("2", .agent, "b", 2)
        #expect(row?.unread == 2)
        store.update { $0.markRead("s") }
        #expect(row?.isUnread == false)
        store.update { $0.markUnread("s") }
        #expect(row?.isMarkedUnread == true && row?.unread == 0)
        store.visible = "s"
        #expect(row?.isUnread == false)
        say("3", .agent, "c", 3)
        #expect(row?.unread == 0, "it is on the screen")
    }

    @Test func aDeletedChatComesBackOnlyWithSomethingNew() {
        say("1", .agent, "a", 1, request: "r")
        store.update { $0.apply(.request(request(created: start))); $0.add(record("c", at: start + 2)); $0.setDraft("x", in: "s"); $0.delete("s") }
        #expect(store.rows.isEmpty && store.calls.isEmpty && store.unreadChats.isEmpty && store.draft("s").isEmpty)
        // The Mac sends its last messages with every connection.
        say("1", .agent, "a", 1, request: "r")
        #expect(store.rows.isEmpty && store.thread("s").items.isEmpty)
        // It calls about the old question, so the question is back.
        store.update { $0.add(record("c2", at: .now + 1000)) }
        #expect(row?.canCall == true && store.unreadChats == ["s"])
    }

    @Test func anEarlyClockOfTheMacDoesNotUndoDeleting() {
        say("1", .agent, "a", 600_000)
        store.update { $0.delete("s") }
        say("1", .agent, "a", 600_000)
        #expect(store.rows.isEmpty)
        say("2", .agent, "b", 600_001)
        #expect(row != nil)
    }

    /// The Mac dates a question before it sends the pictures.
    @Test func aQuestionOnItsWayWhileTheChatIsDeletedStillArrives() {
        say("1", .agent, "a", 1)
        store.update { $0.delete("s"); $0.delete("s") }
        #expect(store.rows.isEmpty)
        say("1", .agent, "a", 1)
        #expect(store.rows.isEmpty)
        store.update { $0.apply(.request(request(created: start + 2))) }
        say("2", .agent, "b", 2, request: "r")
        #expect(row?.canCall == true && store.unreadChats == ["s"] && store.thread("s").items.map(\.id).dropFirst() == ["2"])
    }

    @Test func draftsAreKeptAndShownAfterLeaving() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
        let store = ChatStore(url: url)
        store.update { $0.add(ChatMessage(id: "1", sessionId: "s", author: .agent, text: "a", createdAt: 1)) }
        store.visible = "s"
        store.setDraft("yarım kal", in: "s")
        #expect(store.rows.first?.preview.kind == .message)
        store.visible = nil
        #expect(store.rows.first?.preview == ChatPreview(kind: .draft, text: "yarım kal"))
        store.flush()
        #expect(ChatStore(url: url).draft("s") == "yarım kal")
        store.setDraft("  ", in: "s")
        #expect(store.draft("s").isEmpty)
    }

    @Test func searchFindsChatsAndEveryMessage() async {
        store.update {
            $0.apply(.session(SessionInfo(id: "a", name: "Kargo", project: "", isEnabled: true, isOnline: true)))
            $0.apply(.session(SessionInfo(id: "b", name: "Bot", project: "kargo-bot", isEnabled: true, isOnline: true)))
        }
        say("1", .agent, "**Kargo** yolda", 1)
        say("2", .user, "KARGO nerede?", 2, session: "b")
        say("3", .system, "kargo notu", 3)
        let found = await store.search(" kargo ")
        #expect(Set(found.chats.map(\.id)) == ["a", "b"] && found.messages.map(\.id) == ["2", "1"])
        #expect(found.messages.last?.text == "Kargo yolda" && found.messages.first?.name == "Bot")
        #expect(await store.search("kargo yol").messages.map(\.id) == ["1"], "across the marks of Markdown")
        let nothing = await store.search(" ")
        #expect(nothing.chats.isEmpty && nothing.messages.isEmpty)
        for i in 0..<60 { say("x\(i)", .agent, "paket", Int64(10 + i)) }
        #expect(await store.search("paket").messages.map(\.id).first == "x59")
        #expect(await store.search("paket").messages.count == ChatStore.maxHits)
    }

    // MARK: Calls

    @Test func missedCallsInARowAreOneLine() {
        let noon = Calendar.current.startOfDay(for: .now).addingTimeInterval(43_200).millis
        store.update {
            $0.apply(.request(request(created: start)))
            for c in [record("1", at: noon), record("2", at: noon + 1), record("2", at: noon + 1), record("3", at: noon + 2, .answered, seconds: 130), record("4", session: "x", at: noon + 3)] { $0.add(c) }
        }
        #expect(store.calls.map(\.id) == ["4", "3", "2"])
        #expect(store.calls.map(\.count) == [1, 1, 2])
        #expect(store.calls.map(\.canCall) == [false, true, true])
        store.update { _ = $0.change("s") { $0.name = "Yeni ad" } }
        #expect(store.calls.map(\.name) == ["Fatura", "Yeni ad", "Yeni ad"])
        store.update { $0.removeCalls(["1", "2"]) }
        #expect(store.calls.map(\.id) == ["4", "3"])
    }

    @Test(arguments: [(CallEnd.Reason.unanswered, false, false, nil as Int?, CallRecord.Result.missed), (.failed, false, false, nil, .missed), (.filtered, false, false, nil, .missed),
                      (.declined, false, false, nil, .dismissed), (.answeredOnMac, false, false, nil, .dismissed), (.finished, true, false, 65, .answered),
                      (.failed, true, false, nil, .answered), (.failed, true, true, nil, .unreachable), (.hungUp, true, true, nil, .dismissed), (.hungUp, true, true, 5, .answered)])
    func howACallIsRemembered(reason: CallEnd.Reason, answered: Bool, outgoing: Bool, seconds: Int?, expected: CallRecord.Result) {
        let ring = CallRing(callId: "c", requestId: "r", sessionId: "s", callerName: "Fatura", hasImages: false, expiresAt: 0)
        let c = CallRecord(CallMachine.Summary(ring: ring, reason: reason, wasAnswered: answered, isOutgoing: outgoing, startedAt: 7, seconds: seconds))
        #expect(c.result == expected && c.at == 7)
    }

    @Test func callTexts() {
        #expect([45, 130, 3600, 3900].map(CallTime.short) == ["45 sn", "2 dk", "1 sa", "1 sa 5 dk"])
        #expect([12, 754, 3661].map(CallTime.clock) == ["0:12", "12:34", "1:01:01"])
        #expect(record("1", at: 0).title == "Cevapsız arama" && record("1", at: 0).detail == "Cevapsız")
        #expect(record("1", at: 0, .answered, seconds: 130).title == "Sesli arama · 2 dk")
        #expect(record("1", at: 0, .answered, seconds: 130).detail == "Gelen · 2 dk")
    }

    @Test func aCallThatShowedSomethingLiveIsAVideoCall() throws {
        let ring = CallRing(callId: "c", requestId: "r", sessionId: "s", callerName: "Fatura", hasImages: false, expiresAt: .now + 30_000)
        for state in [CallLive.State.on, .off] {
            var m = CallMachine()
            _ = m.handle(.ring(ring, mustReport: nil))
            _ = m.handle(.answered)
            _ = m.handle(.live(CallLive(callId: "c", number: 1, state: state, stream: "a")))
            _ = m.handle(.live(CallLive(callId: "c", number: 2, state: .off)))
            guard case .ended(let s) = m.handle(.userEnded).last else { Issue.record("no summary"); return }
            #expect(CallRecord(s).title == (state == .on ? "Görüntülü arama" : "Sesli arama"))
        }
        // The list of an older version knows nothing of it.
        let old = Data(#"{"id":"c","requestId":"r","sessionId":"s","name":"Fatura","at":7,"isOutgoing":false,"result":"answered","seconds":130}"#.utf8)
        #expect(try EraJSON.decode(CallRecord.self, from: old).title == "Sesli arama · 2 dk")
    }

    // MARK: Thread

    @Test func answersAndCallsStandInTheirPlace() throws {
        let r = request(created: start + 1)
        say("1", .agent, "Form hazır", 1, request: "r")
        store.update { $0.apply(.request(r)); $0.add(record("c", at: start + 2)); $0.decided(r.decision(.allow, now: start + 3)) }
        say("2", .agent, "Gönderdim", 9)
        let t = store.thread("s")
        #expect(t.items.map(\.id).dropFirst() == ["1", "call-c", "answer-r", "2"])
        func answer() -> SentAnswer? { t.items.lazy.compactMap { if case .answer(let a) = $0.kind { a } else { nil } }.first }
        #expect(answer()?.text == "İzin ver" && answer()?.delivery == .sending && answer()?.canChange == true)
        let id = try #require(store.state.decisions["r"]?.id)
        store.update { $0.apply(.receipt(DecisionReceipt(decisionId: id, requestId: "r", result: .accepted, message: ""))) }
        #expect(answer()?.delivery == .queued && answer()?.canChange == false)
        var done = r
        done.status = .applied
        store.update { $0.apply(.request(done)) }
        #expect(answer()?.delivery == .delivered)
    }

    @Test func aQuestionTellsHowItEndedOnlyWhenTheTapDidNotCount() {
        func note(_ change: (inout ChatState) -> Void) -> String? {
            let store = ChatStore(url: nil)
            store.update(change)
            return store.thread("s").items.lazy.compactMap { if case .card(let c) = $0.kind { c } else { nil } }.first?.note
        }
        #expect(note { $0.apply(.request(request(status: .resolvedLocally, created: start))) } == nil)
        #expect(note { $0.apply(.request(request(created: start))) } == nil)
        // Something else decided it, and the receipt is still missing.
        #expect(note {
            var r = request(created: start)
            $0.apply(.request(r))
            $0.decided(r.decision(.deny, now: start + 1))
            (r.status, r.outcome) = (.applied, "Onayladın")
            $0.apply(.request(r))
        } == "Onayladın")
        // The tap came too late, so it must not look like the answer.
        #expect(note {
            let r = request(created: start)
            $0.apply(.request(r))
            $0.decided(r.decision(.allow, now: start + 1))
            var gone = r
            gone.status = .cancelled
            $0.apply(.request(gone))
        } == "Artık cevap beklemiyor")
    }

    @Test func twoTicksNeedAReceipt() {
        var r = request(created: start), s = ChatState()
        s.apply(.request(r))
        let d = r.decision(.deny, now: start + 1)
        s.decided(d)
        func delivery(_ status: RequestStatus) -> ChatMessage.Delivery {
            r.status = status
            return SentAnswer(s.decisions["r"]!, for: r, phase: CardPhase(request: r, sent: s.decisions["r"], now: .now)).delivery
        }
        #expect([RequestStatus.open, .decided, .applied].map(delivery) == [.sending, .queued, .queued])
        s.apply(.receipt(DecisionReceipt(decisionId: d.id, requestId: "r", result: .accepted, message: "")))
        #expect([RequestStatus.decided, .applied].map(delivery) == [.queued, .delivered])
    }

    @Test func thePhoneButtonIsAboutTheMostUrgentQuestion() {
        store.update { $0.apply(.request(request("low", risk: .low, created: start))); $0.apply(.request(request("high", risk: .high, created: start + 1))) }
        #expect(store.thread("s").question?.id == "high")
        #expect(store.openRequest(in: "s", preferred: "low")?.id == "low")
        #expect(store.openRequest(in: "s", preferred: "gone")?.id == "high")
        #expect(store.openRequest(in: "other") == nil)
    }

    // MARK: Words

    @Test func theYesButtonSaysWhatItDoes() {
        #expect(request(label: "Evet, gönder", created: 0).yesTitle == "Evet, gönder")
        #expect(request(risk: .high, label: "Evet, gönder", created: 0).yesTitle == "Onayla")
        #expect(request(created: 0).yesTitle == "İzin ver")
        #expect(request(kind: .plan, created: 0).yesTitle == "Onayla")
        #expect(request(kind: .call, created: 0).yesTitle == "Evet")
    }

    @Test func timesAsInAMessenger() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 12)))
        func short(_ days: Int) -> String { When.short(calendar.date(byAdding: .day, value: -days, to: now)!.millis, calendar: calendar, now: now) }
        #expect([0, 1, 2, 6].map(short) == ["12:00", "Dün", "Pazartesi", "Perşembe"])
        #expect(short(7) == "09.12.2026")
    }

    // MARK: Files

    @Test func aFileFromAnOlderVersionStillOpens() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
        let old = """
        {"macName":"Mac","sessions":{},"requests":{},"lastRead":{"s":1},
         "decisions":{"r":{"id":"d","verdict":"allow","sentAt":5}},
         "messages":{"s":[{"id":"m","sessionId":"s","author":"agent","text":"Merhaba","isSpoken":false,"attachments":[],"delivery":"delivered","createdAt":2}]}}
        """
        try Data(old.utf8).write(to: url)
        let store = ChatStore(url: url)
        #expect(store.macName == "Mac" && store.rows.map(\.id) == ["s"] && store.rows[0].unread == 1)
        #expect(store.state.decisions["r"]?.verdict == .allow && store.calls.isEmpty)
    }
}
