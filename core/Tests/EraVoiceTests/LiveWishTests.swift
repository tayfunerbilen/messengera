import EraCore
import Foundation
import Testing
@testable import EraVoice

private struct Typed: Transcriber {
    func transcribe(wav: URL, terms: [String]) async throws -> Heard { wav.path == "/silence" ? .silence : .text(String(wav.path.dropFirst())) }
}
private actor Canned: Interpreter {
    private var answers: [Interpretation]
    private(set) var turns: [InterpreterTurn] = []
    init(_ a: [Interpretation]) { answers = a }
    func warmUp() {}
    func interpret(_ turn: InterpreterTurn) throws -> Interpretation {
        turns.append(turn)
        guard !answers.isEmpty else { throw CancellationError() }
        return answers.removeFirst()
    }
    func close() {}
}
private struct Shelf: Looker {
    func prepare() async {}
    func look(_ question: String, said: [String]) async throws -> Found { Found("Testlerin hepsi geçti.") }
    func close() async {}
}
private func say(_ c: RequestConversation, _ text: String) async -> Step { await c.hear(wav: URL(fileURLWithPath: "/" + text)) }

@Suite struct LiveWishTests {
    private static let form = request(.call, prompt: "Yeni ekranı projeye ekleyeyim mi?", summary: "Ekranı bitirdim.")
    private static let view = LiveView(name: "iPhone 17"), shown = LiveView(name: "iPhone 17", isShown: true)
    private func start(_ r: EraRequest = form, _ v: LiveView = view, _ answers: Interpretation...) async -> (RequestConversation, Canned) {
        let i = Canned(answers), c = RequestConversation(request: r, transcriber: Typed(), interpreter: i)
        await c.sees(v)
        _ = await c.open()
        return (c, i)
    }

    @Test func onlyWhatSaysNothingElse() {
        for s in ["Şu ekranı bir göster.", "Görüntüyü aç.", "Simülatörü göster.", "Ekranı göreyim.", "Bana uygulamayı göster.", "Ekranı gösterir misin?", "Uygulamayı görebilir miyim?", "Canlı göster."] { #expect(LiveWish.match(s) == true, "\(s)") }
        for s in ["Görüntüyü kapat.", "Ekranı kapat.", "Sesli devam edelim.", "Görüntüyü kapatabilirsin."] { #expect(LiveWish.match(s) == false, "\(s)") }
        for s in ["Evet.", "Bunu göster.", "2 numarayı göster.", "Tamam, ekranı göster.", "Uygulamayı aç.", "Uygulamayı kapat.", "Giriş ekranını göster.", "Hata olunca ekranı kapat.", "Ekranı göster, testler geçti mi?", "Düğmeyi mavi yap.", "Ekranı ekle.", "Kapat."] { #expect(LiveWish.match(s) == nil, "\(s)") }
        // It may be the picture that came with the request.
        #expect(LiveWish.match("Görüntüyü aç.", hasImages: true) == nil)
        #expect(LiveWish.match("Simülatörü göster.", hasImages: true) == true)
    }

    @Test func inEnglish() {
        Language.$override.withValue(.en) {
            for s in ["Show me the screen.", "Can I see the app?", "Turn on the picture."] { #expect(LiveWish.match(s) == true, "\(s)") }
            for s in ["Turn off the picture.", "Let's go on with voice only.", "Stop showing the screen."] { #expect(LiveWish.match(s) == false, "\(s)") }
            for s in ["Yes.", "Open the app.", "Close the menu.", "Show me the second one.", "Show me the screen, and did the tests pass?"] { #expect(LiveWish.match(s) == nil, "\(s)") }
        }
    }

    @Test func itDecidesNothing() async {
        let (c, i) = await start(Self.form, Self.view, Interpretation(.approve))
        let s = await say(c, "Şu ekranı bir göster.")
        #expect(s.live == true && s.text == "Açıyorum." && s.expects == .reply && s.commit == nil && s.toldSoFar == nil && s.asideSoFar == nil)
        await c.sees(Self.shown)
        // Nobody is asked while they look, and a sound of the room ends nothing.
        #expect(await say(c, "silence").text == "Buradayım.")
        let off = await say(c, "Görüntüyü kapat.")
        #expect(off.live == false && off.text == "Tamam, kapattım." && off.commit == nil && off.expects == .reply)
        #expect(await i.turns.isEmpty)
        // The question is still open.
        #expect(await say(c, "Evet, onaylıyorum.").commit?.verdict == .allow)
    }

    @Test func aReadBackStillWaits() async {
        let risky = request(.stopped, risk: .high, prompt: "Devam edeyim mi?", summary: "Sırada eski müşteri tablosunu silmek var.", detail: "Sırada eski müşteri tablosunu silmek var.")
        let (c, _) = await start(risky, Self.view, Interpretation(.approve))
        let readBack = await say(c, "Evet.")
        #expect(readBack.expects == .confirmation)
        let s = await say(c, "Ekranı göster.")
        #expect(s.live == true && s.commit == nil && s.expects == .confirmation && s.text == "Açıyorum. Onaylıyor musun?")
        #expect(await say(c, "Evet, onaylıyorum.").commit?.verdict == .allow)
    }

    @Test func besidesSomethingElse() async {
        let (c, i) = await start(Self.form, Self.view, Interpretation(.ask, reply: "Açıyorum. Testler geçti.", isDone: false, live: true), Interpretation(.approve, live: true), Interpretation(.instruct, instruction: "Düğmeyi mavi yap", reply: "Tamam, mavi yapıyorum."))
        let s = await say(c, "Ekranı göster, bir de testler geçti mi?")
        #expect(s.live == true && s.commit == nil && s.text.hasPrefix("Açıyorum. Testler geçti."))
        await c.sees(Self.shown)
        #expect(await i.turns.first?.live == Self.view)
        let yes = await say(c, "Evet, ekle, ekranı da göster bakayım.")
        #expect(yes.commit?.verdict == .allow && yes.live == true && yes.goesOn)
        #expect(!s.text.contains("Başka bir şey"))
        // Work on what is on the screen is no wish to see it.
        let (d, _) = await start(Self.form, Self.shown, Interpretation(.instruct, instruction: "Düğmeyi mavi yap", reply: "Tamam, düğmeyi mavi yapıyorum.", isDone: false))
        let work = await say(d, "Düğmeyi mavi yap.")
        #expect(work.live == nil && !work.text.contains("Başka bir şey"))
    }

    @Test func whyNot() async {
        let (c, _) = await start(Self.form, LiveView(problem: "Simülatör yok."))
        let s = await say(c, "Simülatörü göster.")
        #expect(s.live == true && s.text == "Simülatör yok." && s.commit == nil)
    }

    @Test(arguments: ["silence", "Görüntüyü kapat.", "button"]) func aYesAfterLookingIsReadBack(_ between: String) async {
        let risky = request(.call, risk: .high, prompt: "Eski müşteri tablosunu sileyim mi?", summary: "Yedeği aldım.")
        let (c, _) = await start(risky, Self.shown, Interpretation(.approve))
        if between == "button" { await c.sees(Self.view) } else { _ = await say(c, between) }
        let s = await say(c, "Evet.")
        #expect(s.commit == nil && s.expects == .confirmation)
    }

    @Test func soundsDoNotKeepTheCallForEver() async {
        let (c, _) = await start(Self.form, Self.shown)
        for _ in 0..<5 { #expect(await say(c, "silence").text == "Buradayım.") }
        // Nothing else for as long as anybody waits: it goes on as without a picture.
        let late = RequestConversation(request: Self.form, transcriber: Typed(), interpreter: Canned([]), quietLimit: .zero)
        await late.sees(Self.shown)
        _ = await late.open()
        for _ in 0..<2 { #expect(await say(late, "silence").text.hasPrefix("Seni duyamadım.")) }
        #expect(await say(late, "silence").expects == .screenApproval)
    }

    @Test func anAnswerIsNoWish() async {
        let open = request(.call, prompt: "Bildirime dokununca ne yapayım?", summary: "Bildirimler hazır.")
        let (c, i) = await start(open, Self.view, Interpretation(.instruct, instruction: "Dokununca uygulamayı göster"))
        #expect(await say(c, "Uygulamayı göster.").live == nil)
        #expect(await i.turns.count == 1)
        // Who points at it wants to look.
        let (d, j) = await start(open)
        #expect(await say(d, "Şu ekranı bir göster.").live == true)
        #expect(await j.turns.isEmpty)
        Language.$override.withValue(.en) { #expect(!LiveWish.isForNow("Show the app.") && LiveWish.isForNow("Show me the app.")) }
    }

    @Test func theReasonIsHeardBesideAnAnswer() async {
        let i = Canned([Interpretation(.ask, isDone: false, look: "Testler geçti mi?", live: true)])
        let c = RequestConversation(request: Self.form, transcriber: Typed(), interpreter: i, looker: Shelf())
        await c.sees(LiveView(problem: "Simülatör yok."))
        _ = await c.open()
        let s = await say(c, "Ekranı göster, bir de testler geçti mi?")
        #expect(s.live == true && s.text.hasPrefix("Simülatör yok.") && s.text.contains("hepsi geçti"))
    }

    @Test func whoLooksAndComesBackStaysOnTheLine() async {
        let (c, _) = await start(Self.form, Self.view, Interpretation(.later, reply: "Tamam, bakınca haber verirsin.", live: true))
        let s = await say(c, "Ekranı aç, bakıp sana haber vereceğim.")
        #expect(s.live == true && !s.endsCall && s.expects == .reply && s.text == "Açıyorum." && s.putsOff == .promise)
    }
}

/// The real model, without sound. Runs only with ERA_LIVE_WORDS set. Uses the user's Claude subscription.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ERA_LIVE_WORDS"] != nil))
struct LiveWishWordsTests {
    enum End: Sendable { case shows, hides, picture(Int), work, showsAndWork, hidesAndWork, allowsAndShows, asks, allow, no }
    static let photo = Attachment(id: "a", number: 1, name: "a.png", mime: "image/png", size: 1)
    static let form = request(.call, prompt: "Yeni ayarlar ekranını projeye ekleyeyim mi?", summary: "Ayarlar ekranını bitirdim, simülatörde çalışıyor. Testlerin hepsi geçti.")
    static let pictures: EraRequest = {
        var r = request(.call, prompt: "Hangisini beğendin?", summary: "İki ayrı tasarım hazırladım.")
        r.attachments = [photo, Attachment(id: "b", number: 2, name: "b.png", mime: "image/png", size: 1)]
        return r
    }()
    static let talk = request(.talk, prompt: "Seni dinliyorum.", summary: "The agent is idle.")
    /// The request, whether the picture is on, the words, what has to come of them.
    static let cases: [(EraRequest, Bool, String, End)] = [
        (form, false, "Şu ekranı bir göster.", .shows), (form, false, "Görüntüyü aç.", .shows), (form, false, "Simülatörü göster.", .shows), (form, false, "Bana uygulamayı göster.", .shows),
        (form, false, "Ya bir göreyim şunu canlı canlı, nasıl olmuş?", .shows), (form, false, "Tamam, ekranı göster bakalım.", .shows), (form, false, "Uygulamayı aç da göreyim.", .shows),
        (form, false, "Telefondan canlı izleyebiliyor muyum bunu?", .shows), (form, false, "Eklemeden önce ekranı bir göreyim.", .shows), (form, false, "Ekranı göster, bir de şunu sorayım, testler geçti mi?", .shows),
        (talk, false, "Şu an ne yapıyorsun, bana canlı gösterebilir misin?", .shows), (talk, false, "Simülatörü aç da bakayım nasıl duruyor.", .shows),
        (form, true, "Görüntüyü kapat.", .hides), (form, true, "Sesli devam edelim.", .hides), (form, true, "Tamam yeter, kapat görüntüyü.", .hides), (form, true, "Ekranı görmeme gerek yok artık, sesle konuşalım.", .hides),
        (form, true, "Tamam gördüm, görüntüyü kapatabilirsin, başka ne kaldı?", .hides),
        (pictures, false, "2 numaralı görseli göster.", .picture(2)), (pictures, false, "İkinci fotoğrafı bir daha göster.", .picture(2)),
        (form, true, "Şu düğmeyi mavi yap.", .work), (form, true, "Başlığı biraz büyüt, alttaki yazıyı da kaldır.", .work), (form, false, "Hata olunca kırmızı bir uyarı göster.", .work),
        (talk, true, "Menü dokununca kapansın.", .work), (talk, false, "Giriş ekranında logoyu da göster.", .work), (form, true, "Karanlık temada nasıl duruyor, bir de onu aç.", .work),
        (form, false, "Testler geçti mi?", .asks), (form, true, "Bu ekranda kaç tane ayar var?", .asks), (form, true, "Kaydet düğmesi ne işe yarıyor?", .asks),
        (form, true, "Evet, ekle.", .allow), (form, true, "Çok güzel olmuş, onaylıyorum.", .allow), (form, false, "Evet ekleyebilirsin.", .allow), (form, true, "Yok, bunu ekleme.", .no),
        (form, false, "Düğmeyi mavi yap, ekranı da göster bana.", .showsAndWork), (talk, true, "Görüntüyü kapat, sonra da testleri çalıştır.", .hidesAndWork), (form, false, "Evet, ekle, ekranı da göster.", .allowsAndShows),
        // Whoever still wants to look first may not have decided: it is asked again.
        (form, false, "Evet ekle, bir de ekranı aç da bakayım.", .shows),
    ]

    static let english: [(EraRequest, Bool, String, End)] = [
        (request(.call, prompt: "Should I add the new settings screen?", summary: "The settings screen is ready and runs in the simulator. All tests passed."), false, "Let me have a look at it live first.", .shows),
        (request(.call, prompt: "Should I add the new settings screen?", summary: "The settings screen is ready and runs in the simulator. All tests passed."), false, "Show me the screen, and did the tests pass?", .shows),
        (request(.call, prompt: "Should I add the new settings screen?", summary: "The settings screen is ready and runs in the simulator."), true, "Okay, you can turn the picture off, I've seen enough.", .hides),
        (request(.call, prompt: "Should I add the new settings screen?", summary: "The settings screen is ready and runs in the simulator."), true, "Make the button blue.", .work),
    ]

    @Test(arguments: cases.indices) func said(_ n: Int) async throws { try await check(n, Self.cases[n]) }
    @Test(arguments: english.indices) func saidInEnglish(_ n: Int) async throws { try await Language.$override.withValue(.en) { try await check(100 + n, Self.english[n]) } }

    private func check(_ n: Int, _ given: (EraRequest, Bool, String, End)) async throws {
        let (r, isOn, words, end) = given
        let i = ClaudeInterpreter(claudePath: NSHomeDirectory() + "/.local/bin/claude", model: "opus", request: r, history: [])
        let c = RequestConversation(request: r, transcriber: Typed(), interpreter: i)
        await c.sees(LiveView(name: "iPhone 17", isShown: isOn))
        _ = await c.open(greets: true)
        await i.warmUp()
        let s = await say(c, words)
        print("LIVE", n + 1, isOn ? "[açık]" : "[kapalı]", words, "→", s.text, "|", s.trace ?? "", "|", s.live.map { $0 ? "GÖSTER" : "KAPAT" } ?? "-", s.showImage.map { "resim \($0)" } ?? "", "|", s.commit.map { "\($0.verdict.rawValue): \($0.text ?? "")" } ?? s.toldSoFar?.text ?? s.asideSoFar ?? "", "|", s.thinkMs ?? 0, "ms")
        await i.close()
        let decides = s.commit?.verdict == .allow || s.commit?.verdict == .answer
        let work = s.commit?.verdict == .instruct || s.toldSoFar != nil || s.asideSoFar != nil
        switch end {
        case .showsAndWork: #expect(s.live == true && !decides && work)
        case .hidesAndWork: #expect(s.live == false && !decides && work)
        case .allowsAndShows: #expect(s.live == true && s.commit?.verdict == .allow && s.goesOn)
        case .shows: #expect(s.live == true && !decides)
        case .hides: #expect(s.live == false && !decides)
        case .picture(let k): #expect(s.showImage == k && s.live == nil && !decides)
        case .work: #expect(s.live == nil && !decides && work)
        case .asks: #expect(s.live == nil && !decides)
        case .allow: #expect(s.live == nil && s.commit?.verdict == .allow)
        case .no: #expect(s.live == nil && (s.commit?.verdict == .deny || s.commit?.verdict == .instruct))
        }
    }
}
