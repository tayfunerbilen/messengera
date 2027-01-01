import EraCore
import Foundation
import Testing
@testable import Messengera

private let now: Millis = 1_800_000_000_000
private let minute: Millis = 60_000

private func session(online: Bool = true, enabled: Bool = true, _ absence: SessionAbsence.Reason? = nil, working: Bool? = nil, activity: SessionActivity? = nil) -> SessionInfo {
    SessionInfo(id: "s", name: "Kargo", project: "", isEnabled: enabled, isOnline: online, isWorking: working, lastActivityAt: 1, absence: absence.map { SessionAbsence(reason: $0, since: 1) }, activity: activity)
}
private func activity(_ phase: SessionActivity.Phase, _ text: String? = nil, _ cause: SessionActivity.Cause? = nil, until: Millis? = nil, for lasts: Millis = 0, at: Millis = now, rev: Int64 = 1, id: String = "s") -> SessionActivity {
    SessionActivity(sessionId: id, phase: phase, text: text, cause: cause, until: until, since: at - lasts, at: at, rev: rev)
}
private func status(_ s: SessionInfo? = session(), _ a: SessionActivity? = nil, _ problem: ConnectionProblem? = nil) -> ChatStatus {
    var store = ActivityStore()
    if let a { store.apply(.activity(a), now: now) }
    return ChatStatus(problem: problem, session: s, live: store.current("s", now: now))
}
/// Half past ten in the morning of the day after.
private let limitEnd = Millis(Calendar.current.date(bySettingHour: 23, minute: 59, second: 0, of: now.date)!.timeIntervalSince1970 * 1000)

@Suite struct TasksBesideTheChatTests {
    private func told(_ phase: SessionActivity.Phase, _ session: SessionInfo = session()) -> [String] {
        var a = activity(phase)
        a.tasks = [SessionTask(id: "b1", kind: .run, text: "Video oluşturur", since: now)]
        return status(session, a).tasks.map(\.text)
    }

    @Test func standThereForAsLongAsTheyGoOn() {
        #expect(told(.background) == ["Video oluşturur"] && told(.working) == ["Video oluşturur"] && told(.waitingForYou) == ["Video oluşturur"])
        #expect(told(.idle).isEmpty && told(.background, session(online: false, .closed)).isEmpty)
        #expect(status(session(), activity(.background)).tasks.isEmpty)
    }

    @Test func openLikeAStepButAreNone() {
        #expect(ActivityStep(SessionTask(id: "b1", kind: .run, text: "x")).isTask)
        #expect(!ActivityStep(id: 1, kind: .run, text: "x", isDone: false, toolUse: "toolu_1").isTask && !ActivityStep(id: 1, kind: .run, text: "x", isDone: false).isTask)
    }

    @Test func whatIsOverIsToldInMinutes() {
        let start = Date(timeIntervalSince1970: 0)
        #expect(StepsView.time(from: start, to: start + 754, isExact: false) == "12 dk" && StepsView.time(from: start, to: start + 754) == "12 dk 34 sn")
        #expect(StepsView.time(from: start, to: start + 34, isExact: false) == "34 sn")
    }

    @Test func anOlderMacSendsNoList() throws {
        let old = try JSONDecoder().decode(StepDetail.self, from: Data(#"{"sessionId":"s","toolUse":"b1","parts":[{"title":"x","text":"y","language":"text"}],"isRunning":true}"#.utf8))
        #expect(old.state == nil && old.parts[0].rows == nil)
        let new = try JSONDecoder().decode(StepDetail.Row.self, from: Data(#"{"text":"x","state":"dreaming"}"#.utf8))
        #expect(new.state == .stopped)
    }

    @Test func aKindOfTomorrowIsReadToo() throws {
        let t = try JSONDecoder().decode(SessionTask.self, from: Data(#"{"id":"x1","kind":"dream","text":"x"}"#.utf8))
        #expect(t.kind == .other && t.since == nil)
    }
}

/// SPEC 3.1 and 3.2, row by row.
@Suite struct ChatStatusTests {
    struct Row: Sendable, CustomTestStringConvertible {
        var name: String
        var status: ChatStatus
        var header: String
        var list: String?
        var line: String?
        /// Why a message waits.
        var waits: String?
        var hurries = false
        var bar: String?
        var testDescription: String { name }
    }
    static let next = "Bu adım bitince okuyacak."
    static let rows = [
        Row(name: "refused", status: status(session(), activity(.writing), .refused), header: "bağlı değil", bar: "Mac'in bu iPhone'u artık tanımıyor."),
        Row(name: "no network", status: status(session(), activity(.writing), .noNetwork), header: "internet yok"),
        Row(name: "connecting", status: status(session(), activity(.working, "Düşünüyor"), .connecting), header: "bağlanıyor…"),
        Row(name: "Mac offline", status: status(session(), activity(.working, "Düşünüyor"), .macOffline), header: "Mac çevrimdışı", waits: "Mac'in açılınca iletilecek."),
        Row(name: "off", status: status(session(online: false, enabled: false, .off)), header: "kapalı", bar: "Bu sohbetin telefon bağlantısı kapalı. Açmak için Mac'te bu sohbete /callme on yaz."),
        Row(name: "closed", status: status(session(online: false, .closed)), header: "Mac'te kapalı", waits: "Mac'te bu sohbet açılınca okuyacak."),
        Row(name: "gone", status: status(nil), header: "Mac'te kapalı", waits: "Mac'te bu sohbet açılınca okuyacak."),
        Row(name: "silent", status: status(session(online: false, .silent)), header: "yanıt vermiyor", list: "yanıt vermiyor", line: "Mac'inde bu sohbet yanıt vermiyor. Mac'ine bakman gerekebilir."),
        Row(name: "older Mac, away", status: status(session(online: false)), header: "çevrimdışı", waits: "Mac'te bu sohbet açılınca okuyacak."),
        Row(name: "writing", status: status(session(), activity(.writing)), header: "yazıyor…", list: "yazıyor…", waits: next, hurries: true),
        Row(name: "working", status: status(session(), activity(.working, "Şu an: Testler", for: 59_000)), header: "çalışıyor", line: "Şu an: Testler", waits: next, hurries: true),
        Row(name: "working for minutes", status: status(session(), activity(.working, "Şu an: Testler", for: 4 * minute)), header: "çalışıyor", line: "Şu an: Testler · 4 dk", waits: next, hurries: true),
        Row(name: "working for an hour", status: status(session(), activity(.working, "Düşünüyor", for: 65 * minute)), header: "çalışıyor", line: "Düşünüyor · 1 sa 5 dk", waits: next, hurries: true),
        Row(name: "working, nobody knows at what", status: status(session(), activity(.working)), header: "çalışıyor"),
        Row(name: "model", status: status(session(), activity(.waitingForModel)), header: "çalışıyor", line: "Claude'un cevabı bekleniyor", waits: next, hurries: true),
        Row(name: "model, late", status: status(session(), activity(.waitingForModel, for: 3 * minute)), header: "çalışıyor", line: "Claude'dan cevap gelmiyor · 3 dk", waits: next, hurries: true),
        Row(name: "compacting", status: status(session(), activity(.compacting)), header: "çalışıyor", line: "Uzun sohbeti özetliyor", waits: "Özet bitince okuyacak."),
        Row(name: "waiting for the user", status: status(session(), activity(.waitingForYou)), header: "cevabını bekliyor"),
        Row(name: "permission window", status: status(session(), activity(.waitingAtMac, nil, .permission)), header: "Mac'te izin bekliyor", list: "Mac'te izin bekliyor", line: "Mac'inde bir izin penceresi açık. Onaylanana kadar bekliyor.", waits: "Mac'teki pencere kapanınca okuyacak."),
        Row(name: "other window", status: status(session(), activity(.waitingAtMac, nil, .window)), header: "Mac'te seni bekliyor", list: "Mac'te seni bekliyor", line: "Mac'inde bir pencere cevabını bekliyor.", waits: "Mac'teki pencere kapanınca okuyacak."),
        Row(name: "limit", status: status(session(), activity(.limited, until: limitEnd)), header: "sınır doldu", list: "sınır doldu", line: "Kullanım sınırı 23.59'da açılacak.", waits: "Mesajını o zaman okuyacak."),
        Row(name: "limit without a time", status: status(session(), activity(.limited)), header: "sınır doldu", list: "sınır doldu", line: "Kullanım sınırı doldu."),
        Row(name: "stopped", status: status(session(), activity(.stopped)), header: "çevrimiçi", waits: "Claude'u Mac'te durdurdun. Mac'te bir şey yazınca okuyacak."),
        Row(name: "background", status: status(session(), activity(.background)), header: "arka planda çalışıyor", waits: "Claude'a iletiliyor."),
        Row(name: "idle", status: status(), header: "çevrimiçi", waits: "Claude'a iletiliyor."),
    ]

    @Test(arguments: rows) func theChatSays(row: Row) {
        #expect(row.status.header == row.header)
        #expect(row.status.listWord == row.list)
        #expect(row.status.line(now: now) == row.line)
        #expect(row.status.bar == row.bar && row.status.canSend == (row.bar == nil))
        let queued = ChatMessage(sessionId: "s", author: .user, text: "Dur", delivery: .queued, createdAt: now)
        #expect(WaitingLine.text(for: queued, row.status) == row.waits)
        #expect(WaitingLine.canHurry(queued, row.status) == row.hurries)
    }

    /// The whole chat through its store: the texts of the table reach the screen, and the dots only while something is written.
    @MainActor @Test(arguments: rows) func theTableReachesTheScreen(row: Row) {
        var foot = ChatFoot()
        let queued = ChatMessage(id: "q", sessionId: "s", author: .user, text: "Dur", delivery: .queued, createdAt: now - 30_000)
        _ = foot.follow(row.status, [queued], heardAt: now, now: now)
        #expect(foot.showsDots == (row.status.kind == .writing) && foot.line == row.line && foot.waiting == nil, "a message that is read at once needs no words")
        _ = foot.follow(row.status, [queued], heardAt: now, now: now + 2_000)
        #expect(foot.waiting?.text == row.waits)
    }

    @Test func aFileOnItsWayComesFirst() {
        func m(_ stage: ChatMessage.Stage?, voice: Bool = false, _ delivery: ChatMessage.Delivery = .queued) -> ChatMessage {
            ChatMessage(sessionId: "s", author: .user, text: "", attachments: [Attachment(id: "a", number: 1, name: "a", mime: voice ? VoiceNote.mime : "image/jpeg", size: 1)], delivery: delivery, voice: voice ? VoiceNote(durationMs: 1, levels: []) : nil, stage: stage)
        }
        for s in [status(session(), activity(.working, "Düşünüyor")), status(session(), activity(.waitingForYou)), status(session(online: false, .closed)), status()] {
            #expect(WaitingLine.text(for: m(.file), s) == "Fotoğraf Mac'e aktarılıyor.")
            #expect(WaitingLine.text(for: m(nil, .sending), s) == "Fotoğraf Mac'e aktarılıyor.")
            #expect(WaitingLine.text(for: m(.file, voice: true), s) == "Sesli mesajın Mac'e aktarılıyor.")
            #expect(WaitingLine.text(for: m(.transcribing, voice: true), s) == "Sesin yazıya dökülüyor.")
            #expect(!WaitingLine.canHurry(m(.file), s))
        }
        #expect(WaitingLine.text(for: m(.file), status(session(), nil, .macOffline)) == "Mac'in açılınca iletilecek.")
        #expect(WaitingLine.text(for: m(.file), status(session(), nil, .connecting)) == nil)
    }

    @Test func turkishEndingsFollowTheNumberThatIsSaidLast() {
        let day = Calendar.current.startOfDay(for: now.date)
        func at(_ h: Int, _ m: Int, days: Int = 0) -> Millis { Millis(Calendar.current.date(byAdding: .minute, value: days * 1440 + h * 60 + m, to: day)!.timeIntervalSince1970 * 1000) }
        func words(_ t: Millis) -> String { When.moment(t, now: at(8, 0)) }
        #expect([at(15, 0), at(9, 0), at(10, 0), at(20, 0), at(13, 30), at(12, 40), at(12, 50), at(0, 0), at(16, 6)].map(words)
                == ["15.00'te", "09.00'da", "10.00'da", "20.00'de", "13.30'da", "12.40'ta", "12.50'de", "00.00'da", "16.06'da"])
        let weekday = at(9, 0, days: 2).date.formatted(Date.FormatStyle(locale: Locale(identifier: "tr_TR")).weekday(.wide))
        #expect(words(at(9, 0, days: 2)) == "\(weekday) 09.00'da")
        #expect(words(at(9, 0, days: 7)).hasSuffix(" 09.00'da") && words(at(9, 0, days: 7)).first?.isNumber == true, "the day of the week could mean today")
    }
}

@Suite struct ActivityStoreTests {
    @Test func aStateEndsWithoutNews() {
        var s = ActivityStore()
        s.apply(.activity(activity(.writing, rev: 1)), now: now)
        #expect(s.nextEnd(after: now) == now + 45_000)
        #expect(s.current("s", now: now + 44_999)?.phase == .writing && s.current("s", now: now + 45_000) == nil)
        s.apply(.activity(activity(.working, "Düşünüyor", rev: 2)), now: now)
        #expect(s.current("s", now: now + 149_999) != nil && s.current("s", now: now + 150_000) == nil)
        s.apply(.activity(activity(.limited, until: now + 9_000, rev: 3)), now: now)
        #expect(s.current("s", now: now + 9_000) == nil, "the limit is over")
    }

    @Test func onlyWhatIsNewerCounts() {
        var s = ActivityStore()
        s.apply(.activity(activity(.idle, rev: 9)), now: now)
        s.apply(.activity(activity(.writing, rev: 8)), now: now)
        #expect(s.current("s", now: now) == nil)
        // The Mac was set up anew and counts from the beginning.
        s.apply(.snapshot(Snapshot(macName: "Mac", sessions: [session(activity: activity(.writing, rev: 2))], requests: [], messages: [])), now: now)
        #expect(s.current("s", now: now)?.phase == .writing)
        s.apply(.snapshot(Snapshot(macName: "Mac", sessions: [session()], requests: [], messages: [])), now: now)
        #expect(s.current("s", now: now) == nil)
    }

    @Test func theClockOfTheMacMayBeWrong() {
        var s = ActivityStore()
        s.apply(.activity(activity(.working, "Düşünüyor", for: 4 * minute, at: now - 600 * minute)), now: now)
        #expect(s.current("s", now: now)?.since == now - 4 * minute)
        s.apply(.activity(activity(.working, "Düşünüyor", for: -minute, rev: 2)), now: now)
        #expect(s.current("s", now: now)?.since == now, "nothing begins in the future")
    }

    @Test func anOlderMacOnlySaysThatItWorks() {
        var s = ActivityStore()
        s.apply(.session(session(working: true)), now: now)
        let old = ChatStatus(problem: nil, session: session(), live: s.current("s", now: now + 900 * minute))
        #expect(old.header == "çalışıyor" && old.listWord == nil && old.isWorking && old.word == nil && old.line(now: now) == nil && old.kind != .writing)
        s.apply(.session(session(working: false)), now: now)
        #expect(s.current("s", now: now) == nil)
        // A newer one says it for older phones too.
        s.apply(.activity(activity(.idle)), now: now)
        s.apply(.session(session(working: true)), now: now)
        #expect(s.current("s", now: now) == nil)
    }
}

/// When the dots, the line and the waiting row come and go.
@Suite struct ChatFootTests {
    let writing = status(session(), activity(.writing)), idle = status()
    func working(_ text: String) -> ChatStatus { status(session(), activity(.working, text)) }
    func bubble(_ id: String) -> ChatMessage { ChatMessage(id: id, sessionId: "s", author: .agent, text: "Tamam", createdAt: 1) }
    func mine(_ id: String, _ delivery: ChatMessage.Delivery, at: Millis = now) -> ChatMessage { ChatMessage(id: id, sessionId: "s", author: .user, text: "Dur", delivery: delivery, createdAt: at) }

    @Test func theDotsComeAtOnceAndStayASecond() {
        var f = ChatFoot()
        _ = f.follow(idle, [bubble("1")], heardAt: nil, now: now)
        _ = f.follow(writing, [bubble("1")], heardAt: now, now: now)
        #expect(f.showsDots)
        #expect(f.follow(idle, [bubble("1")], heardAt: nil, now: now + 200) == now + 1_000 && f.showsDots)
        _ = f.follow(idle, [bubble("1")], heardAt: nil, now: now + 1_000)
        #expect(!f.showsDots)
        // Without the Mac nobody knows whether anything is written.
        _ = f.follow(writing, [bubble("1")], heardAt: now, now: now + 5_000)
        _ = f.follow(status(session(), activity(.writing), .macOffline), [bubble("1")], heardAt: now, now: now + 5_001)
        #expect(!f.showsDots)
    }

    @Test func aBubbleTakesTheirPlace() {
        var f = ChatFoot()
        _ = f.follow(idle, [bubble("1")], heardAt: nil, now: now)
        _ = f.follow(writing, [bubble("1")], heardAt: now, now: now)
        // The last bubble: the Mac says a moment later that nothing more comes.
        #expect(f.follow(writing, [bubble("1"), bubble("2")], heardAt: now, now: now + 5_000) == now + 5_400 && !f.showsDots)
        _ = f.follow(idle, [bubble("1"), bubble("2")], heardAt: nil, now: now + 5_100)
        #expect(!f.showsDots)
        // More is being written.
        _ = f.follow(writing, [bubble("1"), bubble("2")], heardAt: now, now: now + 6_000)
        _ = f.follow(writing, [bubble("1"), bubble("2"), bubble("3")], heardAt: now, now: now + 9_000)
        #expect(!f.showsDots)
        _ = f.follow(writing, [bubble("1"), bubble("2"), bubble("3")], heardAt: now, now: now + 9_400)
        #expect(f.showsDots)
        // What the user writes meanwhile does not interrupt it.
        _ = f.follow(writing, [bubble("3"), mine("4", .sending)], heardAt: now, now: now + 9_500)
        #expect(f.showsDots)
    }

    @Test func aLineCanBeRead() {
        var f = ChatFoot()
        _ = f.follow(working("Düşünüyor"), [], heardAt: now, now: now)
        #expect(f.line == "Düşünüyor")
        #expect(f.follow(working("Dosyalara bakıyor"), [], heardAt: now, now: now + 500) == now + 2_000 && f.line == "Düşünüyor")
        _ = f.follow(working("Dosyalara bakıyor"), [], heardAt: now, now: now + 2_000)
        #expect(f.line == "Dosyalara bakıyor")
        _ = f.follow(idle, [], heardAt: nil, now: now + 2_100)
        #expect(f.line == nil, "it never outlives its state")
    }

    @Test func theMinutesGoOnByThemselves() {
        var f = ChatFoot()
        #expect(f.follow(working("Düşünüyor"), [], heardAt: now, now: now + 10_000) == now + minute)
        _ = f.follow(working("Düşünüyor"), [], heardAt: now, now: now + minute)
        #expect(f.line == "Düşünüyor · 1 dk")
    }

    @Test func aWaitingMessageMayBeHurried() {
        var f = ChatFoot()
        let s = working("Şu an: Testler")
        #expect(f.follow(s, [mine("a", .sending)], heardAt: now, now: now) == now + 2_000 && f.waiting == nil)
        _ = f.follow(s, [mine("a", .queued)], heardAt: now, now: now + 3_000)
        #expect(f.waiting == WaitingLine(text: "Bu adım bitince okuyacak."))
        #expect(f.follow(s, [mine("a", .queued)], heardAt: now, now: now + 22_999) == now + 23_000 && f.waiting?.urgent == nil)
        _ = f.follow(s, [mine("a", .queued), mine("b", .queued, at: now + 1)], heardAt: now, now: now + 23_000)
        #expect(f.waiting?.urgent == "a", "20 s after it arrived")
        f.hurry("a", now: now + 24_000)
        _ = f.follow(s, [mine("a", .queued)], heardAt: now, now: now + 24_000)
        #expect(f.waiting == WaitingLine(text: "Mesajın iletiliyor…"))
        _ = f.follow(s, [mine("a", .queued)], heardAt: now, now: now + 44_000)
        #expect(f.waiting?.urgent == "a", "it did not help, so the button is back")
        _ = f.follow(s, [mine("a", .delivered)], heardAt: now, now: now + 45_000)
        #expect(f.waiting == nil)
    }

    @Test func onlyWhatStillWaitsCounts() {
        var spoken = mine("c", .queued)
        spoken.isSpoken = true
        let all = [mine("old", .queued, at: now - 8 * 86_400_000), mine("a", .queued, at: now - 10), mine("b", .delivered, at: now - 5), spoken, mine("d", .failed), mine("e", .queued)]
        #expect(WaitingLine.waiting(in: all, now: now).map(\.id) == ["e"])
        var f = ChatFoot()
        #expect(f.follow(idle, [mine("e", .queued)], heardAt: nil, now: now) == now + 5_000)
        _ = f.follow(idle, [mine("e", .queued)], heardAt: nil, now: now + 5_000)
        #expect(f.waiting?.text == "Claude'a iletiliyor.")
    }
}

@Suite struct TickTests {
    @Test func everyStepHasASignAndWords() {
        func tick(_ d: ChatMessage.Delivery, left: Bool = false) -> Tick { Tick(ChatMessage(sessionId: "s", author: .user, text: "", delivery: d), hasLeft: left) }
        #expect([tick(.sending), tick(.sending, left: true), tick(.queued), tick(.delivered), tick(.failed)] == Tick.allCases)
        #expect(Tick.allCases.map(\.spoken) == ["gönderiliyor", "gönderildi", "Mac'e ulaştı", "okundu", "gönderilemedi"])
        let unclear = ChatMessage(sessionId: "s", author: .user, text: "", delivery: .delivered, voice: VoiceNote(durationMs: 1, levels: [], isUnclear: true))
        #expect(Tick(unclear, hasLeft: false) == .failed)
    }

    @Test(arguments: [(ChatMessage.Failure?.none, "Mesaj gönderilemedi.", true), (.off, "Bu sohbetin telefon bağlantısı kapalı.", false), (.expired, "7 gün boyunca okunamadı.", true),
                      (.file, "Dosya Mac'e ulaşmadı.", true), (.unclear, "Ne dediğin anlaşılamadı.", false), (.tooLarge, "Mesaj çok uzun.", false), (.refused, "Bu mesaj Claude'a verilemedi.", true)])
    func aFailureSaysWhatHelps(failure: ChatMessage.Failure?, title: String, canResend: Bool) {
        let m = ChatMessage(sessionId: "s", author: .user, text: "Dur", delivery: .failed, failure: failure)
        #expect(MessageFailure(m).title == title && MessageFailure(m).canResend == canResend)
    }

    @Test func aFileIsNotTooLongAndAnUnclearVoiceIsNotSentAgain() {
        var m = ChatMessage(sessionId: "s", author: .user, text: "", attachments: [Attachment(id: "a", number: 1, name: "a", mime: "image/jpeg", size: 1)], delivery: .failed, failure: .tooLarge)
        #expect(MessageFailure(m).title == "Dosya çok büyük.")
        // The Mac sets both.
        m.voice = VoiceNote(durationMs: 1, levels: [], isUnclear: true)
        m.failure = nil
        #expect(MessageFailure(m) == MessageFailure(ChatMessage(sessionId: "s", author: .user, text: "", delivery: .failed, failure: .unclear)))
    }
}

/// The states through the store, as the screens get them.
@MainActor @Suite struct LiveStoreTests {
    let url = FileManager.default.temporaryDirectory.appending(path: "live-\(UUID()).json")
    let start = Millis.now
    func tell(_ store: ChatStore, _ phase: SessionActivity.Phase, _ text: String? = nil, rev: Int64) { store.receive(.activity(activity(phase, text, at: start, rev: rev))) }

    @Test func nothingIsLiveBeforeTheSnapshotOrFromTheDisk() {
        let store = ChatStore(url: url), t = store.thread("s")
        store.receive(.session(session()))
        store.receive(.chat(ChatMessage(id: "1", sessionId: "s", author: .agent, text: "Tamam", createdAt: start)))
        tell(store, .writing, rev: 1)
        #expect(t.showsDots && t.status.header == "yazıyor…" && store.rows.first?.preview.kind == .typing && store.rows.first?.isOnline == true)
        store.problem = .connecting
        #expect(!t.showsDots && t.status.header == "bağlanıyor…" && store.rows.first?.preview.kind == .message && store.rows.first?.isOnline == false)
        store.flush()
        let again = ChatStore(url: url)
        #expect(again.thread("s").status.header == "çevrimiçi" && again.state.sessions["s"]?.activity == nil && again.state.sessions["s"]?.isWorking == nil)
    }

    /// A version before kept what passes in the file.
    @Test func whatPassesIsLeftOutOfAnOldFile() throws {
        var file = try #require(JSONSerialization.jsonObject(with: EraJSON.encode(ChatState())) as? [String: Any])
        file["sessions"] = ["s": ["id": "s", "name": "Fatura", "project": "", "isEnabled": true, "isOnline": true, "isWorking": true, "lastActivityAt": 5] as [String: Any]]
        try JSONSerialization.data(withJSONObject: file).write(to: url)
        #expect(ChatStore(url: url).thread("s").status.header == "çevrimiçi")
    }

    @Test func aStateInTheListHidesNothing() {
        let store = ChatStore(url: nil)
        var row: ChatRow? { store.rows.first }
        store.receive(.session(session()))
        store.update { $0.add(ChatMessage(id: "1", sessionId: "s", author: .user, text: "Dur", delivery: .failed, createdAt: start)) }
        tell(store, .writing, rev: 1)
        #expect(row?.preview == ChatPreview(kind: .failed, text: "Dur") && row?.word == "yazıyor…")
        store.receive(.chat(ChatMessage(id: "2", sessionId: "s", author: .agent, text: "Tamam", createdAt: start + 1)))
        #expect(row?.preview == ChatPreview(kind: .typing, text: "yazıyor…") && row?.word == nil)
        tell(store, .working, "Düşünüyor", rev: 2)
        #expect(row?.preview == ChatPreview(kind: .message, text: "Tamam") && row?.word == nil && row?.isWorking == true && row?.status == "çalışıyor")
        store.receive(.request(EraRequest(id: "r", sessionId: "s", sessionName: "Kargo", kind: .call, risk: .low, title: "", summary: "", prompt: "Sileyim mi?", expiresAt: start + 600_000)))
        tell(store, .waitingForYou, rev: 3)
        #expect(row?.preview.kind == .question && row?.word == nil)
        tell(store, .idle, rev: 4)
        #expect(row?.word == nil && row?.status == "çevrimiçi")
    }

    @Test func aChatThatIsOffKeepsTheDraft() {
        let store = ChatStore(url: nil), t = store.thread("s")
        store.receive(.session(session()))
        store.setDraft("yarım kal", in: "s")
        #expect(t.bar == nil && store.canSend("s") && t.canCall)
        store.receive(.session(session(online: false, enabled: false, .off)))
        #expect(t.bar?.hasPrefix("Bu sohbetin telefon bağlantısı kapalı.") == true && !store.canSend("s") && !t.canCall)
        store.problem = .connecting
        #expect(t.bar != nil, "the field must not come and go with the connection")
        store.problem = nil
        // A question of `era call` in a chat without the plugin takes words.
        store.receive(.request(EraRequest(id: "r", sessionId: "s", sessionName: "Kargo", kind: .call, risk: .low, title: "", summary: "", prompt: "Adı ne olsun?", expiresAt: start + 600_000)))
        #expect(t.bar == nil && store.canSend("s"))
        store.problem = .refused
        #expect(t.bar == "Mac'in bu iPhone'u artık tanımıyor." && !t.canCall)
        store.problem = nil
        store.receive(.session(session()))
        #expect(t.bar == nil && store.draft("s") == "yarım kal")
    }

    @Test func theClockMovesOnWithoutNews() async throws {
        let store = ChatStore(url: nil), t = store.thread("s")
        store.receive(.session(session()))
        store.receive(.activity(activity(.working, "Düşünüyor", for: minute - 700, at: .now)))
        #expect(t.line == "Düşünüyor")
        try await Task.sleep(for: .seconds(2.4))
        #expect(t.line == "Düşünüyor · 1 dk")
        // As long as 45 s ago.
        store.receive(.activity(activity(.writing, at: .now, rev: 2)), now: .now - 44_000)
        #expect(t.showsDots)
        try await Task.sleep(for: .seconds(1.6))
        #expect(!t.showsDots && t.status.header == "çevrimiçi")
    }

    @Test func theTicksOfAMessage() {
        let store = ChatStore(url: url), t = store.thread("s")
        var m = ChatMessage(id: "m", sessionId: "s", author: .user, text: "Dur", delivery: .sending, createdAt: start)
        store.receive(.session(session()))
        store.update { $0.add(m) }
        #expect(t.items.last?.tick == .onPhone && store.rows.first?.preview.kind == .own(.onPhone))
        store.update { $0.markLeft("m") }
        #expect(t.items.last?.tick == .sent && store.rows.first?.preview.kind == .own(.sent))
        store.flush()
        #expect(ChatStore(url: url).thread("s").items.last?.tick == .sent)
        for (delivery, tick) in [(ChatMessage.Delivery.queued, Tick.onMac), (.delivered, .read)] {
            m.delivery = delivery
            store.receive(.chat(m))
            #expect(t.items.last?.tick == tick && store.rows.first?.preview.kind == .own(tick))
        }
        #expect(store.state.leftPhone.isEmpty)
    }

    @Test func anAnswerByButtonHasNoTicks() {
        let store = ChatStore(url: nil), t = store.thread("s")
        let r = EraRequest(id: "r", sessionId: "s", sessionName: "Kargo", kind: .permission, risk: .low, title: "", summary: "", prompt: "?", expiresAt: start + 600_000), d = r.decision(.allow)
        store.update { $0.apply(.request(r)); $0.decided(d) }
        func tick() -> Tick? { t.items.lazy.compactMap { if case .answer(let a) = $0.kind { a } else { nil } }.first?.tick }
        #expect(tick() == .onPhone)
        store.update { $0.markLeft(d.id) }
        #expect(tick() == nil)
    }

    @Test func whatTheMacDoesNotHaveGoesOutAgain() {
        var s = ChatState()
        func mine(_ id: String, _ ago: Millis, _ d: ChatMessage.Delivery = .sending) -> ChatMessage { ChatMessage(id: id, sessionId: "s", author: .user, text: id, delivery: d, createdAt: start - ago) }
        for m in [mine("lost", 60_000), mine("lost too", 30_000), mine("just now", 2_000), mine("known", 60_000), mine("read", 60_000, .delivered), mine("failed", 60_000, .failed)] { s.add(m) }
        s.addUnsent(mine("uploading", 60_000))
        #expect(s.lost(notIn: ["known"], now: start).map(\.id) == ["lost", "lost too"])
    }

    @Test func afterAWeekItIsOver() {
        var s = ChatState()
        s.add(ChatMessage(id: "m", sessionId: "s", author: .user, text: "Dur", delivery: .sending, createdAt: start - 8 * 86_400_000))
        s.apply(.snapshot(Snapshot(macName: "Mac", sessions: [], requests: [], messages: [])))
        #expect(s.message("m", in: "s")?.failure == .expired)
    }
}

/// What the connection knows about itself.
@MainActor @Suite struct RelayLinkTests {
    let all = Message.snapshot(Snapshot(macName: "Mac", sessions: [], requests: [], messages: []))

    @Test func onlyAFreshSnapshotEndsTheConnecting() {
        let link = RelayLink()
        var seen: [ConnectionProblem?] = []
        link.onChange = { seen.append(link.problem) }
        link.handle(.connected)
        link.handle(.peer(online: true))
        #expect(link.problem == .connecting && link.isMacReachable)
        link.handle(.message(.syncRequest))
        #expect(link.problem == .connecting)
        link.handle(.message(all))
        #expect(link.problem == nil)
        link.handle(.peer(online: false))
        #expect(link.problem == .macOffline)
        link.handle(.peer(online: true))
        #expect(link.problem == .connecting, "it may have missed something while it slept")
        link.handle(.message(all))
        link.handle(.disconnected)
        #expect(link.problem == .connecting && !link.isUpToDate)
        #expect(seen == [.connecting, nil, .macOffline, .connecting, nil, .connecting])
    }

    @Test func aSnapshotThatLayAtTheRelayIsOld() {
        let link = RelayLink()
        var hello = ""
        link.onConnected = { link.greet(.syncRequest) }
        link.onStored = { hello = $0 }
        link.handle(.connected)
        link.handle(.peer(online: true))
        link.handle(.message(all))
        #expect(link.problem == .connecting)
        link.handle(.stored(id: "another"))
        link.handle(.message(all))
        #expect(link.problem == .connecting && hello == "another")
    }

    @Test func withoutANetworkNothingElseIsSaid() {
        let link = RelayLink(status: .connected, isMacOnline: true)
        #expect(link.problem == nil)
        link.networkChanged(false)
        #expect(link.problem == .noNetwork)
        link.networkChanged(true)
        #expect(link.problem == nil)
        #expect(ConnectionProblem(status: .refused, isMacOnline: false, hasNetwork: false) == .refused)
        #expect(ConnectionProblem(status: .connecting, isMacOnline: false, hasNetwork: false) == .noNetwork)
    }
}
