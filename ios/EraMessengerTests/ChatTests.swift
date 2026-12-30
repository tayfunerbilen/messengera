import CryptoKit
import EraCore
import Foundation
import Testing
import UserNotifications
@testable import EraMessenger

private func request(_ id: String = "r", session: String = "s", name: String = "Fatura", risk: Risk = .medium, kind: RequestKind = .permission,
                     status: RequestStatus = .open, created: Millis = 1000, expires: Millis = 100_000) -> EraRequest {
    EraRequest(id: id, sessionId: session, sessionName: name, kind: kind, status: status, risk: risk, title: "t", summary: "s", prompt: "p",
               detail: "rm -rf build", createdAt: created, expiresAt: expires)
}

@Suite struct ChatStateTests {
    @Test func messagesAreReplacedByIdAndSorted() {
        var s = ChatState()
        s.apply(.chat(ChatMessage(id: "b", sessionId: "s", author: .agent, text: "2", createdAt: 20)))
        s.apply(.chat(ChatMessage(id: "a", sessionId: "s", author: .user, text: "1", delivery: .sending, createdAt: 10)))
        s.apply(.chat(ChatMessage(id: "a", sessionId: "s", author: .user, text: "1", delivery: .delivered, createdAt: 10)))
        #expect(s.messages["s"]?.map(\.id) == ["a", "b"])
        #expect(s.messages["s"]?[0].delivery == .delivered)
    }

    @Test func snapshotClosesWhatTheMacNoLongerKnowsAndKeepsUnsentText() {
        var s = ChatState()
        s.apply(.request(request("old", expires: 50)))
        s.apply(.request(request("gone")))
        s.add(ChatMessage(id: "mine", sessionId: "s", author: .user, text: "x", delivery: .sending, createdAt: 5))
        s.apply(.snapshot(Snapshot(macName: "Mac", sessions: [], requests: [request("new")], messages: [])), now: 100)
        #expect(s.requests["old"]?.status == .expired)
        #expect(s.requests["gone"]?.status == .cancelled)
        #expect(s.requests["new"]?.status == .open)
        #expect(s.messages["s"]?.first?.delivery == .sending)
    }

    @Test func unreadCountsWhatTheUserDidNotWrite() {
        var s = ChatState()
        for (i, a) in [ChatMessage.Author.agent, .user, .system, .agent].enumerated() {
            s.apply(.chat(ChatMessage(id: "\(i)", sessionId: "s", author: a, text: "", createdAt: Millis(i + 1))))
        }
        #expect(s.unread("s") == 2 && s.firstUnread("s") == "2", "the user has answered the first one; the line may be a usage limit")
        s.markRead("s")
        #expect(s.unread("s") == 0)
        s.apply(.chat(ChatMessage(id: "declined", sessionId: "s", author: .system, text: "", requestId: "r", createdAt: 9)))
        #expect(s.unread("s") == 0 && s.firstUnread("s") == nil, "it belongs to the question")
    }

    /// The clock of the phone is 30 minutes ahead, and the Mac allows 10.
    @Test func aWrongClockHidesNoReply() {
        var s = ChatState()
        let minute: Millis = 60_000
        var mine = ChatMessage(id: "m", sessionId: "s", author: .user, text: "", delivery: .sending, createdAt: 30 * minute)
        s.add(mine)
        s.markRead("s")
        mine.createdAt = 10 * minute
        s.apply(.chat(mine))
        #expect(s.lastRead["s"] == 10 * minute)
        s.apply(.chat(ChatMessage(id: "reply", sessionId: "s", author: .agent, text: "", createdAt: 10 * minute + 1)))
        #expect(s.unread("s") == 1)
    }

    /// The clock of the phone is behind that of the Mac.
    @MainActor @Test func aTappedAnswerStandsBelowItsQuestion() {
        for hasMessage in [true, false] {
            let store = ChatStore(url: nil), asked = Millis.now + 120_000, r = request(created: asked, expires: asked + 60_000)
            store.update {
                $0.apply(.request(r))
                if hasMessage { $0.apply(.chat(ChatMessage(id: "q", sessionId: "s", author: .agent, text: "Göndereyim mi?", requestId: "r", createdAt: asked))) }
                $0.decided(r.decision(.allow))
            }
            #expect(store.thread("s").items.map(\.id).suffix(2) == [hasMessage ? "q" : "request-r", "answer-r"])
            #expect(store.rows.first?.preview.kind == .own(.sending))
        }
    }

    @Test func anAnswerReadsWhatStandsAboveIt() {
        var s = ChatState()
        func say(_ id: String, _ author: ChatMessage.Author, _ at: Millis) { s.apply(.chat(ChatMessage(id: id, sessionId: "s", author: author, text: "", createdAt: at))) }
        say("1", .agent, 1000)
        say("2", .agent, 5000)
        s.apply(.request(request()))
        s.markUnread("s")
        // The clock of the phone may be behind.
        s.decided(request().decision(.allow, now: 2000))
        #expect(s.unread("s") == 0 && s.markedUnread.isEmpty)
        say("3", .agent, 6000)
        #expect(s.unread("s") == 1)
        say("4", .user, 7000)
        #expect(s.unread("s") == 0, "answered in a call")
        s.add(ChatMessage(id: "5", sessionId: "s", author: .user, text: "", delivery: .sending, createdAt: 9000))
        say("6", .agent, 8000)
        say("5", .user, 9000)
        #expect(s.unread("s") == 1, "a new tick reads nothing")
    }

    @Test func waitingIsSortedByRiskThenAge() {
        var s = ChatState()
        for r in [request("a", risk: .low, created: 1), request("b", risk: .high, created: 9), request("c", risk: .high, created: 5),
                  request("d", status: .applied), request("e", expires: 10)] { s.apply(.request(r)) }
        #expect(s.waiting(now: 50).map(\.id) == ["c", "b", "a"])
    }

    @Test func stateSurvivesARestart() throws {
        var s = ChatState()
        s.apply(.request(request()))
        s.decided(request().decision(.deny))
        #expect(try EraJSON.decode(ChatState.self, from: EraJSON.encode(s)) == s)
    }

    // MARK: Cards

    @Test func aTapIsNotShownAsDoneUntilTheMacConfirms() {
        var s = ChatState()
        let r = request()
        s.apply(.request(r))
        func phase() -> CardPhase { CardPhase(request: s.requests["r"]!, sent: s.decisions["r"], now: 2000) }
        #expect(phase() == .open(notice: nil))
        let d = r.decision(.allow, now: 1500)
        s.decided(d)
        #expect(phase() == .sent(.allow, at: 1500))

        // A receipt for another decision changes nothing.
        s.apply(.receipt(DecisionReceipt(decisionId: "other", requestId: "r", result: .accepted, message: "")))
        #expect(phase() == .sent(.allow, at: 1500))

        var refused = s
        refused.apply(.receipt(DecisionReceipt(decisionId: d.id, requestId: "r", result: .rejected, message: "İmza geçersiz")))
        #expect(CardPhase(request: refused.requests["r"]!, sent: refused.decisions["r"], now: 2000) == .open(notice: "İmza geçersiz"))

        s.apply(.receipt(DecisionReceipt(decisionId: d.id, requestId: "r", result: .accepted, message: "Tamam")))
        guard case .closed(let c) = phase() else { Issue.record("still open"); return }
        #expect(c.text == "Onayladın")
        var done = r
        done.status = .applied
        s.apply(.request(done))
        guard case .closed(let f) = phase() else { Issue.record("still open"); return }
        #expect(f.text == "Onayladın")
    }

    @Test func anUnconfirmedAnswerCountsUntilANewOneReplacesIt() {
        var s = ChatState()
        let r = request()
        s.apply(.request(r))
        func phase() -> CardPhase { CardPhase(request: s.requests["r"]!, sent: s.decisions["r"], now: 2000) }
        let allow = r.decision(.allow, now: 1500)
        s.decided(allow)
        s.changeDecision(on: "r")
        guard case .open(let notice?) = phase() else { Issue.record("\(phase())"); return }
        #expect(notice == "Önceki cevabın henüz ulaşmadı.")
        #expect(s.waiting(now: 2000).map(\.id) == ["r"])

        // The first answer arrived after all.
        var late = s
        late.apply(.receipt(DecisionReceipt(decisionId: allow.id, requestId: "r", result: .accepted, message: "")))
        #expect(!CardPhase(request: r, sent: late.decisions["r"], now: 2000).isActionable)

        let deny = r.decision(.deny, now: 1900)
        s.decided(deny)
        #expect(phase() == .sent(.deny, at: 1900))
    }

    @Test func aMessageBelongsToTheOnlyWaitingRequest() {
        var s = ChatState()
        #expect(s.requestInQuestion("s", now: 2000) == nil)
        let r = request("a")
        for x in [r, request("elsewhere", session: "s2"), request("old", expires: 1500), request("done", status: .applied)] { s.apply(.request(x)) }
        #expect(s.requestInQuestion("s", now: 2000) == "a")
        var answered = s
        answered.decided(r.decision(.allow))
        #expect(answered.requestInQuestion("s", now: 2000) == nil)
        s.apply(.request(request("b", created: 1200)))
        #expect(s.requestInQuestion("s", now: 2000) == nil, "with two open requests nobody knows which one is meant")
        s.delete("s")
        #expect(s.requestInQuestion("s", now: 2000) == nil)
        s.apply(.request(request("c", created: 1300)))
        #expect(s.requestInQuestion("s", now: 2000) == "c", "those of a deleted chat are not on the screen")
    }

    /// Whoever quotes says which message is meant.
    @Test func aQuoteDecidesWhatIsAnswered() {
        var s = ChatState()
        for id in ["a", "b"] { s.apply(.request(request(id))); s.apply(.chat(ChatMessage(id: "m-\(id)", sessionId: "s", author: .agent, text: "?", requestId: id, createdAt: 1000))) }
        s.apply(.chat(ChatMessage(id: "other", sessionId: "s", author: .agent, text: "Bitti", createdAt: 900)))
        s.apply(.chat(ChatMessage(id: "mine", sessionId: "s", author: .user, text: "Dur", requestId: "a", createdAt: 1100)))
        func meant(_ message: String?) -> String? { s.requestInQuestion("s", quote: message.map { Quote(messageId: $0, author: .agent, text: "") }, now: 2000) }
        #expect(meant(nil) == nil && meant("m-a") == "a" && meant("m-b") == "b")
        s.apply(.request(request("b", status: .applied)))
        #expect(meant(nil) == "a" && meant("m-a") == "a")
        #expect([meant("other"), meant("mine"), meant("m-b"), meant("gone")] == [nil, nil, nil, nil])
    }

    @Test func draftsOfAnOlderVersionStillOpen() throws {
        let old = try EraJSON.decode(ChatState.self, from: Data(#"{"drafts":{"s":"yarım kal"}}"#.utf8))
        #expect(old.drafts == ["s": Draft(text: "yarım kal")])
        var new = old
        new.setQuote(Quote(messageId: "m", author: .agent, text: "Bitti"), in: "s")
        new.setDraft(" ", in: "s")
        #expect(new.drafts["s"]?.text == "" && new.drafts["s"]?.quote?.messageId == "m")
        #expect(try EraJSON.decode(ChatState.self, from: EraJSON.encode(new)) == new)
        new.setQuote(nil, in: "s")
        #expect(new.drafts.isEmpty)
    }

    @Test func expiredCardHasNoButtonsEvenIfTheMacIsSilent() {
        #expect(!CardPhase(request: request(expires: 10), sent: nil, now: 10).isActionable)
        for st in [RequestStatus.decided, .applied, .resolvedLocally, .expired, .cancelled] {
            #expect(!CardPhase(request: request(status: st), sent: nil, now: 2000).isActionable)
        }
    }

    // MARK: Decisions

    @Test func highRiskApprovalNeedsFaceIDButRefusalDoesNot() {
        let high = request(risk: .high), c = Choice(id: "1", label: "A")
        #expect(high.decision(.allow).channel == .biometric)
        #expect(high.decision(.choice(c)).channel == .biometric)
        #expect(high.decision(.form(["q": ["a"]])).channel == .biometric)
        #expect(high.decision(.deny).channel == .tap)
        #expect(high.decision(.text("dur")).channel == .tap)
        #expect(request(risk: .medium).decision(.allow).channel == .tap)
    }

    @Test func decisionCarriesTheAnswer() {
        let r = request()
        #expect(r.decision(.choice(Choice(id: "7", label: "A"))).choiceId == "7")
        #expect(r.decision(.form(["q": ["a"]])).answers == ["q": ["a"]])
        #expect(r.decision(.text("önce test et")).text == "önce test et")
        #expect(r.decision(.text("x")).verdict == .instruct)
        #expect(r.decision(.allow).actionHash == r.actionHash)
    }

    @Test func aStoppedSessionTakesWordsOnly() {
        #expect(!request(kind: .stopped).takesYesNo && request(kind: .permission).takesYesNo && request(kind: .call).takesYesNo)
    }

    @Test func formNeedsEveryAnswer() {
        let one = Question(id: "1?", choices: [Choice(id: "a", label: "A"), Choice(id: "b", label: "B")])
        let many = Question(id: "2?", choices: [Choice(id: "c", label: "C"), Choice(id: "d", label: "D")], allowsMultiple: true)
        var d = QuestionDraft([one, many])
        d.toggle("A", in: one); d.toggle("B", in: one)
        #expect(d.answers == nil)
        d.toggle("D", in: many); d.toggle("C", in: many)
        #expect(d.answers == ["1?": ["B"], "2?": ["C", "D"]])
        d.toggle("B", in: one)
        #expect(d.answers == nil)
        d.toggle("A", in: one)
        #expect(d.answers?["1?"] == ["A"])
    }

    // MARK: Thread

    @Test func cardSitsUnderItsFirstMessageAndLooseCardsKeepTheirPlace() {
        let ms = [ChatMessage(id: "1", sessionId: "s", author: .agent, text: "", requestId: "r", createdAt: 1000),
                  ChatMessage(id: "2", sessionId: "s", author: .agent, text: "", requestId: "r", createdAt: 3000)]
        let cards = [request("r"), request("x", created: 2000)].map { RequestCardModel(request: $0, phase: .open(notice: nil)) }
        let items = ThreadItem.build(ms, cards: cards)
        #expect(items.map(\.id).dropFirst() == ["1", "request-x", "2"])
        guard case .message(_, let c) = items[1].kind, case .message(_, let none) = items[3].kind else { Issue.record("order"); return }
        #expect(c?.id == "r" && none == nil)
    }
}

@Suite(.serialized) struct SecurityTests {
    let pairing = Pairing(config: RelayConfig(relay: "https://r.example", room: "oda", token: "t", rootKey: SecureChannel.newRootKey().base64url), macName: "Mac")

    @Test func pushesAreOpenedWithTheirOwnKind() throws {
        let mac = try pairing.config.channel(role: .mac)
        let ring = CallRing(callId: "c", requestId: "r", sessionId: "s", callerName: "Fatura", hasImages: true, expiresAt: 5)
        let alert = AlertContent(title: "Fatura", body: "Yedek tamam", sessionId: "s")
        let voip = ["aps": [:] as [String: String], "era": try mac.sealPush(ring, kind: "voip")] as [AnyHashable: Any]
        #expect(PushPayload.ring(voip, pairing: pairing) == ring)
        #expect(PushPayload.alert(voip, pairing: pairing) == nil)
        #expect(PushPayload.alert(["era": try mac.sealPush(alert, kind: "alert")], pairing: pairing) == alert)
        #expect(PushPayload.ring(voip, pairing: nil) == nil)
        #expect(PushPayload.ring(["era": "bozuk"], pairing: pairing) == nil)
    }

    @Test func pastedCodeSurvivesLineBreaks() throws {
        let p = PairingCode(relay: "https://r.example", room: "r", code: "c", key: pairing.config.rootKey, macName: "Deniz'in Mac'i")
        var s = try p.url.absoluteString
        s.insert(contentsOf: "\n  ", at: s.index(s.startIndex, offsetBy: 40))
        #expect(PairingCode(pasted: " \(s)\n") == p)
        #expect(PairingCode(pasted: "https://example.com") == nil)
        #expect(PairingCode(pasted: try p.url.absoluteString.replacing("era://", with: "messengera://")) == p)
    }

    @Test func tapSignatureVerifies() async throws {
        let keys = try DeviceKeys.create()
        let d = try await keys.sign(request().decision(.deny), reason: "")
        #expect(d.isSigned(by: keys.tapKey))
        #expect(!d.isSigned(by: keys.biometricKey))
        #expect(try EraJSON.decode(DeviceKeys.self, from: EraJSON.encode(keys)) == keys)
    }

    @Test func keychainKeepsAndDeletes() throws {
        let name = "test-\(UUID())"
        try Keychain.set(Data("a".utf8), for: name)
        try Keychain.set(Data("b".utf8), for: name)
        #expect(Keychain.get(name) == Data("b".utf8))
        Keychain.delete(name)
        #expect(Keychain.get(name) == nil)
    }

    @Test func pushServerFollowsTheProfile() {
        func profile(_ e: String) -> Data {
            Data([0x30, 0x82, 0xFF]) + Data("<plist version=\"1.0\"><dict><key>Entitlements</key><dict><key>aps-environment</key><string>\(e)</string></dict></dict></plist>".utf8) + Data([0, 1])
        }
        #expect(PushEnvironment.parse(profile: profile("development")) == .sandbox)
        #expect(PushEnvironment.parse(profile: profile("production")) == .production)
        #expect(PushEnvironment.parse(profile: Data()) == .production)
    }

    @Test func imagesAreCachedAndIdsCannotEscapeTheFolder() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let calls = Counter()
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
        let store = ImageStore(folder: folder) { _ in await calls.add(); return png }
        let id = UUID().uuidString.lowercased()
        _ = try await store.image(id, maxPixels: 10)
        _ = try await store.image(id, maxPixels: 10)
        #expect(await calls.value == 1)
        await #expect(throws: ImageStore.Failure.unreadable) { try await store.image("../../x", maxPixels: 10) }
        let gone = ImageStore(folder: folder) { _ in throw RelayError.http(404) }
        await #expect(throws: ImageStore.Failure.gone) { try await gone.image(UUID().uuidString, maxPixels: 10) }
    }
    actor Counter { var value = 0; func add() { value += 1 } }

    @Test func voiceFallsBackToTheBest() {
        let v = [VoiceOption(id: "a", name: "Cem", quality: .enhanced), VoiceOption(id: "b", name: "Yelda", quality: .standard)]
        #expect(Voices.selected(from: v, id: "b")?.id == "b")
        #expect(Voices.selected(from: v, id: "silindi")?.id == "a")
        #expect(Initials.of("ızgara işleri") == "Iİ")
        #expect(Initials.of("era-messenger relay") == "EM")
    }
}
