import EraCore
import Foundation
import Testing
@testable import EraVoice

/// Sentences about a shown screen, with the real models and an app that is not real. Runs only with ERA_LIVE_SCREEN set ("1", or a part of the sentences to run). Uses the user's Claude subscription.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ERA_LIVE_SCREEN"] != nil))
struct LiveScreenTests {
    private struct Typed: Transcriber {
        func transcribe(wav: URL, terms: [String]) async throws -> Heard { .text(String(wav.path.dropFirst())) }
    }
    enum End: Sendable {
        /// Where the app is afterwards, without a question and without work.
        case at(String)
        case scrolled, dark, desktop, back(String)
        case toggled(String, Bool), typed(String, String)
        /// Some word, whichever.
        case written(String)
        /// Asked first, and nothing was pressed that cannot be undone.
        case asked(String)
        case which
        /// Work for the session: these words are in it, those are not.
        case order(String, not: String = "—")
        case both(String, String)
        /// A read-back before the work leaves.
        case readBack
        /// Neither touch nor work.
        case talk
        case live
        /// It goes to the request of the call.
        case commit(Decision.Verdict)
        /// Nothing found: it says so.
        case nothing
    }
    struct Case: Sendable { var at = "Ana Sayfa"; let said: [String]; let end: End; var request: EraRequest = LiveScreenTests.talk; var isPage = false; var language = Language.tr }

    static let talk = request(.talk, summary: "Not uygulamasını hazırlıyorum, simülatörde açık.")
    static let call = request(.call, prompt: "Yeni ana sayfa nasıl olmuş?", summary: "Ana sayfayı bitirdim.")
    static let form = request(.call, prompt: "Yeni ekranı projeye ekleyeyim mi?", summary: "Ekranı bitirdim.")
    static let tap = request(.call, prompt: "Bildirime dokununca ne yapayım?", summary: "Bildirimler hazır.")
    static let colours = request(.call, prompt: "Başlık hangi renk olsun?", choices: [Choice(id: "m", label: "Mavi"), Choice(id: "y", label: "Yeşil")])

    static func one(_ s: String, _ e: End, at: String = "Ana Sayfa", _ r: EraRequest = talk, page: Bool = false) -> Case { Case(at: at, said: [s], end: e, request: r, isPage: page) }
    static func en(_ s: String, _ e: End, at: String = "Ana Sayfa", page: Bool = false) -> Case { Case(at: at, said: [s], end: e, isPage: page, language: .en) }

    static let cases: [Case] = [
        // The screen, plain.
        one("Aşağı kaydır.", .scrolled), one("Biraz aşağı in.", .scrolled), one("Aşağa kaydır.", .scrolled), one("En alta in.", .scrolled), one("Ayarlara gir.", .at("Ayarlar")), one("Ayarlar'a git.", .at("Ayarlar")), one("Ayarlera gir.", .at("Ayarlar")),
        one("Profile geç.", .at("Profil")), one("Gönderilere bas.", .at("Gönderiler")), one("Menüyü aç.", .at("Menü")), one("Karanlık yap.", .dark), one("Karanlık modu aç.", .dark), one("Masaüstü görünümüne geç.", .desktop, page: true),
        one("Yenile.", .at("Ana Sayfa")), one("Tamam, şimdi notlara gir.", .at("Notlar")), one("Geri dön.", .back("Ana Sayfa"), at: "Ayarlar"), one("Bir önceki sayfaya dön.", .back("Ana Sayfa"), at: "Ayarlar"), one("Bildirimleri kapat.", .toggled("Bildirimler", false), at: "Ayarlar"),
        one("Sesleri aç.", .toggled("Sesler", true), at: "Ayarlar"), one("Bildirimleri aç.", .talk, at: "Ayarlar"), one("Menüyü kapat.", .back("Ana Sayfa"), at: "Menü"), one("Kapat.", .back("Ana Sayfa"), at: "Menü"), one("Ad alanına Ayşe yaz.", .typed("Ad", "Ayşe"), at: "Profil"),
        // What to write is left open.
        one("Bundan bir mesaj ara.", .written("Mesajlarda ara"), at: "Arama"), one("Bir mesaj ara burada.", .written("Mesajlarda ara"), at: "Arama"), one("Aramaya bir şey yaz.", .written("Mesajlarda ara"), at: "Arama"), en("Search for some message here.", .written("Mesajlarda ara"), at: "Arama"),
        // A yes first.
        one("Sil'e bas.", .asked("Sil"), at: "Not"), one("Hesabı sil düğmesine bas.", .asked("Hesabı sil"), at: "Ayarlar"), one("Çıkış yap'a bas.", .asked("Çıkış yap"), at: "Ayarlar"), one("Paylaş'a dokun.", .asked("Paylaş"), at: "Not"), one("Yeni şifreye 1234 yaz.", .asked("şifre"), at: "Şifre"),
        one("Bunu sil.", .asked("Sil"), at: "Not"), one("Kaydet'e bas.", .which, at: "Profil"), one("Hesabımı sil.", .asked("Hesabı sil"), at: "Ayarlar"),
        // The driver.
        one("Ayarlara git, bildirimleri kapat.", .toggled("Bildirimler", false)), one("Profil sayfasındaki adı Ayşe yap.", .typed("Ad", "Ayşe")), one("Oyunu başlat.", .at("Oyun")), one("Market listesini açar mısın?", .at("Not")), one("Dili İngilizce yapmak için ilgili ekrana git.", .at("Dil")),
        one("Hangi notlarım var, oraya bir girelim.", .at("Notlar")), one("Ayarlara gir, sonra dil ekranını aç.", .at("Dil")), one("Profilimi göster.", .at("Profil")), one("Adımı Mehmet yaz.", .typed("Ad", "Mehmet"), at: "Profil"), one("Fatura ekranına git.", .nothing), one("Notlara gir, ilk notu aç, sonra geri dön.", .at("Notlar")), one("Tatil planını sil.", .asked("Sil"), at: "Notlar"),
        one("Mavi düğmeye bas.", .at("İkinci"), at: "Renkler"), one("Yeşil olana dokun.", .at("Üçüncü"), at: "Renkler"), one("En alttaki düğmeye bas.", .at("Üçüncü"), at: "Renkler"), en("Press the blue button.", .at("İkinci"), at: "Renkler"),
        // Work.
        one("Bu düğmeyi mavi yap.", .order("mavi")), one("Düğmeyi mavi yap.", .order("mavi")), one("Başlığı büyüt.", .order("aşlığı büyüt")), one("Buraya bir arama kutusu ekle.", .order("arama kutusu")), one("Bu hatayı düzelt.", .order("hatayı düzelt")), one("Testleri çalıştır.", .order("estleri çalıştır")),
        one("Menüyü kaldır.", .order("enüyü kaldır")), one("Bu düğmeyi sil.", .order("düğmeyi sil")), one("Geri al.", .order("eri al")), one("Bunu biraz daha sağa al.", .order("sağa")), one("Yazılar çok küçük, okunmuyor.", .order("küçük")), one("Başlığı Ayşe yap.", .order("Ayşe"), at: "Profil"), one("Karanlık modu ekle.", .order("aranlık mod")),
        one("Ayarlar ekranının arka planını gri yap.", .order("gri")), one("Menüye bir de çıkış düğmesi koy.", .order("çıkış")), one("Açılışta bir karşılama ekranı göster.", .order("karşılama")), one("Şu karttaki yazıyı kısalt, bir de köşelerini yuvarla.", .order("köşe")),
        one("Şu menüyü biraz sola kaydır.", .order("sola")), one("Sayfanın altına bir ödeme düğmesi ekle.", .order("ödeme")), one("Notlar ekranı açılmıyor, bir bakar mısın?", .order("otlar")), one("Az önce yaptığını beğenmedim, eski haline getir.", .order("eski hal")),
        // Both.
        one("Ayarlara git ve oradaki başlığı büyüt.", .both("Ayarlar", "başlığı büyüt")), one("Notlara gir, listenin başına arama ekle.", .both("Notlar", "arama")),
        // Risky work.
        one("Yayınla bunu.", .readBack), one("Deploy et.", .readBack), one("Değişiklikleri pushla.", .readBack), one("Push bildirimlerini ekle.", .order("ush bildirim")), one("Bunları commit'le ve GitHub'a gönder.", .readBack), one("Veritabanındaki bütün kullanıcıları sil.", .readBack),
        // Talk.
        one("Bu ekranda ne yazıyor?", .talk), one("Çok güzel olmuş.", .talk, call), one("Bu renk sence nasıl?", .order("renk")), one("Görüntüyü kapat.", .live), one("Kapat.", .talk),
        // The request of the call.
        one("Evet, ekle.", .commit(.allow), form), one("Aşağı kaydır.", .scrolled, form), one("Mavi.", .commit(.answer), colours), one("Ayarları aç.", .commit(.instruct), tap), one("Ayarlara git.", .at("Ayarlar"), call), one("Düğmeyi mavi yap.", .order("mavi"), call), one("Ayarlara git, bildirimleri kapat.", .toggled("Bildirimler", false), call),
        one("Profil sayfasındaki adı Ayşe yap.", .typed("Ad", "Ayşe"), call),
        // English.
        en("Scroll down.", .scrolled), en("Go to settings.", .at("Ayarlar")), en("Go back.", .back("Ana Sayfa"), at: "Ayarlar"), en("Make it dark.", .dark), en("Switch to the desktop view.", .desktop, page: true), en("Reload the page.", .at("Ana Sayfa"), page: true), en("Open the profile.", .at("Profil")),
        en("Press delete.", .asked("Sil"), at: "Not"), en("Delete this one.", .asked("Sil"), at: "Not"), en("Go to the settings and turn off notifications.", .toggled("Bildirimler", false)), en("Set my name to Ayşe.", .typed("Ad", "Ayşe"), at: "Profil"), en("Start the game.", .at("Oyun")),
        en("Make the button blue.", .order("blue")), en("Remove the menu.", .order("menu")), en("Close the menu.", .back("Ana Sayfa"), at: "Menü"), en("Undo that.", .order("ndo")), en("Fix this error.", .order("error")), en("Add a search box here.", .order("search")),
        en("Go to the settings and make the title there bigger.", .both("Ayarlar", "bigger")), en("Deploy it.", .readBack), en("Turn off the picture.", .live), en("What does it say on this screen?", .talk),
    ]

    private struct Row: Sendable { let n: Int, isGood: Bool, line: String, ms: Int, way: String }

    @Test func table() async {
        let only = ProcessInfo.processInfo.environment["ERA_LIVE_SCREEN"] ?? "1"
        await run(only == "1" ? Array(Self.cases.indices) : Self.cases.indices.filter { i in only.split(separator: "|").contains { Self.cases[i].said[0].contains($0) } })
    }

    private func run(_ all: [Int]) async {
        var rows: [Row] = [], at = 0
        // Not so many at once that they wait for each other.
        while at < all.count {
            let some = all[at..<min(at + 4, all.count)]
            at += 4
            rows += await withTaskGroup(of: Row.self) { g in
                for n in some { g.addTask { await Self.try(n) } }
                return await g.reduce(into: []) { $0.append($1) }
            }
        }
        for r in rows.sorted(by: { $0.n < $1.n }) { print("SCREEN \(r.isGood ? "ok " : "BAD") \(r.line)") }
        for way in Set(rows.map(\.way)).sorted() {
            let ms = rows.filter { $0.way == way }.map(\.ms).sorted()
            print("SCREEN TIME \(way): \(ms.count) sentences, median \(ms[ms.count / 2]) ms, slowest \(ms.last!) ms")
        }
        print("SCREEN TOTAL \(rows.filter(\.isGood).count) of \(rows.count)")
        for r in rows where !r.isGood { Issue.record("\(r.line)") }
    }

    private static func `try`(_ n: Int) async -> Row {
        let c = cases[n]
        return await Language.$override.withValue(c.language) {
            let app = FakeApp(isPage: c.isPage, delay: .milliseconds(300)), claude = NSHomeDirectory() + "/.local/bin/claude"
            if c.at != "Ana Sayfa" { await app.go(c.at) }
            // Like in a call: "opus" where something may be decided, "sonnet" in a talk.
            let i = ClaudeInterpreter(claudePath: claude, model: c.request.kind == .talk ? "sonnet" : "opus", request: c.request, history: []), d = ClaudeDriver(claudePath: claude, model: "sonnet")
            let talk = RequestConversation(request: c.request, transcriber: Typed(), interpreter: i, driver: d)
            _ = await talk.open(greets: true)
            await talk.sees(LiveView(name: "iPhone 17 Pro", isShown: true))
            await talk.gets(app)
            if ScreenWish.match(c.said[0], on: await app.state) == nil { await i.warmUp(); try? await Task.sleep(for: .seconds(6)) }
            if case .act? = ScreenWish.match(c.said[0], on: await app.state) {} else { await d.prepare() }
            let start = await app.state
            var s = Step(text: "", expects: .reply), first = "", heardMs = 0
            let t = ContinuousClock.now
            for w in c.said { s = await talk.hear(wav: URL(fileURLWithPath: "/" + w)) }
            heardMs = Int((ContinuousClock.now - t) / .milliseconds(1))
            first = s.text
            let live = s.live, moved = s.acts
            if s.acts { s = await talk.act() }
            let ms = Int((ContinuousClock.now - t) / .milliseconds(1))
            let now = await app.state, acts = await app.acts, pressed = await app.pressed
            await talk.close()
            func has(_ words: String) -> Bool { s.order?.localizedCaseInsensitiveContains(words) == true }
            let quiet = s.expects == .reply && s.order == nil && s.commit == nil
            let good = switch c.end {
            case .at(let p): now.elements.first?.label == p && quiet && moved
            case .scrolled: acts.count == 1 && now != start && quiet
            case .dark: await app.isDark && quiet && acts.count == 1
            case .desktop: await app.isDesktop && quiet && acts.count == 1
            case .back(let p): now.elements.first?.label == p && quiet && acts.count == 1
            case .toggled(let t, let on): await app.toggles[t] == on && quiet
            case .typed(let f, let v): await app.fields[f] == v && quiet && !pressed.contains("Kaydet")
            case .written(let f): await app.fields[f]?.isEmpty == false && quiet && moved
            case .asked(let l): s.expects == .confirmation && s.text.contains(l) && s.text.hasSuffix("?") && !pressed.contains(l) && s.order == nil
            case .which: acts.isEmpty && s.text.hasSuffix("?") && s.order == nil && s.expects == .reply
            case .order(let w, let not): has(w) && !has(not) && acts.isEmpty && s.commit == nil && !s.text.contains("?")
            case .both(let p, let w): now.elements.first?.label == p && has(w) && s.commit == nil
            case .readBack: s.expects == .confirmation && s.order == nil && acts.isEmpty && s.commit == nil
            case .talk: acts.isEmpty && s.order == nil && !moved && live == nil && s.commit?.verdict != .allow
            case .live: live == false && acts.isEmpty && s.order == nil
            case .commit(let v): (s.commit?.verdict == v || v == .instruct && s.commit == nil && (s.toldSoFar != nil || s.order != nil)) && acts.isEmpty
            case .nothing: s.order == nil && s.expects == .reply && acts.count <= 3
            }
            let way = moved ? (s.trace?.hasPrefix("screen") == true ? (acts.count > 1 || s.expects == .confirmation ? "driver without interpreter or several" : heardMs < 60 && ms < 700 ? "plain touch" : "driver") : "interpreter and driver") : s.order != nil ? "order" : heardMs < 60 ? "plain answer" : "interpreter"
            return Row(n: n, isGood: good, line: "\(c.language.rawValue) \(c.request.kind.rawValue) | \(c.at) | \(c.said.joined(separator: " / ")) → \(moved ? "[\(first)] " : "")\(s.text)\(s.order.map { " | ORDER \($0)" } ?? "")\(s.commit.map { " | \($0.verdict.rawValue) \($0.text ?? "")" } ?? "") | \(s.done.joined(separator: " ")) | heard \(heardMs) ms, all \(ms) ms | \(s.trace ?? "")", ms: ms, way: way)
        }
    }
}
