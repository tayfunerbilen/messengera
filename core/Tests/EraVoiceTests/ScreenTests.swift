import EraCore
import Foundation
import Testing
@testable import EraVoice

/// The rules for moving a shown screen, without any model that is real.
struct ScreenTests {
    private struct Typed: Transcriber {
        func transcribe(wav: URL, terms: [String]) async throws -> Heard { .text(String(wav.path.dropFirst())) }
    }
    /// Answers in this order, and keeps what it was asked.
    private actor Reader: Interpreter {
        private var answers: [Interpretation]
        private(set) var turns: [InterpreterTurn] = []
        init(_ a: [Interpretation]) { answers = a }
        func warmUp() async {}
        func close() async {}
        func interpret(_ t: InterpreterTurn) async throws -> Interpretation { turns.append(t); return answers.isEmpty ? Interpretation(.unclear) : answers.removeFirst() }
    }
    private actor Driver: ScreenDriver {
        private let next: @Sendable (DriverTurn) -> DriverMove
        private(set) var asked = 0
        init(_ n: @escaping @Sendable (DriverTurn) -> DriverMove) { next = n }
        func prepare() async {}
        func next(_ t: DriverTurn) async throws -> DriverMove { asked += 1; return next(t) }
        func close() async {}
    }
    private static let talk = request(.talk, summary: "Not uygulaması açık.")

    private static func begin(_ app: FakeApp, _ r: EraRequest = talk, answers: [Interpretation] = [], driver: Driver? = nil) async -> (RequestConversation, Reader) {
        let reader = Reader(answers), c = RequestConversation(request: r, transcriber: Typed(), interpreter: reader, driver: driver)
        _ = await c.open(greets: true)
        await c.sees(LiveView(name: "iPhone", isShown: true))
        await c.gets(app)
        return (c, reader)
    }
    private static func say(_ s: String, _ c: RequestConversation) async -> Step {
        let step = await c.hear(wav: URL(fileURLWithPath: "/" + s))
        return step.acts ? await c.act() : step
    }
    private static func element(_ label: String, _ kind: ScreenElement.Kind = .button, alert: Bool = false, secret: Bool = false) -> ScreenElement {
        ScreenElement(kind, label, frame: .init(x: 20, y: 100, width: 300, height: 44), isSecret: secret, isInAlert: alert)
    }
    private static func screen(_ all: [ScreenElement], alert: String? = nil, path: String? = nil) -> ScreenState { ScreenState(name: "Deneme", path: path, width: 390, height: 844, elements: all, alert: alert) }

    // MARK: Code decides

    @Test(arguments: ["Sil", "Hesabı sil", "Tümünü temizle", "Satın al", "Öde", "Siparişi ver", "Gönder", "Paylaş", "Yayınla", "Çıkış yap", "Giriş yap", "Delete", "Remove account", "Buy now", "Pay $5", "Send", "Share", "Publish", "Sign out", "Log in", "trash", "paperplane.fill", "square.and.arrow.up", ""])
    func asksFirst(_ label: String) { let e = Self.element(label); #expect(TouchRisk.of(.tap(e), on: Self.screen([e])) != nil, "\(label)") }

    @Test(arguments: ["Ayarlar", "Kaydet", "Vazgeç", "İptal", "Geri", "Sonraki", "Menü", "Silgi", "Settings", "Cancel", "Save", "Back", "Play", "Tamam"])
    func justPresses(_ label: String) { let e = Self.element(label); #expect(TouchRisk.of(.tap(e), on: Self.screen([e])) == nil, "\(label)") }

    @Test func dangerAround() {
        func risk(_ label: String, _ alert: String) -> TouchRisk? { let e = Self.element(label, alert: true); return TouchRisk.of(.tap(e), on: Self.screen([e], alert: alert)) }
        for l in ["Tamam", "Evet", "OK", "Devam"] { #expect(risk(l, "Fotoğraf silinsin mi?") != nil, "\(l)") }
        #expect(risk("Vazgeç", "Fotoğraf silinsin mi?") == nil)
        #expect(risk("Sil", "Emin misin?") != nil)
        #expect(risk("Tamam", "Kaydedildi.") == nil)
        // Its name is no opening word here, and "baz" is what the recogniser makes of "bas".
        let ok = Self.element("Tamam", alert: true), pending = PendingTouch(.tap(ok), .label, on: Self.screen([ok], alert: "Silinsin mi?"), Wish())
        #expect(ScreenWish.match("Tamam düğmesine bas.", on: Self.screen([ok], alert: "Silinsin mi?")) == .act(.tap(ok)))
        #expect(pending.answer("Evet, baz.", also: nil) == .yes && pending.answer("Baz.", also: nil) != .yes && pending.answer("Evet, baz.", also: "Evet, basma.") != .yes)
        for l in ["Gönderiler", "Ödemeler"] { let e = Self.element(l, .tab); #expect(TouchRisk.of(.tap(e), on: Self.screen([e])) == nil, "\(l)") }
        let password = Self.element("Şifre", .field, secret: true)
        #expect(TouchRisk.of(.type("x", into: password), on: Self.screen([password])) == .secret)
        #expect(TouchRisk.of(.type("x", into: nil), on: Self.screen([password])) == .secret)
        #expect(TouchRisk.of(.key("Enter"), on: Self.screen([Self.element("Mesaj", .field)], path: "/")) != nil)
        #expect(TouchRisk.of(.key("ArrowLeft"), on: Self.screen([], path: "/")) == nil)
    }

    /// Whoever looks at the screen ends the call themselves, however little of their words gets through.
    @Test func unclearWordsEndNoLook() async {
        let (c, _) = await Self.begin(FakeApp(), answers: [Interpretation(.unclear), Interpretation(.unclear), Interpretation(.unclear)])
        let first = await Self.say("Bundan bir şey şey.", c)
        #expect(first.expects == .reply && first.order == nil && !first.endsCall)
        let second = await Self.say("Bir şey şey burada.", c)
        #expect(second.expects == .reply && second.commit == nil && !second.endsCall && second.order == "Bir şey şey burada. \(ApprovalNote.unclear)", "\(second)")
        // It starts anew, and nothing of it is sent a second time.
        let third = await Self.say("Öyle bir şey.", c)
        #expect(third.expects == .reply && third.order == nil && third.commit == nil && !third.endsCall)
        // Without a picture the session gets the words, and the call is over as before.
        let (d, _) = await Self.begin(FakeApp(), answers: [Interpretation(.unclear), Interpretation(.unclear)])
        await d.sees(LiveView(name: "iPhone", isShown: false))
        _ = await Self.say("Bundan bir şey şey.", d)
        #expect(await Self.say("Bir şey şey burada.", d).commit?.verdict == .instruct)
    }

    // MARK: Plain wishes

    @Test func plainOnes() async {
        let settings = FakeApp(); await settings.go("Ayarlar")
        let home = await FakeApp().state, s = await settings.state
        func act(_ said: String, _ on: ScreenState) -> String {
            switch ScreenWish.match(said, on: on) {
            case .act(let a)?: a.element.map(\.label) ?? "\(a)"
            case .goal?: "goal"
            case .which?: "which"
            case .already?: "already"
            case .close?: "close"
            case .disabled?: "disabled"
            case nil: "nobody"
            }
        }
        for (said, want) in ["Ayarlara gir": "Ayarlar", "Profiline bas": "Profil", "Şu Başla düğmesine basar mısın?": "Başla", "Notlar sekmesine geç": "Notlar", "Mavi düğmeye bas": "goal", "Menüyü kaldır": "nobody", "Düğmeyi mavi yap": "nobody", "Başlığı değiştir": "nobody",
                             "Geri al": "nobody", "Yeni sürümü aç": "nobody", "Staging'e geç": "nobody", "Yeni not ekranını düzelt": "nobody", "Karanlık modu ekle": "nobody", "Kapat": "close", "Go to the settings": "Ayarlar", "Push the changes": "nobody", "Switch to main": "nobody", "Bu nasıl çalışıyor?": "nobody", "Tamam": "nobody", "Evet": "nobody"] as KeyValuePairs {
            #expect(act(said, home) == want, "\(said)")
        }
        #expect(act("Bildirimleri kapat", s) == "Bildirimler")
        #expect(act("Bildirimleri aç", s) == "already")
        #expect(act("Bildirimleri kaldır", s) == "nobody")
        #expect(ScreenWish.match("En alta in", on: home) == .act(.scroll(.down, isFar: true)))
        #expect(ScreenWish.match("Biraz daha", on: home, last: .scroll(.up, isFar: false)) == .act(.scroll(.up, isFar: false)))
        // "Evet, ..." to an open question is an answer.
        #expect(ScreenWish.match("Evet, ayarlara gir", on: home, isAsked: true) != .act(.tap(home.elements.first { $0.label == "Ayarlar" }!)))
    }

    // MARK: Hearing touches nothing

    @Test func onlyActTouches() async {
        let app = FakeApp(), (c, _) = await Self.begin(app)
        await c.guess(wav: URL(fileURLWithPath: "/Ayarlara gir."), over: nil, early: Early())
        let s = await c.hearGuessed() ?? Step(text: "", expects: .reply)
        #expect(s.acts && s.order == nil)
        #expect(await app.acts.isEmpty)
        let done = await c.act()
        #expect(done.text == "Ayarlar açık." && done.done == ["“Ayarlar”a dokundum."] && !done.acts)
        #expect(await app.pressed == ["Ayarlar"])
    }

    // MARK: A yes of its own

    @Test func yesPressesExactlyThat() async {
        let app = FakeApp(); await app.go("Not")
        let (c, _) = await Self.begin(app)
        var s = await Self.say("Sil'e bas.", c)
        #expect(s.expects == .confirmation && s.text == "“Sil” düğmesine basayım mı?")
        #expect(await app.pressed.isEmpty)
        s = await Self.say("Evet, bas.", c)
        #expect(await app.pressed == ["Sil"])
        #expect(s.text.contains("Not silinsin mi"))
        // The yes was for that one, not for the alert after it.
        s = await Self.say("Sil'e bas.", c)
        #expect(s.expects == .confirmation)
        s = await Self.say("Hayır.", c)
        #expect(await app.pressed == ["Sil"] && s.expects == .reply)
    }

    @Test func otherWordsKillIt() async {
        let app = FakeApp(); await app.go("Not")
        let (c, _) = await Self.begin(app)
        _ = await Self.say("Sil'e bas.", c)
        _ = await Self.say("Aşağı kaydır.", c)
        _ = await Self.say("Evet.", c)
        #expect(await !app.pressed.contains("Sil"))
    }

    @Test func endOfPictureKillsIt() async {
        let app = FakeApp(); await app.go("Not")
        let (c, _) = await Self.begin(app)
        _ = await Self.say("Sil'e bas.", c)
        await c.gets(nil)
        await c.gets(app)
        _ = await Self.say("Evet.", c)
        #expect(await app.pressed.isEmpty)
    }

    @Test func changedScreenKillsIt() async {
        let app = FakeApp(); await app.go("Not")
        let (c, _) = await Self.begin(app)
        _ = await Self.say("Sil'e bas.", c)
        await app.go("Notlar")
        let s = await Self.say("Evet.", c)
        #expect(await app.pressed.isEmpty)
        #expect(s.text == "O artık ekranda yok.")
    }

    /// The model says "approve". That is no yes to the request, and none to the touch either.
    @Test func neitherYesCountsForTheOther() async {
        let app = FakeApp(); await app.go("Not")
        let r = request(.permission, risk: .high, prompt: "Klasörü sileyim mi?", summary: "Eski dosyalar")
        let (c, _) = await Self.begin(app, r, answers: [Interpretation(.approve), Interpretation(.approve)])
        var s = await Self.say("Sil'e bas.", c)
        #expect(s.expects == .confirmation)
        s = await Self.say("Aynen öyle olsun bakalım.", c)
        #expect(s.commit == nil && s.expects == .confirmation && s.text.contains("“Sil”"))
        s = await Self.say("Evet.", c)
        #expect(s.commit == nil)
        #expect(await app.pressed == ["Sil"])
        // Now they mean the request, or the alert, or nothing at all: it is read out before it counts.
        s = await Self.say("Evet.", c)
        #expect(s.commit == nil)
        #expect(await app.pressed == ["Sil"])
    }

    @Test func passwordIsNowhere() async {
        let app = FakeApp(); await app.go("Şifre")
        let (c, reader) = await Self.begin(app)
        var s = await c.hear(wav: URL(fileURLWithPath: "/Yeni şifreye gizli42 yaz."))
        #expect(s.expects == .confirmation && !"\(s)".contains("gizli42"))
        s = await Self.say("Evet.", c)
        #expect(await app.fields["Yeni şifre"] == "gizli42")
        #expect(!"\(s)".contains("gizli42"))
        _ = await Self.say("Bu nasıl oldu sence?", c)
        #expect(await !"\(reader.turns)".contains("gizli42"))
    }

    // MARK: Several steps

    @Test func stopsBeforeDanger() async {
        let app = FakeApp()
        let d = Driver { t in
            let want = t.screen.elements.first { $0.label == "Hesabı sil" } ?? t.screen.elements.first { $0.label == "Ayarlar" }!
            return .act(.tap(want), isLast: want.label == "Hesabı sil", isDoubtful: false)
        }
        let (c, _) = await Self.begin(app, answers: [Interpretation(.ask, isDone: false, screen: "Ayarlardan hesabı sil")], driver: d)
        let s = await Self.say("Şu ayarlardan hesabı siliver.", c)
        #expect(await app.pressed == ["Ayarlar"])
        #expect(s.expects == .confirmation && s.text.hasSuffix("“Hesabı sil” düğmesine basayım mı?"))
    }

    @Test func givesUp() async {
        let app = FakeApp()
        let d = Driver { t in .act(.tap(t.screen.elements.first { $0.label == (t.screen.elements[0].label == "Profil" ? "Ayarlar" : "Profil") }!), isLast: false, isDoubtful: false) }
        let r = await Steering(hands: app, driver: d).run(Movement(first: .goal, wish: Wish(goal: "Bul onu")))
        #expect(r.touches <= 8 && r.touches >= 2)
        #expect(!r.text.isEmpty)
        // One touch is the end when it was cancelled in between.
        let slow = FakeApp(delay: .milliseconds(150)), work = Task { await Steering(hands: slow, driver: d).run(Movement(first: .goal, wish: Wish(goal: "Bul onu"))) }
        try? await Task.sleep(for: .milliseconds(60))
        work.cancel()
        let stopped = await work.value
        #expect(stopped.touches <= 1)
        if case .stopped = stopped.end {} else { Issue.record("not stopped") }
    }

    /// What it says when it did not get there has to be the truth about it.
    @Test func honestAboutTheEnd() async {
        let nothing = Driver { _ in .done }
        var r = await Steering(hands: FakeApp(), driver: nothing).run(Movement(first: .goal, wish: Wish(goal: "Mavi düğmeye bas.")))
        #expect(r.text == "Ekranda öyle bir şey göremiyorum." && r.touches == 0)
        r = await Steering(hands: FakeApp(), driver: nothing).run(Movement(first: .goal, wish: Wish(goal: "Bildirimler açık olsun.")))
        #expect(r.text == "Zaten öyle.")
        let stuck = Driver { _ in .act(.back, isLast: false, isDoubtful: false) }
        r = await Steering(hands: FakeApp(), driver: stuck).run(Movement(first: .goal, wish: Wish(goal: "Şuradan çık.")))
        #expect(r.text == "Geri gidecek bir yer yok.")
    }

    /// "Dur" is short and often misheard. Said into the touching it can only mean that.
    @Test func stopsWhenTold() async {
        let app = FakeApp(delay: .milliseconds(150))
        let (c, reader) = await Self.begin(app, driver: Driver { t in .act(.tap(t.screen.elements.first { $0.label == (t.screen.elements[0].label == "Profil" ? "Ayarlar" : "Profil") }!), isLast: false, isDoubtful: false) })
        #expect(await c.hear(wav: URL(fileURLWithPath: "/Mavi düğmeye bas.")).acts)
        let work = Task { await c.act() }
        try? await Task.sleep(for: .milliseconds(60))
        work.cancel()
        #expect(await work.value.keepsTold)
        #expect(await Self.say("Duş, yeter.", c).text == "Tamam, durdum.")
        #expect(await reader.turns.isEmpty)
        #expect(!ScreenWish.isStop("Duş ekranına git.") && !ScreenWish.isStop("Tamam."))
    }

    /// A late "evet" after a touch is no message to the session, and starts nothing in the call before it was read out.
    @Test func aYesAfterATouchMeansNothing() async {
        let app = FakeApp()
        var (c, reader) = await Self.begin(app)
        _ = await Self.say("Ayarlara git.", c)
        for _ in 0..<2 {
            let s = await Self.say("Evet.", c)
            #expect(s.text == "Dinliyorum." && s.toldSoFar == nil && s.order == nil)
        }
        #expect(await reader.turns.isEmpty)
        (c, reader) = await Self.begin(FakeApp(), request(.call, prompt: "Yeni tasarımı ana dala birleştireyim mi?", summary: "Bitti."))
        _ = await Self.say("Ayarlara git.", c)
        var s = await Self.say("Evet.", c)
        #expect(s.commit == nil && s.expects == .confirmation && s.text.contains("birleştir"))
        s = await Self.say("Evet.", c)
        #expect(s.commit?.verdict == .allow)
        #expect(await reader.turns.isEmpty)
    }

    /// Half way through a move an "evet" may be about the screen, so it does not decide about the request.
    @Test(arguments: [false, true]) func aYesIntoAMoveIsReadBack(isCut: Bool) async {
        let app = FakeApp(delay: .milliseconds(150))
        let way = Driver { t in t.screen.elements.first { $0.label == (t.done.isEmpty ? "Ayarlar" : "Dil") }.map { .act(.tap($0), isLast: false, isDoubtful: false) } ?? .done }
        let (c, _) = await Self.begin(app, request(.call, risk: .medium, prompt: "Formu Ahmet Bey'e göndereyim mi?", summary: "Form hazır."), answers: [Interpretation(.unclear, screen: "dil seçimine kadar ilerle"), Interpretation(.approve)], driver: way)
        #expect(await c.hear(wav: URL(fileURLWithPath: "/Dil seçimine kadar ilerle.")).acts)
        let run = Task { await c.act() }
        if isCut { while await app.pressed.isEmpty { try? await Task.sleep(for: .milliseconds(5)) } } else { _ = await run.value }
        let yes = await c.hear(wav: URL(fileURLWithPath: "/Evet."))
        _ = await run.value
        #expect(yes.commit == nil && yes.expects == .confirmation)
    }

    /// After "Ayarlara git" comes "ve …" as often as nothing. The phone must not end the sentence at the comma.
    @Test func aCommaIsNoEnd() async {
        let (c, _) = await Self.begin(FakeApp()), (hints, tell) = AsyncStream.makeStream(of: Bool?.self), at = ContinuousClock.now
        _ = await c.hear(wav: URL(fileURLWithPath: "/Ayarlara git,"), after: "", over: nil, early: Early(heard: { tell.yield($0) }))
        for await h in hints { #expect(h == true); break }
        #expect(ContinuousClock.now - at >= .milliseconds(250))
    }

    /// Something came up between the look and the touch.
    @Test func looksAgainBeforeTouching() async {
        let app = FakeApp(); await app.go("Ayarlar")
        let (c, _) = await Self.begin(app)
        let s = await c.hear(wav: URL(fileURLWithPath: "/Dil'e bas."))
        #expect(s.acts)
        await app.go("Profil")
        #expect(await c.act().text == "O artık ekranda yok.")
        #expect(await app.pressed.isEmpty)
        await app.breakDown()
        #expect(await Self.say("Geri dön.", c).text == "Ekrana şu an erişemiyorum.")
    }

    // MARK: Work

    @Test func workStartsAtOnce() async {
        let app = FakeApp()
        let (c, reader) = await Self.begin(app, answers: [Interpretation(.instruct, instruction: "Bu düğmeyi mavi yap.", reply: "Tamam, mavi yapıyorum.", isDone: false), Interpretation(.instruct, instruction: "Siteyi yayına al.", isDone: false)])
        var s = await Self.say("Bu düğmeyi mavi yap.", c)
        #expect(s.order == "Bu düğmeyi mavi yap." && s.text == "Tamam, mavi yapıyorum." && s.commit == nil && s.expects == .reply)
        #expect(await reader.turns.first?.screen?.elements.isEmpty == false)
        s = await Self.say("Siteyi yayına al.", c)
        #expect(s.order == nil && s.expects == .confirmation && s.commit == nil)
        s = await Self.say("Evet.", c)
        #expect(s.order?.contains("Siteyi yayına al.") == true && s.commit == nil)
        #expect(s.order?.contains("mavi") == false)
        #expect(await app.acts.isEmpty)
    }

    @Test func bothInTheirOrder() async {
        let app = FakeApp()
        let (c, _) = await Self.begin(app, answers: [Interpretation(.instruct, instruction: "Ayarlar ekranındaki başlığı büyüt.", reply: "Tamam, büyütüyorum.", isDone: false, screen: "Ayarlara git")])
        let s = await c.hear(wav: URL(fileURLWithPath: "/Ayarlara git ve oradaki başlığı büyüt."))
        #expect(s.acts && s.order == nil)
        let after = await c.act()
        #expect(await app.pressed == ["Ayarlar"])
        #expect(after.order?.contains("başlığı büyüt") == true && after.toldSoFar == nil)
        #expect(after.text == "Ayarlar açık. Tamam, büyütüyorum.")
    }

    @Test func permissionTakesNoOrder() async {
        let app = FakeApp(), r = request(.permission, prompt: "Testleri çalıştırayım mı?")
        let (c, _) = await Self.begin(app, r, answers: [Interpretation(.instruct, instruction: "Düğmeyi mavi yap.", isDone: false)])
        let s = await Self.say("Düğmeyi mavi yap.", c)
        #expect(s.order == nil)
    }

    @Test func pushIsReadBack() {
        for s in ["Değişiklikleri pushla.", "Push it.", "Bunları push et.", "Push the changes to main.", "GitHub'a gönder."] { #expect(WordRisk.pushes(s), "\(s)") }
        for s in ["Push bildirimlerini ekle.", "Add push notifications.", "Push düğmesini büyüt."] { #expect(!WordRisk.pushes(s), "\(s)") }
    }

    // MARK: Without a picture

    @Test func nothingChangesWithoutAScreen() async {
        let reader = Reader([Interpretation(.instruct, instruction: "Düğmeyi mavi yap.", isDone: false)])
        let c = RequestConversation(request: Self.talk, transcriber: Typed(), interpreter: reader, driver: Driver { _ in .done })
        _ = await c.open(greets: true)
        let s = await c.hear(wav: URL(fileURLWithPath: "/Düğmeyi mavi yap."))
        #expect(!s.acts && s.order == nil && s.toldSoFar != nil)
        let t = await reader.turns.first
        #expect(t?.screen == nil && t?.startsNow == false)
        #expect(t.map { ClaudeInterpreter.message($0).contains("\"screen\"") } == false)
    }
}
