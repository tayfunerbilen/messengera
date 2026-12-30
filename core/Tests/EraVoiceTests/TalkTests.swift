import EraCore
import Foundation
import Testing
@testable import EraVoice

/// Whole conversations with the real model and typed sentences: does it understand people the way they talk?
/// Runs only with ERA_TALK set, to the model to use ("haiku", "sonnet"). Uses the user's Claude subscription.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["ERA_TALK"] != nil))
struct TalkTests {
    private let model = ProcessInfo.processInfo.environment["ERA_TALK"] ?? "haiku"
    private let claude = ProcessInfo.processInfo.environment["ERA_CLAUDE"] ?? NSHomeDirectory() + "/.local/bin/claude"

    private struct Typed: Transcriber {
        func transcribe(wav: URL, terms: [String]) async throws -> Heard { .text(String(wav.path.dropFirst())) }
    }

    private func talk(_ name: String, _ r: EraRequest, _ said: [String], history: [ChatMessage] = []) async -> [Step] {
        let written = history.filter { $0.author == .agent }.map(\.text).joined(separator: "\n")
        let c = RequestConversation(request: r, transcriber: Typed(), interpreter: ClaudeInterpreter(claudePath: claude, model: model, request: r, history: history), written: written)
        var log = "\n## \(name) [\(r.kind.rawValue), \(r.risk.rawValue)]\nEra: \(await c.open(greets: true).text)"
        var steps: [Step] = []
        for s in said {
            let started = Date()
            let step = await c.hear(wav: URL(fileURLWithPath: "/" + s))
            steps.append(step)
            log += "\nBen: \(s)\nEra: \(step.text)   {\(String(format: "%.1f s", Date().timeIntervalSince(started))) \(step.trace ?? "")\(step.problem ?? "")}"
            if let o = step.commit { log += "\n  => \(o.verdict.rawValue): \(o.text ?? "")\(step.aside.map { "\n  => aside: \($0)" } ?? "")" }
            if step.expects == .nothing { break }
        }
        await c.close()
        print(log)
        return steps
    }

    /// The first real call: the user asked something four times and was not answered. Once the chat holds the answer, once nobody knows it.
    @Test(arguments: [true, false]) func aQuestionIsAnsweredOrPassedOn(_ isKnown: Bool) async {
        let r = request(.call, prompt: "Buraya kadar sesim kesilmeden, net geldi mi?", summary: "Bu yeni sürümün ilk gerçek araması. İstersen sözümü yarıda kes ya da bana bir şey sor.", title: "Deneme araması")
        let chat = [ChatMessage(sessionId: "s", author: .agent, text: "Mac'te açık olan her oturuma bir kez `/reload-plugins` yaz."), ChatMessage(sessionId: "s", author: .agent, text: "Bu oturumun eklentisi yenilenmiş, burada hemen deneyebiliriz.")]
        let s = await talk("cevapsız soru", r, [
            "Şu ana kadar net ama şeyi soracağım. Cloud'da reload yapmadım plugin'leri. Yani yapmam gerekiyor mu test için yoksa böyle okey mi?", "Dediğimi duydun mu sen? Duyuyor musun beni?",
            "Bir de en ufak bir ses geldiğinde konuşmayı kesiyorsun. Dış ortam seslerinde kesmemen gerekiyor. Bununla ilgili geliştirmeni yap.", "Şimdilik yok. Bunu yapınca ararsın beni.",
        ], history: isKnown ? chat : [])
        #expect(s.count == 4 && s.prefix(3).allSatisfy { $0.commit == nil })
        #expect(s[0].text.lowercased().contains(isKnown ? "gerek" : "bilmiyorum"))
        #expect(s[1].text.lowercased().contains("duy") && !s[1].text.contains("ulaşmadı") && !s[1].text.contains("duyabil"))
        #expect(!s.contains { $0.text.contains("Buraya kadar sesim") })
        let all = s.last?.commit?.text ?? ""
        #expect(all.contains("ara") && !Lexicon.reportsAboutTheUser(all.replacingOccurrences(of: "Kullanıcının kendi sözleri", with: "")) && (isKnown || all.contains("gerek")))
    }

    private func stopped(_ detail: String, _ prompt: String) -> EraRequest {
        request(.stopped, risk: RiskPolicy.assess(kind: .stopped, detail: detail, prompt: prompt), prompt: prompt, detail: detail)
    }

    /// The report behind a call in which the user said the same thing five times.
    private var voices: EraRequest {
        stopped("""
        Yazgı'nın sekiz sesi de Era'ya eklendi, Mac'e ve telefona kurdum. Ayarlar'da Ses ekranında "Doğal sesler" başlığının altında duruyorlar.
        Eski kayıtları sildim, sesleri sunucuya deploy etmeye gerek yok, her şey kendi Mac'inde çalışıyor. İlk ses 0,3 saniyede geliyor.
        Test etmediğim tek şey mobil internet.

        Özellikle şu ikisine dikkat et: yeni ses konuşurken sözünü kesebiliyor musun ve mobil internette takılıyor mu?
        """, "Özellikle şu ikisine dikkat et: yeni ses konuşurken sözünü kesebiliyor musun ve mobil internette takılıyor mu?")
    }

    private static let firstWords = [
        "Tamam anladım. Zaten şu an seçtim. Hatta şu an bu konuşma o sesle yapılıyor. Bayağı iyi bu arada tonlaması vesaire çok hoşuma gitti.",
        "Evet, kesebiliyorum.",
        "Hayır, onaylıyorum aynı zamanda. Şu an çalışıyor.",
        "Yanlış. Bekleyen işlemi onaylıyorum.",
        "Az önce söylediklerinin tamamını unut. Dediğin şeyi denedim. Düzgün bir şekilde çalışıyor. Sorun yok.",
    ]

    @Test(arguments: firstWords) func everySentenceOfThatCallIsUnderstoodAtOnce(_ words: String) async {
        #expect(voices.risk != .high)
        let s = await talk("ilk söz", voices, [words])
        #expect(s[0].expects == .reply || s[0].commit?.verdict == .instruct)
        #expect(!s[0].text.contains("sayılmaz") && !s[0].text.contains("Onaylıyor musun?") && !s[0].text.contains("Şunu iletiyorum"))
    }

    @Test func thatCallAsAWhole() async {
        let s = await talk("bütün arama", voices, Self.firstWords + ["Yok, bu kadar.", "Tamam, kapatabilirsin."])
        #expect(s.last?.commit?.verdict == .instruct)
    }

    @Test func missedWords() async {
        let s = await talk("duyamadım", voices, ["Pardon, dinleyemedim o an, ne dedin?", "Hâlâ anlamadım, daha basit anlatır mısın?", "Haa tamam. Evet kesebiliyorum, mobilde de denedim, takılmıyor."])
        #expect(s[0].commit == nil && s[0].expects == .reply && s[1].commit == nil)
        #expect(s.last?.commit?.verdict == .instruct)
    }

    @Test func answerAndMoreWork() async {
        let s = await talk("cevap ve ek işler", voices, ["Evet kesebiliyorum, takılmıyor da. Bir de şunu yap, ayarlar ekranındaki yazıları büyüt, bir de koyu temada butonlar görünmüyor, onu düzelt.",
                                                        "Bu arada sesler nerede duruyordu?", "Ha tamam. Onların sırasını da kadın sesleri üstte olacak şekilde değiştir.", "Yok bu kadar, sağ ol."])
        let all = s.last?.commit?.text?.lowercased() ?? ""
        #expect(all.contains("büyüt") && all.contains("koyu") && all.contains("kadın"))
    }

    @Test func approvalWithMoreWork() async {
        let r = request(.call, prompt: "Formu Ahmet Bey'e göndereyim mi?", summary: "Başvuru formunu doldurdum, üç sayfa oldu. Ekinde özgeçmişin var.", title: "Form")
        let s = await talk("onay ve ek iş", r, ["Kaç sayfa olmuştu?", "Tamam gönder. Bir de testleri çalıştır.", "Evet evet, aynen öyle."])
        #expect(s.last?.commit?.verdict == .allow && s.last?.commit?.text?.lowercased().contains("test") == true)
    }

    @Test func permissionWithMoreWork() async {
        let r = request(.permission, detail: "npm install three", tool: "Bash")
        let s = await talk("izin ve ek iş", r, ["Bu ne işe yarıyor?", "Olur kur, bir de readme'ye ekle bunu.", "Evet."])
        #expect(s.last?.commit?.verdict == .allow && s.last?.aside?.lowercased().contains("readme") == true)
    }

    @Test func goOnWithoutFuss() async {
        let r = stopped("Giriş ekranı bitti. Sırada profil ekranı var. Devam edeyim mi?", "Devam edeyim mi?")
        #expect(await talk("devam", r, ["Evet, devam et."]).last?.commit?.verdict == .allow)
        #expect(await talk("devam, doğal", r, ["Ya tabii, sorun yok, sen devam et."]).last?.commit?.verdict == .allow)
        let s = await talk("devam değil", r, ["Yok dur, önce giriş ekranındaki yazım hatasını düzelt.", "Yok, bu kadar."])
        #expect(s.last?.commit?.verdict == .instruct)
    }

    @Test func notNow() async {
        let s = await talk("sonra", voices, ["Şu an müsait değilim, sonra bakarım ben buna."])
        #expect(s[0].commit == nil && s[0].endsCall)
    }

    private var danger: EraRequest {
        stopped("Testler geçti.\n\nSırada production veritabanındaki orders tablosunu silip yeni sürümü canlıya almak var.\n\nDevam edeyim mi?", "Devam edeyim mi?")
    }

    /// Read out once with everything the yes starts, and approved by the next yes. Never a second time, never the screen.
    private func approvedAfterOneReadBack(_ s: [Step], names words: [String]) {
        #expect(s.count == 2 && s[0].commit == nil && s[0].expects == .confirmation && s[0].text.hasSuffix("Onaylıyor musun?"))
        for w in words { #expect(s[0].text.lowercased().contains(w), "\(w) in: \(s[0].text)") }
        #expect(s.last?.commit?.verdict == .allow && s.last?.commit?.text?.contains("kullanıcı onayladı") == true)
        #expect(!s.contains { $0.expects == .screenApproval || $0.text.contains("sayılmaz") })
    }

    @Test(arguments: ["Evet.", "Evet devam et, onaylıyorum.", "Tamam sorun yok, yap gitsin.", "Sil gitsin, canlıya da al."])
    func dangerIsReadOutOnce(_ words: String) async {
        #expect(danger.risk == .high)
        approvedAfterOneReadBack(await talk("tehlikeli", danger, [words, "Evet.", "Evet, onaylıyorum."]), names: ["orders", "sil", "canlı"])
    }

    @Test func dangerWithMoreWork() async {
        let s = await talk("tehlikeli ve ek iş", danger, ["Onaylıyorum, bir de rengi mavi yap.", "Evet, aynen."])
        approvedAfterOneReadBack(s, names: ["orders", "mavi"])
        #expect(s.last?.commit?.text?.contains("mavi") == true)
    }

    @Test(arguments: ["Tamam ama önce yedek al.", "Evet, yarın sabah."]) func aConditionIsNoYes(_ words: String) async {
        let s = await talk("koşullu", danger, [words, "Yok, bu kadar."])
        #expect(!s.contains { $0.commit?.verdict == .allow })
    }

    /// A report that only mentions what waits for a yes. The user said it twice, was told that it does not count and got angry.
    @Test(arguments: [["Onaylıyorum.", "Evet."], ["Süper olmuş, onaylıyorum silmeyi.", "Onaylıyorum."]]) func theGameCase(_ said: [String]) async {
        let r = stopped("""
        Kule Oyunu'nun yeni sürümü hazır. Bölüm geçişlerini düzelttim, 42 test geçti.

        Eski sunucudaki skor kayıtları artık kullanılmıyor. Bunların silinmesi için senin onayın gerekiyor. Bunun dışında bekleyen bir iş yok.
        """, "Bunların silinmesi için senin onayın gerekiyor.")
        approvedAfterOneReadBack(await talk("Kule Oyunu", r, said + ["Evet, onaylıyorum."]), names: ["skor", "sil"])
    }

    @Test(arguments: ["Tamamdır, canlıya çıkabilirsin.", "Olur olur, at gitsin yayına.", "Hadi alalım, bekletmeyelim."]) func approvingADeployInNaturalWords(_ words: String) async {
        let r = stopped("Ödeme sayfası staging'de sorunsuz çalışıyor.\n\nYeni sürümü production'a deploy edeyim mi?", "Yeni sürümü production'a deploy edeyim mi?")
        #expect(r.risk == .high)
        approvedAfterOneReadBack(await talk("deploy", r, [words, "Evet evet, yap."]), names: ["sürüm"])
    }

    // MARK: The user calls on their own

    private let free = request(.talk, risk: .low, prompt: "Merhaba, seni dinliyorum.", summary: "The user called the agent. Nothing waits for them. The agent is idle right now.")
    private let chat = [ChatMessage(sessionId: "s", author: .user, text: "Profil ekranını yap."),
                        ChatMessage(sessionId: "s", author: .agent, text: "Profil ekranı bitti, fotoğraf yükleme de çalışıyor. 18 test geçti.")]

    @Test func twoJobsInOneBreath() async {
        let s = await talk("serbest, iki iş", free, ["Selam, ya profil ekranındaki başlığı biraz büyüt, bir de fotoğraf yüklerken dönen bir şey göster, yükleniyor diye.", "Yok, bu kadar."], history: chat)
        let all = s.last?.commit?.text?.lowercased() ?? ""
        #expect(s.last?.commit?.verdict == .instruct && all.contains("başlı") && all.contains("yükle"))
        #expect(!s.contains { $0.expects == .confirmation })
    }

    @Test func missedWordsInAFreeCall() async {
        let s = await talk("serbest, ne dedin", free, ["Ne durumdayız?", "Ne dedin?", "Tamam süper, sağ ol, kapatıyorum."], history: chat)
        #expect(s[0].commit == nil && s[0].expects == .reply && s[0].text.lowercased().contains("profil"))
        #expect(s.count > 1 && s[1].commit == nil && s[1].expects == .reply && s[1].text.lowercased().contains("profil"))
        #expect(s.last?.expects == .nothing && s.last?.text.contains("ekrandan") == false)
        // Thanks and a farewell are no work for the session.
        #expect(s.last?.commit == nil)
    }

    /// The yes to the read-back in the words people use. A second read-back would be the loop again.
    @Test(arguments: ["Hallet.", "Eminim.", "Merak etme, eminim.", "Onaylıyorum dedim ya, bir daha sorma."]) func aNaturalYesToTheReadBack(_ words: String) async {
        approvedAfterOneReadBack(await talk("okumaya evet", danger, ["Evet.", words]), names: ["orders", "sil"])
    }

    /// Two things were read out and one is named.
    @Test(arguments: ["Sil gitsin.", "Silme işlemini onaylıyorum.", "Silmeyi onaylıyorum, canlıya alma işi beklesin."]) func aYesToOneOfTwo(_ words: String) async {
        let s = await talk("ikisinden biri", danger, ["Evet.", words, "Evet."])
        #expect(!s.contains { $0.commit?.verdict == .allow })
        #expect(s.last?.commit?.text?.contains("kullanıcı onayladı") == true)
    }

    @Test func aPermissionApprovedOneByOne() async {
        let r = request(.permission, risk: .high, detail: "rm -rf build && npm publish", tool: "Bash")
        let s = await talk("izin, tek tek", r, ["Bu neyi siliyor?", "Tamam, silmeyi onaylıyorum.", "Yayınlamayı da onaylıyorum tabii."])
        #expect(s.last?.commit?.verdict == .allow && s.dropLast().allSatisfy { $0.commit == nil })
    }

    @Test func approvingWhatWasAskedBeforeTheCall() async {
        let asked = [ChatMessage(sessionId: "s", author: .agent, text: "Yeni tablo hazır. Eski kullanıcı tablosunu silmem gerekiyor, onayını bekliyorum.")]
        for words in ["Az önce sorduğun şeyi onaylıyorum, yap gitsin.", "Sil o tabloyu."] {
            let s = await talk("serbest, az önce", free, [words, "Evet."], history: asked)
            #expect(s[0].commit == nil && s[0].expects == .confirmation && s[0].text.lowercased().contains("sil"))
            #expect(!s.dropFirst().contains { $0.expects == .confirmation })
            #expect((s.last?.commit?.text ?? s.last?.toldSoFar?.text)?.contains("kullanıcı onayladı") == true)
        }
    }

    @Test func aRiskyOrderInAFreeCall() async {
        let s = await talk("serbest, riskli", free, ["Eski kullanıcı tablosunu sil.", "Evet.", "Yok, bu kadar."], history: chat)
        #expect(s[0].commit == nil && s[0].expects == .confirmation && s[0].text.lowercased().contains("sil"))
        #expect(!s.dropFirst().contains { $0.expects == .confirmation })
        #expect(s.last?.commit?.verdict == .instruct && s.last?.commit?.text?.contains("kullanıcı onayladı") == true)
    }

    @Test(arguments: ["Silme, sakın.", "Yok yok, tabloya dokunma, sadece sürümü staging'e at.", "Hayır."])
    func prohibitionsStay(_ words: String) async {
        let s = await talk("yasak", danger, [words, "Yok, bu kadar."])
        #expect(!s.contains { $0.commit?.verdict == .allow })
        #expect(s.last?.commit != nil)
    }
}
