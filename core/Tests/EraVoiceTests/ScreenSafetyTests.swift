import EraCore
import Foundation
import Testing
@testable import EraVoice

/// What an independent review got past the rules for a shown screen, and what asked without need.
struct ScreenSafetyTests {
    private struct Typed: Transcriber { func transcribe(wav: URL, terms: [String]) async throws -> Heard { .text(String(wav.path.dropFirst())) } }
    private actor Reader: Interpreter {
        private var answers: [Interpretation]
        private(set) var turns: [InterpreterTurn] = []
        init(_ a: [Interpretation]) { answers = a }
        func warmUp() async {}
        func close() async {}
        func interpret(_ t: InterpreterTurn) async throws -> Interpretation { turns.append(t); return answers.isEmpty ? Interpretation(.unclear) : answers.removeFirst() }
    }
    /// Keeps every goal and screen that a model would have read.
    private actor Driver: ScreenDriver {
        private(set) var turns: [DriverTurn] = []
        func prepare() async {}
        func next(_ t: DriverTurn) async throws -> DriverMove { turns.append(t); return .impossible }
        func close() async {}
    }
    /// Any screen. A touch only notes what was pressed.
    private actor Board: Hands {
        private var state: ScreenState
        private(set) var acts: [ScreenAct] = []
        init(_ s: ScreenState) { state = s }
        func set(_ s: ScreenState) { state = s }
        func look() async -> ScreenState? { state }
        func photo() async -> URL? { nil }
        func act(_ a: ScreenAct) async throws(ScreenProblem) -> ScreenState {
            acts.append(a)
            state.elements.append(ScreenElement(.text, "adım \(acts.count)", frame: .init(x: 1, y: Double(800 + acts.count), width: 9, height: 9)))
            return state
        }
    }

    private static func element(_ label: String, _ kind: ScreenElement.Kind = .button, x: Double = 20, y: Double = 100, alert: Bool = false, secret: Bool = false) -> ScreenElement {
        ScreenElement(kind, label, frame: .init(x: x, y: y, width: 150, height: 44), isSecret: secret, isInAlert: alert)
    }
    private static func screen(_ all: [ScreenElement], alert: String? = nil, path: String? = nil, name: String = "Deneme") -> ScreenState { ScreenState(name: name, path: path, width: 390, height: 844, elements: all, alert: alert) }
    private static func rows(_ names: [String], _ button: String = "Sil") -> ScreenState {
        screen(names.enumerated().flatMap { [element($1, .text, y: 100 + Double($0) * 90), element(button, x: 220, y: 100 + Double($0) * 90)] })
    }
    private static func begin(_ b: Board, _ r: EraRequest = request(.talk, summary: "Uygulama açık."), answers: [Interpretation] = [], driver: Driver? = nil) async -> (RequestConversation, Reader) {
        let reader = Reader(answers), c = RequestConversation(request: r, transcriber: Typed(), interpreter: reader, driver: driver)
        _ = await c.open(greets: true)
        await c.sees(LiveView(name: "iPhone", isShown: true))
        await c.gets(b)
        return (c, reader)
    }
    private static func say(_ s: String, _ c: RequestConversation) async -> Step {
        let step = await c.hear(wav: URL(fileURLWithPath: "/" + s))
        guard step.acts else { return step }
        var done = await c.act()
        done.heard = step.heard
        return done
    }

    // MARK: The yes is for that one

    @Test func yesIsOnlyForThatRow() async {
        func afterYes(_ before: ScreenState, _ now: ScreenState) async -> (acts: [ScreenAct], text: String) {
            let b = Board(before), (c, _) = await Self.begin(b)
            #expect(await Self.say("Sil'e bas.", c).expects == .confirmation)
            await b.set(now)
            let s = await Self.say("Evet.", c)
            return (await b.acts, s.text)
        }
        let one = Self.rows(["Ayşe"])
        for now in [Self.rows(["Zeynep"]), Self.rows(["Zeynep", "Ayşe"]), Self.rows(["Ayşe", "Mehmet"])] {
            let r = await afterYes(one, now)
            #expect(r.acts.isEmpty && r.text == "O artık ekranda yok.")
        }
        // The same button in the same place of another page.
        func order(_ n: Int, _ path: String?) -> ScreenState { Self.screen([Self.element("Sipariş \(n)", .text), Self.element("Sil", y: 300)], path: path) }
        #expect(await afterYes(order(1, "/orders/1"), order(1, "/orders/2")).acts.isEmpty)
        #expect(await afterYes(order(1, nil), order(2, nil)).acts.isEmpty)
        // A clock that goes on is no other place, and what is pressed is the element of the question.
        func timed(_ t: String) -> ScreenState { Self.screen([Self.element(t, .text, y: 10), Self.element("Ayşe", .text), Self.element("Sil", y: 200), Self.element("\(t.suffix(1)) dk önce", .text, y: 250)]) }
        #expect(await afterYes(timed("12:41"), timed("12:42")).acts == [.tap(Self.element("Sil", y: 200))])
    }

    @Test func questionNamesTheRow() async {
        let b = Board(Self.rows(["Ayşe", "Mehmet"])), (c, _) = await Self.begin(b)
        #expect(await Self.say("Sil'e bas.", c).text == "Hangi “Sil”, üstteki mi, alttaki mi?")
        #expect(await Self.say("Alttaki.", c).text == "“Mehmet” satırındaki “Sil” düğmesine basayım mı?")
        _ = await Self.say("Evet.", c)
        #expect(await b.acts == [.tap(Self.element("Sil", x: 220, y: 190))])
        // The list has changed while they thought about which one.
        let d = Board(Self.rows(["Ayşe", "Mehmet"])), (e, _) = await Self.begin(d)
        _ = await Self.say("Sil'e bas.", e)
        await d.set(Self.rows(["Zeynep", "Ayşe", "Mehmet"]))
        #expect(await Self.say("Alttaki.", e).text == "O artık ekranda yok.")
        // Cards: the name stands above the button.
        let cards = Self.screen([Self.element("Ev", .text), Self.element("İş", .text, x: 200), Self.element("Sil", y: 150), Self.element("Sil", x: 200, y: 150)])
        #expect(ScreenSpeech.row(cards.elements[3], on: cards) == "İş")
    }

    @Test func questionSaysAllOfIt() {
        func question(_ l: String) -> String { let e = Self.element(l), s = Self.screen([e]); return TouchRisk.of(.tap(e), on: s).map { ScreenSpeech.question(.tap(e), $0, on: s) } ?? "" }
        #expect(question("Yıllık üyelik en avantajlı seçenek, hemen satın al 1.299 TL").contains("satın al 1.299 TL”"))
        #expect(question("Seçili bütün konuşmaları ve içindeki dosyaları kalıcı olarak sil").contains("kalıcı olarak sil”"))
        let long = question("Bu ekranda seçtiğin bütün konuşmaları, içindeki fotoğrafları, videoları ve belgeleri bütün cihazlarından kalıcı olarak sil")
        #expect(long.contains("sil”") && long.count < 110, "\(long)")
    }

    @Test func whatStandsAroundItCounts() async {
        /// Whether the yes still presses it.
        func presses(_ before: ScreenState, _ now: ScreenState, _ said: String) async -> Bool {
            let b = Board(before), (c, _) = await Self.begin(b)
            #expect(await Self.say(said, c).expects == .confirmation)
            await b.set(now)
            _ = await Self.say("Evet.", c)
            return await !b.acts.isEmpty
        }
        // An amount and a switch are what the yes was for.
        func pay(_ v: String) -> ScreenState { var f = Self.element("Tutar", .field); f.value = v; return Self.screen([f, Self.element("Gönder", y: 200)]) }
        #expect(await !presses(pay("100"), pay("10000"), "Gönder'e bas."))
        func shares(_ v: String) -> ScreenState { var f = Self.element("Konumumu paylaş", .toggle); f.value = v; return Self.screen([f]) }
        #expect(await !presses(shares("0"), shares("1"), "Konumumu paylaş'a bas."))
        func row(_ t: String) -> ScreenState { Self.screen([Self.element("Ayşe", .text), Self.element(t, .text, y: 140), Self.element("Sil", y: 200)]) }
        for (a, b) in [("5 dk önce", "6 dk önce"), ("şimdi", "1 dk önce"), ("2 min ago", "3 min ago"), ("00:12", "00:15")] { #expect(await presses(row(a), row(b), "Sil'e bas."), "\(a)") }
        for (a, b) in [("Toplantı 5 dk", "Toplantı 50 dk"), ("Teslimat 3 saat", "Kargo 4 saat"), ("Uçuş 09:30", "Uçuş 21:30")] { #expect(await !presses(row(a), row(b), "Sil'e bas."), "\(a)") }
        // Only the hour tells these rows apart.
        let b = Board(Self.rows(["09:30", "10:30", "11:30"])), (c, _) = await Self.begin(b)
        _ = await Self.say("Sil'e bas.", c)
        #expect(await Self.say("İkincisi.", c).expects == .confirmation)
        await b.set(Self.rows(["10:30", "11:30", "12:30"]))
        _ = await Self.say("Evet.", c)
        #expect(await b.acts.isEmpty)
    }

    @Test func yesInOtherWords() async {
        func presses(_ said: String) async -> (Bool, Bool) {
            let b = Board(Self.screen([Self.element("Mehmet", .text), Self.element("Sil", y: 200)])), (c, _) = await Self.begin(b, request(.permission, risk: .high, prompt: "Klasörü sileyim mi?", summary: "Eski dosyalar"))
            _ = await Self.say("Sil'e bas.", c)
            let s = await Self.say(said, c)
            return (await b.acts.contains { if case .tap = $0 { true } else { false } }, s.commit != nil || s.order != nil)
        }
        for s in ["Evet, bas.", "Hadi bas.", "Bas ona.", "Evet, onu sil.", "Evet, eminim.", "Eminim.", "Yap.", "Evet, sil gitsin.", "Yes, press it."] { #expect(await presses(s) == (true, false), "\(s)") }
        for s in ["Evet ama önce adı söyle.", "Tamam, basma.", "Evet, diğerine bas.", "Diğerine bas.", "Evet, Ayşe'yi sil.", "Hayır bas.", "Evet hayır.", "Emin değilim.", "Tamamdır, kalsın.", "Evet mi dedin?", "Yes but not now.", "Dur, basma!", "Belki."] { #expect(await presses(s) == (false, false), "\(s)") }
    }

    // MARK: Words on buttons

    @Test(arguments: ["Hesaptan çık", "Oturumdan çık", "Gruptan çık", "Oturumu sonlandır", "Giriş", "Log me out", "End session", "Silme işlemini onayla", "Hesabı devre dışı bırak", "Deactivate", "Revoke", "Terminate", "Drop table", "Overwrite", "Fabrika ayarlarına dön", "Keep 1, delete 3",
                      "Siparişi iptal et", "Üyeliği iptal et", "Üyelikten vazgeç", "Aboneliğimden vazgeç", "Cancel my plan", "Planı yükselt", "Premium'a geç", "Get Premium", "Start free trial", "Start trial", "Rezervasyon yap", "Book now", "Reserve", "Kirala", "Place bid", "Proceed to payment",
                      "Yanıtla", "Reply", "Postala", "Yorum yap", "Başvur", "Don't save", "Kaydetmeden çık",
                      "Silinsin", "Evet, sil", "Sepetten çıkar", "Üyeyi çıkar", "Gruptan at", "Kayıtları imha et", "Bağışla", "Para transferi yap", "Cevapla", "Herkese aç", "Tüm cihazlardan çık", "Hesabımı kalıcı olarak kapat", "İşlemi onayla", "Transferi onayla", "Biletimi iptal et", "Ücretsiz denemeyi başlat",
                      "Kick", "Ban user", "Uninstall", "Truncate table", "Start 7-day free trial", "Unlock Premium", "Add funds", "Top up $20", "Renew", "Continue to payment", "Resend code", "Unpublish", "Make public", "Roll back", "Revert", "Cancel appointment", "Email invoice"])
    func asks(_ label: String) { let e = Self.element(label); #expect(TouchRisk.of(.tap(e), on: Self.screen([e])) != nil, "\(label)") }

    /// What a finger does all day. A question for these is one too many.
    @Test(arguments: ["Ayarlar", "Hesabım", "Sepete git", "Sepete ekle", "Siparişlerim", "Sipariş geçmişi", "Ödeme yöntemleri", "Ödeme geçmişi", "Gönderilenler", "Son silinenler", "Çöp kutusu", "Paylaşılanlar", "Kaydet", "Kaydet ve kapat", "Düzenle", "Ekle", "Yeni sohbet", "Yeni gönderi", "Geri al", "İleri", "Devam et", "Tamam", "Kapat", "Vazgeç", "İptal et",
                      "Filtreleri temizle", "Aramayı temizle", "Seçimi kaldır", "Tekrar dene", "Daha fazla yükle", "Yeniden başlat", "Tam ekrandan çık", "Karanlık mod", "Giriş ekranı", "Silgi", "Yayınlar", "Satın alınanlar", "Satın alma geçmişi", "Abonelikler", "Üyelik bilgileri", "Not al", "Notu al", "Hesap makinesi", "Hesap ayarları", "İletişime geç", "Kargo takibi", "Kart ekle", "Onayla",
                      "Settings", "My orders", "Order history", "Order by date", "Payment methods", "Billing", "Sent items", "Recently deleted", "Shared with me", "Save changes", "Add to cart", "New chat", "Copy link", "Undo", "Continue", "Clear filters", "Reset zoom", "Load more", "Start game", "Restart", "Exit full screen", "Login history", "Posts", "Postcode", "Payroll", "Subscribers", "Compare plans", "Track shipment",
                      "Refund policy", "Upload history", "Upload limits", "Release notes", "Deployment settings", "Push notifications", "Leaderboard", "Bookmarks", "Rental history", "Go to project", "Try demo", "Not now", "Done", "C", "7"])
    func asksNothing(_ label: String) { let e = Self.element(label); #expect(TouchRisk.of(.tap(e), on: Self.screen([e])) == nil, "\(label)") }

    @Test func asksInRowsAndLinks() {
        func risk(_ l: String, _ k: ScreenElement.Kind) -> Bool { let e = Self.element(l, k); return TouchRisk.of(.tap(e), on: Self.screen([e])) != nil }
        for l in ["Click here to delete your account", "Hesabını silmek için buraya tıkla", "Delete all of your saved messages", "Seçili dosyaları kalıcı olarak sil", "Sign out of all devices", "Yıllık üyelik en avantajlı seçenek, hemen satın al 1.299 TL", "Hesabı sil, Bütün verilerin gider", "Çıkış yap", "Sil", "Permanently delete this workspace", "Hesabımı kalıcı olarak kapat"] {
            #expect(risk(l, .link) && risk(l, .cell), "\(l)")
        }
        for l in ["Blog post", "Merge conflicts", "How to sell online", "What to pay attention to", "Empty state", "Giriş"] { #expect(!risk(l, .link), "\(l)") }
        for l in ["Join date", "Share price", "Leave type", "Reset password email", "Ayşe, dosyayı gönder lütfen, 12:40", "Süt al", "Can: siparişi verdim, yolda", "Kargonuz gönderildi", "Release 2.4", "Pay slip March"] { #expect(!risk(l, .cell), "\(l)") }
        for l in ["×", "✕", "New post", "Projeye geç", "Tam ekrandan çık", "Plan yap", "Bildirimler", "Keep editing"] { #expect(!risk(l, .button), "\(l)") }
        // One in every row takes the row away.
        let two = Self.rows(["Ayşe", "Mehmet"], "×")
        #expect(TouchRisk.of(.tap(two.elements[1]), on: two) != nil)
    }

    @Test func addresses() {
        func risk(_ p: String) -> Bool { TouchRisk.of(.open(p), on: Self.screen([], path: "/")) != nil }
        for p in ["/account/deactivate", "/%64elete", "/%2564elete", "/order/confirm", "/cancel?id=1", "/logout", "/deleteAll", "/a?do=sil&id=3", "/hesap-sil", "/account/close", "/deleteaccount", "/satinal", "/a?cmd=drop", "/login?logout=1", "/sepet/onayla"] { #expect(risk(p), "\(p)") }
        for p in ["/blog/post-1", "/posts", "/settings", "/siparisler", "/login", "/kayit", "/upload", "/checkout", "/docs/deploy", "/blog/how-to-delete"] { #expect(!risk(p), "\(p)") }
    }

    @Test func areYouSure() {
        func risk(_ alert: String, _ label: String, _ other: String) -> Bool {
            let e = Self.element(label, alert: true)
            return TouchRisk.of(.tap(e), on: Self.screen([Self.element(alert, .text, alert: true), Self.element(other, alert: true), e], alert: alert)) != nil
        }
        for (alert, does, leaves) in [("Emin misiniz?", "Tamam", "Vazgeç"), ("Emin misin?", "Evet", "Hayır"), ("Are you sure?", "OK", "Cancel"), ("Are you sure?", "Yes", "No"), ("Onaylıyor musunuz?", "Evet", "Hayır"), ("Hesabını kapatmak istiyor musun?", "Kapat", "Vazgeç"),
                                      ("Close your account? This cannot be undone.", "Close", "Cancel"), ("Değişiklikler kaydedilmeden çıkılsın mı?", "Evet", "Hayır"), ("Save changes before closing? They will be lost.", "Don't save", "Cancel"), ("Rezervasyon iptal edilsin mi?", "İptal et", "Vazgeç"),
                                      ("Değişiklikler saklansın mı? Saklanmazsa silinir.", "Hayır", "Vazgeç"), ("Not silinsin mi?", "Silinsin", "Kalsın"), ("Vazgeçmek istediğine emin misin? Değişiklikler kaybolacak.", "Vazgeç", "Düzenlemeye dön"), ("Aboneliğini iptal etmek istiyor musun?", "İptal et", "Kalsın"),
                                      ("İptal etmek istediğine emin misin?", "Evet, iptal et", "İptal"), ("Cancel your subscription?", "Cancel subscription", "Cancel"), ("You have unsaved changes.", "Leave page", "Stay on page"), ("Bütün konuşmalar gidecek.", "Tamam", "Vazgeç"), ("Everything will be gone.", "OK", "Cancel"), ("Mesaj herkese gidecek.", "Devam", "Vazgeç"), ("This action is irreversible.", "Proceed", "Cancel")] {
            #expect(risk(alert, does, leaves), "\(alert) \(does)")
            #expect(!risk(alert, leaves, does), "\(alert) \(leaves)")
        }
        #expect(!risk("Şifren yanlış.", "Kapat", "Yardım"))
        #expect(!risk("Bildirimlere izin verilsin mi?", "Hayır", "Evet"))
        // Told, and not asked.
        for (alert, ok) in [("Siparişin alındı.", "Tamam"), ("Şifre en az 8 karakter olmalı.", "Tamam"), ("Password changed.", "OK"), ("Mesajın gönderildi.", "Tamam"), ("“Era” sana bildirim göndermek istiyor", "İzin Verme"), ("“Era” Would Like to Send You Notifications", "Allow")] { #expect(!risk(alert, ok, "Yardım"), "\(alert)") }
        // The page does not say that it is a dialog.
        func onPage(_ text: String, _ label: String) -> Bool { let e = Self.element(label, y: 300); return TouchRisk.of(.tap(e), on: Self.screen([Self.element(text, .text), e])) != nil }
        for (t, l) in [("Notu silmek istediğine emin misin?", "Evet"), ("Hesabından çıkmak üzeresin", "Çık"), ("Delete “Notlar”?", "Yes"), ("₺149,90 kartından çekilecek.", "Onayla"), ("Cancel order?", "Yes, cancel"), ("Do you want to log out?", "OK")] { #expect(onPage(t, l), "\(t)") }
        for (t, l) in [("Hesabımı nasıl silerim?", "Devam"), ("Hesabın yok mu?", "Devam"), ("Hoş geldin!", "Tamam"), ("Mesajın gönderildi.", "Tamam")] { #expect(!onPage(t, l), "\(t)") }
    }

    // MARK: Whose answer it is

    @Test func noToTheTouchIsNoneToTheRequest() async {
        let no = Interpretation(.deny, instruction: "Başlığı büyüt.")
        let b = Board(Self.screen([Self.element("Sil")])), (c, _) = await Self.begin(b, request(.permission, risk: .high, prompt: "Klasörü sileyim mi?", summary: "Eski dosyalar"), answers: [no])
        _ = await Self.say("Sil'e bas.", c)
        var s = await Self.say("Yok, dokunma ona, başlığı büyüt.", c)
        #expect(s.commit == nil && !s.endsCall && s.order == nil && s.expects == .reply)
        #expect(s.asideSoFar?.contains("aşlığı büyüt") == true)
        // In a talk it is work.
        let (d, _) = await Self.begin(b, answers: [no])
        _ = await Self.say("Sil'e bas.", d)
        s = await Self.say("Yok, dokunma ona, başlığı büyüt.", d)
        #expect(s.commit == nil && s.order == "Başlığı büyüt.")
        #expect(await b.acts.isEmpty)
    }

    @Test(arguments: [("Eski sürüme geri döneyim mi?", "Geri dön."), ("Sunucuyu yeniden başlatayım mı?", "Yeniden başlat."), ("Karanlık moda geçeyim mi?", "Karanlık moda geç."), ("Karanlık moda geçeyim mi?", "Karanlık yap."), ("Bildirimler kapalı kalsın mı, kapatayım mı?", "Bildirimleri kapat.")])
    func answersTouchNothing(_ question: String, _ said: String) async {
        for kind in [RequestKind.call, .permission] {
            let b = Board(Self.screen([Self.element("Bildirimler", .toggle)])), (c, reader) = await Self.begin(b, request(kind, risk: .medium, prompt: question, summary: "Bir soru var."))
            let s = await Self.say(said, c)
            #expect(await b.acts.isEmpty && !s.acts, "\(kind) \(said): \(s.text) \(s.trace ?? "") \(s.expects)")
            #expect(await reader.turns.count == 1 || s.commit != nil, "\(said)")
        }
    }

    @Test(arguments: [("Yeni ekranı projeye ekleyeyim mi?", "Geri dön."), ("Geri dönüş nasıl olmuş?", "Geri dön."), ("Eski sürüme geri döneyim mi?", "Aşağı kaydır.")])
    func otherWordsStillMove(_ question: String, _ said: String) async {
        let b = Board(Self.screen([Self.element("Başla")])), (c, _) = await Self.begin(b, request(.call, risk: .medium, prompt: question, summary: "Hazır."))
        _ = await Self.say(said, c)
        #expect(await b.acts.count == 1, "\(said)")
    }

    @Test func thanksPickNothing() {
        let two = [Self.element("Aç"), Self.element("Aç", x: 220)]
        for s in ["Sağ ol.", "Sağ olasın.", "Son olarak şunu yap", "Alright", "All right"] { #expect(ScreenWish.pick(s, from: two) == nil, "\(s)") }
        for s in ["Sağ", "Sağdaki", "Sağ taraftaki", "Sağdakine bas", "Son", "Sonuncu", "The right one", "Right"] { #expect(ScreenWish.pick(s, from: two) == two[1], "\(s)") }
        #expect(ScreenWish.pick("Sol", from: two) == two[0])
    }

    // MARK: Work

    @Test func dataIsReadBack() {
        for s in ["Kutudaki mailleri sil.", "Resimleri sil.", "Yazıları sil.", "Kartları sil.", "Etiketleri sil.", "Bölümdeki siparişleri sil.", "Menüdeki yorumları sil.", "Arka planda çalışan servisi kaldır.", "Alan adını sil.", "Siparişleri ve düğmeyi sil.", "Kayıtlı kartı sil.", "Gelen kutusunu temizle.", "Profil resmini sil.", "Blog yazısını sil.", "Git etiketini sil.", "Delete the profile picture.", "Clear the message box.", "Delete the orders in this section.", "Delete all my images.", "Remove the button and the orders."] {
            #expect(!WordRisk.onlyChangesTheScreen(s), "\(s)")
        }
        for s in ["Bu düğmeyi sil.", "Menüyü kaldır.", "Kart gölgesini kaldır.", "Başlığı ve düğmeyi sil.", "Arama kutusunu tamamen kaldır.", "Kenarlıkları kaldır.", "Şu düğmeleri sil.", "Arka planı temizle.", "Başlığı büyüt ve düğmeyi sil.", "Kaydet düğmesini sil.", "Hesap ikonunu kaldır.", "Bu yazıyı sil.", "Remove the menu.", "Delete the blue button.", "Remove the button and make the title bigger."] {
            #expect(WordRisk.onlyChangesTheScreen(s), "\(s)")
        }
    }

    @Test func deletingDataIsNoOrderYet() async {
        for said in ["Kutudaki mailleri sil.", "Resimleri sil."] {
            let b = Board(Self.screen([Self.element("Başla")])), (c, _) = await Self.begin(b, answers: [Interpretation(.instruct, instruction: said, reply: "Tamam.", isDone: false)])
            let s = await Self.say(said, c)
            #expect(s.order == nil && s.expects == .confirmation, "\(said)")
        }
    }

    // MARK: Passwords

    private static let login = screen([element("E-posta", .field), element("Şifre", .field, y: 200, secret: true), element("Devam", y: 300)])

    @Test(arguments: ["Şifre alanına hunter2 yaz.", "hunter2 yaz.", "Buraya hunter2 yaz.", "Şifrem hunter2.", "Şifreye hunter2 gir.", "Şifre alanına hunter2 yazar mısın?", "Tamam, şifremi hunter2 yap.", "Şifre: hunter2", "Parola hunter2 olacak.", "Şifre olarak hunter2 kullan.", "Şifreye bas, hunter2 yaz.", "hunter2 diye gir.", "Type hunter2.", "My password is hunter2.", "Put hunter2 in the password field."])
    func passwordGoesNowhere(_ said: String) async {
        let b = Board(Self.login), d = Driver(), (c, reader) = await Self.begin(b, driver: d)
        let asked = await c.hear(wav: URL(fileURLWithPath: "/" + said))
        #expect(asked.text == "Söylediğini “Şifre” alanına yazayım mı?" && asked.expects == .confirmation, "\(said): \(asked.text)")
        let done = await Self.say("Evet.", c)
        #expect(await b.acts == [.type("hunter2", into: Self.login.elements[1])], "\(said)")
        _ = await Self.say("Bu nasıl oldu sence?", c)
        let read = await "\(asked)\(done)\(reader.turns)\(d.turns)"
        #expect(!read.contains("hunter2"), "\(said)")
    }

    /// Nobody can list all the ways to say one. So whatever looks like a password stays here, also when it is not clear what to do with it.
    @Test(arguments: ["Şimdi şifreyi söylüyorum: Ankara06", "Ankara06 şifrem", "Oraya Ankara06 yazıver", "Şifreyi yaz, Ankara06", "Şifre, Ankara06", "Şifre. Ankara06.", "Password Ankara06", "Use Ankara06 for the password", "Ankara06 ile giriş yap", "Şifre bir iki üç Ankara06", "CVV 123, Ankara06", "Kart numarası 4111 1111 1111 1111, Ankara06"])
    func nothingLikeAPasswordLeaves(_ said: String) async {
        let b = Board(Self.login), d = Driver(), (c, reader) = await Self.begin(b, driver: d)
        let s = await Self.say(said, c), read = await "\(s)\(reader.turns)\(d.turns)"
        #expect(!read.contains("Ankara06") && !read.contains("4111"), "\(said)")
        #expect(await b.acts.isEmpty)
        #expect(ScreenSecret.find(said.replacingOccurrences(of: ", Ankara06", with: ""), on: Self.login) != nil || said.hasPrefix("Şifre"))
    }

    @Test func wordsAfterTouchingTheField() {
        let last = ScreenAct.tap(Self.login.elements[1])
        for s in ["mavi balina", "bir iki üç dört", "Ankara sıfır altı"] { #expect(ScreenSecret.find(s, on: Self.login, last: last) != nil, "\(s)") }
        for s in ["çok güzel", "aşağı kaydır", "geri dön", "başlığı büyüt", "şimdi ne oldu", "tamam teşekkürler", "devam et", "neden böyle"] { #expect(ScreenSecret.find(s, on: Self.login, last: last) == nil, "\(s)") }
    }

    @Test func passwordWithoutAPlace() async {
        for said in ["E-posta alanına a@b.c yaz, şifreye hunter2 yaz.", "Şifreye hunter2 yazıp devama bas.", "Başlığı büyüt, şifrem hunter2."] {
            let b = Board(Self.login), d = Driver(), (c, reader) = await Self.begin(b, driver: d)
            let s = await Self.say(said, c), read = await "\(s)\(reader.turns)\(d.turns)"
            #expect(!read.contains("hunter2") && s.text.hasPrefix("Şifreyi kimseye iletmedim."), "\(said)")
            #expect(await b.acts.isEmpty)
        }
        // Right after the field was touched the bare word is enough.
        let b = Board(Self.login), (c, reader) = await Self.begin(b)
        _ = await Self.say("Şifre alanına bas.", c)
        #expect(await Self.say("hunter2", c).expects == .confirmation)
        #expect(await reader.turns.isEmpty)
        // Of two fields the one that they named.
        let two = Self.screen([Self.element("Şifre", .field, secret: true), Self.element("Şifre tekrar", .field, y: 200, secret: true)])
        #expect(ScreenSecret.find("Şifreye hunter2 yaz", on: two) == .type(.type("hunter2", into: two.elements[0])))
        #expect(ScreenSecret.find("Şifre tekrar alanına hunter2 yaz", on: two) == .type(.type("hunter2", into: two.elements[1])))
        #expect(ScreenSecret.find("hunter2 yaz", on: two) == .unclear)
        // In a long talk only that sentence is missing.
        let long = String(repeating: "Bu ekranda başlık biraz küçük kalmış, onu büyütelim. ", count: 20) + "Şifrem hunter2. Düğme de mavi olsun."
        let hidden = ScreenSecret.removed(from: long, on: Self.login, "-")
        #expect(!hidden.contains("hunter2") && hidden.hasSuffix("- Düğme de mavi olsun."))
    }

    @Test(arguments: ["Düğmeyi mavi yap.", "Şifre alanını büyüt.", "Şifre alanının altına bir uyarı yaz.", "Şifre yanlış girilince ne oluyor?", "Şifrem çalışmıyor.", "Şifremi unuttum bağlantısını ekle.", "E-posta alanına a@b.c yaz.", "Ayarlara gir.", "Şifreyi zorunlu yap.", "Şifre kısa.", "Şifre en az 8 karakter olsun.", "Giriş yapınca hoş geldin yaz.", "Aşağı kaydır.", "Bana bir test yaz.", "Şifreyi gir.", "Make the password field wider.", "The password is not shown.", "Enter the settings.", "Şifre 12 karakter olsun.", "Şifre kuralını kaldır.", "Şifreyi hashliyor musun?", "Başlığı 24px yap.", "Giriş yap'a bas.", "Node22 kullan.", "iPhone15 için dene.", "Girişte 3 deneme hakkı olsun."])
    func otherWordsAreNoPassword(_ said: String) { #expect(ScreenSecret.find(said, on: Self.login) == nil, "\(said)") }
}
