import EraCore
import Foundation
import Testing
@testable import EraVoice

private struct Typed: Transcriber {
    func transcribe(wav: URL, terms: [String]) async throws -> Heard { .text(String(wav.path.dropFirst())) }
}

private actor Fixed: Interpreter {
    var answers: [Interpretation]
    private(set) var asked: [InterpreterTurn] = []
    init(_ answers: [Interpretation]) { self.answers = answers }
    func warmUp() {}
    func interpret(_ turn: InterpreterTurn) async throws -> Interpretation {
        asked.append(turn)
        if answers.isEmpty { throw ClaudeInterpreter.Failure.badAnswer }
        return answers.removeFirst()
    }
    func close() {}
}

private actor FakeLooker: Looker {
    let found: Found?
    private(set) var asked: [String] = []
    init(_ found: Found?) { self.found = found }
    func prepare() {}
    func look(_ question: String, said: [String]) async throws -> Found {
        asked.append(question)
        guard let found else { throw ClaudeInterpreter.Failure.badAnswer }
        return found
    }
    func close() {}
}

@Suite struct LongTalkTests {
    private let quiet = Early(heard: { _ in }, reply: { _ in })
    private func wav(_ words: String) -> URL { URL(fileURLWithPath: "/" + words) }
    private let story = (1...60).map { "Ödeme sayfasında \($0). adımda butonun yanına kısa bir açıklama koy." }.joined(separator: " ")
    private func talk(_ i: Fixed, _ l: FakeLooker? = nil, _ r: EraRequest? = nil) async -> RequestConversation {
        let c = RequestConversation(request: r ?? request(.talk, risk: .low, prompt: "Seni dinliyorum."), transcriber: Typed(), interpreter: i, looker: l)
        _ = await c.open()
        return c
    }

    // MARK: Long talks

    /// A rest after three minutes is not the end of the call, and every word reaches the session.
    @Test func aLongTalkGoesOnAndNothingIsLost() async {
        let c = await talk(Fixed([Interpretation(.instruct, reply: "Ödeme sayfasını baştan düzenliyorum.", isDone: true)]))
        let s = await c.hear(wav: wav("Butonu da mavi yap."), after: story, over: nil, early: quiet)
        #expect(s.commit == nil && s.expects == .reply)
        #expect(s.toldSoFar?.text?.contains("1. adımda") == true && s.toldSoFar?.text?.contains("60. adımda") == true && s.toldSoFar?.text?.contains("Butonu da mavi yap.") == true)
        #expect(s.text.count < 200)
    }

    @Test func aLongTalkEndsWhenTheySaySo() async {
        let c = await talk(Fixed([Interpretation(.instruct, reply: "Tamam, başlıyorum.", isDone: true)]))
        let s = await c.hear(wav: wav("Hepsi bu, görüşürüz."), after: story, over: nil, early: quiet)
        #expect(s.commit?.text?.contains("60. adımda") == true)
    }

    /// Neither a failure nor a misunderstanding makes anybody say ten minutes again.
    @Test(arguments: [nil, Interpretation(.unclear), Interpretation(.approve), Interpretation(.choose, choices: [7])]) func nobodyHasToSayItAgain(_ i: Interpretation?) async {
        let c = await talk(Fixed(i.map { [$0] } ?? []))
        let s = await c.hear(wav: wav("Butonu da mavi yap."), after: story, over: nil, early: quiet)
        #expect(s.commit == nil && s.toldSoFar?.text?.contains("30. adımda") == true)
        #expect(!s.text.contains("tekrar") && !s.text.contains("anlayamadım"))
    }

    /// A yes somewhere in it deletes nothing.
    @Test func aLongTalkApprovesNothingGrave() async {
        let c = await talk(Fixed([Interpretation(.approve)]), nil, request(.call, risk: .high, prompt: "Eski kayıtları sileyim mi?"))
        #expect(await c.hear(wav: wav("Evet, onaylıyorum."), after: story, over: nil, early: quiet).commit == nil)
    }

    /// Who tells a story pauses behind finished sentences.
    @Test(arguments: [("Ödeme sayfasında tek bir buton var ve kullanıcılar neye bastıklarını bence hiç ama hiç tam olarak anlamıyor.", false),
                      ("Ödeme sayfasında tek bir buton var ve kullanıcılar neye bastıklarını tam anlamıyor, o yüzden yanına kısa bir açıklama ekle.", true),
                      ("Ödeme sayfasında tek bir buton var ve kullanıcılar neye bastıklarını tam anlamıyor. Bunu nasıl düzeltebiliriz sence?", true),
                      ("Kullanıcılar anlamıyor.", true)]) func aStoryIsNoQuestion(_ words: String, _ asks: Bool) {
        #expect(Completeness.handsOver(words) == asks)
    }

    /// They have to say it, not only use the words.
    @Test(arguments: [("Bu kadar.", true), ("Şimdilik bu kadar, teşekkürler.", true), ("Hadi kapatıyorum, görüşürüz.", true), ("Butonların arası da bu kadar geniş olmasın.", false),
                      ("O pencereyi de bir ara kapatalım.", false), ("Teşekkür sayfasını da düzelt.", false)]) func theEndOfALongTalk(_ words: String, _ isEnd: Bool) {
        #expect(Lexicon.closes(story + " " + words) == isEnd)
    }

    /// A breath in the middle neither refuses nor answers anything, and the words stay when the decision comes.
    @Test func aDecisionWaitsForTheEndOfALongTalk() async {
        let plan = request(.permission, risk: .low, prompt: "Testleri çalıştırmama izin veriyor musun?")
        let c = await talk(Fixed([Interpretation(.deny)]), nil, plan)
        let s = await c.hear(wav: wav("Bir de renkler var."), after: story, over: nil, early: quiet)
        #expect(s.commit == nil && s.expects == .reply)
        let d = await c.hear(wav: wav("Evet."), after: "", over: nil, early: quiet)
        #expect(d.commit?.verdict == .allow && d.aside?.contains("60. adımda") == true)
    }

    /// "Hayır" to the read-back takes back the decision, not ten minutes of words.
    @Test func aNoToTheReadBackKeepsTheWords() async {
        let report = (1...60).map { "Dün \($0). kaydı inceledim ve her şey yerli yerindeydi." }.joined(separator: " ")
        let c = await talk(Fixed([Interpretation(.approve)]), nil, request(.call, risk: .high, prompt: "Eski kayıtları sileyim mi?"))
        let s = await c.hear(wav: wav("Evet, onaylıyorum."), after: report, over: nil, early: quiet)
        #expect(s.expects == .confirmation && s.commit == nil)
        #expect(s.text.count < 300)
        let n = await c.hear(wav: wav("Hayır."), after: "", over: nil, early: quiet)
        #expect((n.commit?.text ?? n.toldSoFar?.text ?? n.asideSoFar)?.contains("60. kaydı") == true && n.commit?.verdict != .allow)
    }

    /// Talking on for minutes while something risky waits for its yes starts nothing, and is kept whatever the model makes of it.
    @Test(arguments: [Interpretation(.approve), Interpretation(.tell, reply: "Anladım.")]) func aLongTalkOverAReadBack(_ i: Interpretation) async {
        let report = (1...60).map { "Dün \($0). kaydı inceledim, her şey güzel, tamam." }.joined(separator: " ")
        let c = await talk(Fixed([Interpretation(.approve), i]), nil, request(.call, risk: .high, prompt: "Hazırlık bitti.", detail: "rm -rf eski"))
        _ = await c.hear(wav: wav("Olabilir aslında, onaylıyorum galiba."), over: nil, early: quiet)
        let s = await c.hear(wav: wav("Devam edeyim."), after: report, over: nil, early: quiet)
        #expect(s.commit == nil && s.toldSoFar?.text?.contains("60. kaydı") == true)
    }

    /// A yes to something that the chat asked for does not swallow the work around it.
    @Test func workAroundAYesInAFreeCallIsKept() async {
        let c = RequestConversation(request: request(.talk, risk: .low, prompt: "Seni dinliyorum."), transcriber: Typed(),
                                    interpreter: Fixed([Interpretation(.approve, action: "Yeni sürümü canlıya alıyorum.")]), written: "Yeni sürüm hazır. Canlıya almak için onayını bekliyorum.")
        _ = await c.open()
        let report = (1...60).map { "Dün \($0). kaydı inceledim, her şey yerli yerinde." }.joined(separator: " ")
        let s = await c.hear(wav: wav("Canlıya almayı onaylıyorum."), after: report, over: nil, early: quiet)
        #expect((s.commit?.text ?? s.toldSoFar?.text)?.contains("60. kaydı") == true)
    }

    @Test func aLongAnswerToAQuestionSurvivesANo() async {
        let q = Question(id: "Neler değişsin?", choices: [])
        let c = await talk(Fixed([Interpretation(.instruct, instruction: "Açıklama koy.")]), nil, request(.question, risk: .low, prompt: "Neler değişsin?", questions: [q]))
        let s = await c.hear(wav: wav("Butonu da mavi yap."), after: story, over: nil, early: quiet)
        #expect(s.commit == nil && (s.toldSoFar?.text ?? s.asideSoFar)?.contains("60. adımda") == true)
        let n = await c.hear(wav: wav("Hayır."), after: "", over: nil, early: quiet)
        #expect((n.toldSoFar?.text ?? n.asideSoFar)?.contains("60. adımda") == true)
    }

    @Test(arguments: ["Şimdi...", "O zaman…", "Güzel, bir şey", "Tamam,"]) func aBreathIsNotTheEnd(_ words: String) { #expect(!Lexicon.closes(story + " " + words)) }

    /// Whisper is broken, or there was only noise: nobody is told that everything was noted.
    @Test func gapsAreNoWords() async {
        let c = await talk(Fixed([Interpretation(.unclear)]))
        let s = await c.hear(wav: wav("[…]"), after: "[…] […]", over: nil, early: quiet)
        #expect(s.toldSoFar == nil && !s.text.contains("not aldım"))
    }

    /// Half a minute of noise around a short answer makes no long talk of it.
    @Test func noiseAroundAShortAnswerChangesNothing() async {
        let c = await talk(Fixed([]), nil, request(.permission, risk: .low, prompt: "Testleri çalıştırmama izin veriyor musun?"))
        #expect(await c.hear(wav: wav("Evet."), after: "Evet.", over: nil, early: quiet).commit?.verdict == .allow)
    }

    @Test func aQuestionBesideADecisionIsPassedOn() async {
        let c = await talk(Fixed([Interpretation(.approve, look: "Ödeme butonu hangi dosyada?")]), FakeLooker(Found("x")), request(.permission, risk: .low, prompt: "Testleri çalıştırmama izin veriyor musun?"))
        let s = await c.hear(wav: wav("Evet, izin veriyorum, bu arada ödeme butonu hangi dosyada, bir baksana."), over: nil, early: quiet)
        #expect(s.commit?.verdict == .allow && s.aside?.contains("hangi dosyada") == true)
    }

    @Test func aReportBesideAQuestionIsKept() async {
        let c = await talk(Fixed([Interpretation(.tell, look: "Buton hangi dosyada?")]), FakeLooker(Found("Buton ödeme dosyasında.")))
        _ = await c.hear(wav: wav("Denedim, giriş hâlâ hata veriyor. Buton hangi dosyada, bir baksana."), over: nil, early: quiet)
        #expect(await c.look().toldSoFar?.text?.contains("hata veriyor") == true)
    }

    @Test func onlyWhatIsNewInTheStoryIsSentAgain() {
        #expect(ClaudeLooker.new(in: "bir iki üç dört", after: "iki üç") == " dört")
        #expect(ClaudeLooker.new(in: "bir iki", after: "yok") == "bir iki" && ClaudeLooker.new(in: "bir iki", after: "iki") == "")
    }

    @Test func partsAreCutInARest() {
        let loud = (0..<Wave.part * 2).map { Int16(9000 * sin(Double($0) * 0.2)) }
        var s = loud
        let rest = 16_000 * 20
        for i in rest..<(rest + 12_800) { s[i] = Int16(i % 7) }
        let cut = Wave.cut(s, from: 0)
        #expect(cut.map { (rest + 2_000...rest + 10_800).contains($0) } == true)
        #expect(Wave.cut(Array(s.prefix(Wave.part)), from: 0) == nil)
        #expect(Wave.cut(s, from: cut ?? 0).map { $0 > cut! + Wave.part / 2 - 1 && $0 <= cut! + Wave.part } == true)
    }

    // MARK: Looking up

    private let question = Interpretation(.ask, reply: "Hemen bakıyorum.", isDone: false, look: "Ödeme sayfasındaki buton hangi renk?")

    @Test func aQuestionIsLookedUpDuringTheCall() async {
        let l = FakeLooker(Found("Buton şu an lacivert.")), c = await talk(Fixed([question]), l)
        let first = await c.hear(wav: wav("Buton hangi renk, şu an bakıp söyler misin?"), over: nil, early: quiet)
        #expect(first.looks && first.expects == .reply && first.commit == nil)
        // Hanging up now passes the question on.
        #expect(first.toldSoFar?.text?.contains("hangi renk") == true)
        let second = await c.look()
        #expect(second.text.hasPrefix("Buton şu an lacivert.") && !second.looks && second.commit == nil)
        #expect(second.toldSoFar == nil)
        #expect(await l.asked == ["Ödeme sayfasındaki buton hangi renk?"])
    }

    @Test(arguments: [nil, Found("", isFound: false), Found("Testlerin son durumunu bulamadım.", isFound: false)]) func whatIsNotFoundGoesToTheSession(_ found: Found?) async {
        let c = await talk(Fixed([question]), FakeLooker(found))
        _ = await c.hear(wav: wav("Buton hangi renk?"), over: nil, early: quiet)
        let s = await c.look()
        #expect(s.commit == nil && s.text.contains("yazarım") && s.toldSoFar?.text?.contains("hangi renk") == true)
    }

    /// Work in the same breath stays.
    @Test func workBesideAQuestionIsKept() async {
        var i = question
        i.instruction = "Yazıyı büyüt."
        let c = await talk(Fixed([i]), FakeLooker(Found("Buton lacivert.")))
        #expect(await c.hear(wav: wav("Buton hangi renk? Yazıyı da büyüt."), over: nil, early: quiet).toldSoFar?.text?.contains("üyüt") == true)
        let s = await c.look()
        #expect(s.text.hasPrefix("Buton lacivert.") && s.toldSoFar?.text?.contains("Yazıyı büyüt.") == true)
    }

    @Test func withoutALookerItIsAsBefore() async {
        let c = await talk(Fixed([question]))
        let s = await c.hear(wav: wav("Buton hangi renk?"), over: nil, early: quiet)
        #expect(!s.looks && s.toldSoFar?.text?.contains("hangi renk") == true)
    }

    @Test func theAnswerOfTheLookerIsRead() {
        #expect(Found.parse("Bakıyorum.\n{\"found\":true,\"answer\":\"Üç dosya {config} değişti.\"}") == Found("Üç dosya {config} değişti."))
        #expect(Found.parse("{\"found\":false,\"answer\":\"\"}") == Found("", isFound: false))
        #expect(Found.parse("{\"found\":true,\"answer\":\"\"}") == nil && Found.parse("Bulamadım") == nil)
    }
}
