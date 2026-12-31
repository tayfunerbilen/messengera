import EraCore
import Foundation
import Testing
@testable import EraVoice

@Suite struct YesNoTests {
    @Test(arguments: ["Evet.", "evet", "EVET", "Onaylıyorum.", "Evet, onaylıyorum, gönder.", "Tamam.", "Evet evet.", "Aynen öyle.", "Olur, devam et.", "Evet lütfen.", "Tamamdır hocam", "Doğru."])
    func yes(_ s: String) { #expect(YesNo.match(s) == .yes) }

    @Test(arguments: ["Hayır.", "Hayır, istemiyorum.", "Onaylamıyorum.", "Yok, vazgeçtim.", "İptal.", "Yanlış.", "Cancel", "Vazgeç"])
    func no(_ s: String) { #expect(YesNo.match(s) == .no) }

    @Test(arguments: [
        "Evet ama önce rengi mavi yap.", "Tamam ama önce rengi mavi yap.", "Hayır, sakın silme.", "Evet, silme.", "Evet hayır.", "Evet mi?", "Evet, sonra da push et.", "Evet testler geçerse.", "Gönder.", "Yap.", "",
        "Onaylamıyorum evet", "Tamam değil.", "Hayır onaylıyorum.", "Evet, sil.", "Bekle.", "evet production'a at", "evet onaylıyorum gönder ama yarın", "Teşekkürler.", "Hayır, hepsini sil", "Vazgeçme, hemen gönder",
    ]) func other(_ s: String) { #expect(YesNo.match(s) == .other, "\(s)") }

    @Test func verbsNeedTheReadBack() {
        #expect(YesNo.match("Evet, commit at.", about: "Commit atmama izin veriyorsun.") == .yes)
        #expect(YesNo.match("Evet, push et.", about: "Commit atmama izin veriyorsun.") == .other)
        #expect(YesNo.match("Evet, sil.", about: "Dosyaları siliyorum.") == .yes)
        #expect(YesNo.match("Evet, silme.", about: "Dosyaları siliyorum.") == .other)
        #expect(YesNo.match("Evet, sil.", about: "Şunu iletiyorum: Dosyaları silme.") == .other)
        #expect(YesNo.match("Hayır, sakın silme.", about: "Eski dosyaları siliyorum.") == .no)
        #expect(YesNo.match("Hayır, kaydetme.", about: "Değişiklikleri kaydediyorum.") == .no)
        // More than a no: something else is forbidden, or nothing was refused.
        #expect(YesNo.match("Hayır, sakın silme.", about: "Değişiklikleri kaydediyorum.") == .other)
        #expect(YesNo.match("Hayır, silme.", about: "Şunu iletiyorum: Dosyaları silme.") == .other)
        #expect(YesNo.match("Sakın silme.", about: "Dosyaları siliyorum.") == .other)
        #expect(YesNo.match("Onaylamıyorum, bekle.") == .other)
    }
}

@Suite struct LexiconTests {
    @Test(arguments: ["Sakın silme.", "Gönderme.", "Production'a alma.", "Onaylamıyorum.", "Dur bekle.", "Hayır.", "Yapmasın.", "Etmeyin.", "Silmeyelim.", "Bekle.", "Silme, onaylamıyorum.", "Silme işlemini yapma.", "Silme, işlemi durdur."])
    func negative(_ s: String) { #expect(Lexicon.hasNegation(s)) }
    @Test(arguments: ["Tamam.", "Evet, onaylıyorum, gönder.", "Uygulama güzel.", "Devam et.", "Ödeme tamam.", "Hadi alalım, bekletmeyelim.", "Vakit kaybetmeyelim, başla.", "Silme işlemini onaylıyorum.", "Silme onayı veriyorum."])
    func positive(_ s: String) { #expect(!Lexicon.hasNegation(s)) }
}

@Suite struct ConditionTests {
    @Test(arguments: ["Testler geçerse.", "Yedek alırsan.", "Bittiyse yap.", "Çalışıyorsa gönder.", "Yedek varsa sil.", "Hata yoksa.", "Olmazsa bırak.", "Önce yedek al.", "Daha önce yedek al.", "Az sonra yap."])
    func conditions(_ s: String) { #expect(Lexicon.hasCondition(s), "\(s)") }
    @Test(arguments: ["İstersen gönder.", "Evet, gönder.", "Kısa olsun.", "Masa görseli güzel.", "Az önce sorduğun şeyi onaylıyorum.", "Biraz önceki işi yap.", "Daha önce sorduğunu yap."])
    func none(_ s: String) { #expect(!Lexicon.hasCondition(s), "\(s)") }
}

@Suite struct ChoiceMatcherTests {
    let two = [Choice(id: "a", label: "Mavi"), Choice(id: "b", label: "Koyu yeşil")]
    @Test func exact() {
        #expect(ChoiceMatcher.exact("Birinci seçenek olsun.", choices: two) == 0)
        #expect(ChoiceMatcher.exact("İkincisi.", choices: two) == 1)
        #expect(ChoiceMatcher.exact("Koyu yeşil olsun.", choices: two) == 1)
        #expect(ChoiceMatcher.exact("mavi", choices: two) == 0)
        #expect(ChoiceMatcher.exact("Üçüncü.", choices: two) == nil)
        #expect(ChoiceMatcher.exact("Mavi olmasın.", choices: two) == nil)
        #expect(ChoiceMatcher.exact("Birinci ama daha büyük.", choices: two) == nil)
        #expect(ChoiceMatcher.exact("Yeşil.", choices: two) == nil)
    }
    @Test func images() {
        #expect(ChoiceMatcher.imageNumber("İki numaralı görseldeki butonu büyüt.") == 2)
        #expect(ChoiceMatcher.imageNumber("2 numaralı fotoğraftaki butonu büyüt.") == 2)
        #expect(ChoiceMatcher.imageNumber("Üçüncü resim güzel.") == 3)
        #expect(ChoiceMatcher.imageNumber("Bir buton ekle.") == nil)
        #expect(ChoiceMatcher.ordinalsMentioned("İkinci görseldeki gibi birinci olsun.") == [0])
    }
}

@Suite struct TranscriptTests {
    private func judge(_ s: String) -> Heard { WhisperTranscriber.judge(s, prompt: WhisperTranscriber.vocabulary) }

    @Test(arguments: ["Alt yazıyı aç.", "Abone ol'a bas.", "Beğen butonunu büyüt."])
    func wordsAboutTheScreenAreNoSubtitles(_ said: String) {
        #expect(WhisperTranscriber.judge(said, prompt: "") == .text(said))
    }

    @Test(arguments: [
        "Altyazı M.K.", " Altyazı M.K.\n", "İzlediğiniz için teşekkürler.", "Abone olmayı unutmayın.", "[Müzik]", "Teşekkür ederim.", "Yazılımcı konuşuyor.", "Commit'i, commit'ler, push, build, branch'i",
        "Evet evet evet evet evet evet evet", "Bir sonraki videoda görüşmek üzere.",
    ]) func untrusted(_ s: String) { #expect(judge(s) == .unclear, "\(s)") }

    @Test func empty() { #expect(judge("  \n") == .silence) }

    /// Primed with a name, Whisper hears a short "evet" as that name. A name that was really said stays,
    /// also when the second run breaks off.
    @Test(arguments: [("Evet.", "Evet."), ("Hayır.", "Hayır."), ("Mehmet", "Mehmet."), ("Müzik", "Mehmet."), ("[Müzik]", "Mehmet."), ("'; exit 1; '", "Mehmet.")])
    func aNameInsteadOfAnAnswer(withoutTerms: String, expected: String) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("era-whisper-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let whisper = folder.appendingPathComponent("whisper"), wav = folder.appendingPathComponent("a.wav")
        try "#!/bin/sh\ncase \"$*\" in *Mehmet*) echo 'Mehmet.';; *) echo '\(withoutTerms)';; esac\n".write(to: whisper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: whisper.path)
        try Wave.write((0..<16_000).map { $0 % 40 < 20 ? 8_000 : -8_000 }, to: wav)
        let heard = try await WhisperTranscriber(whisperPath: whisper.path, modelPath: "m").transcribe(wav: wav, terms: ["Mehmet", "Bey'e"])
        #expect(heard == .text(expected))
    }

    @Test(arguments: ["Evet.", "Pull request aç ama merge etme.", "Evet, teşekkür ederim.", "Deploy et.", "Push, build."])
    func trusted(_ s: String) { #expect(judge(s) == .text(s)) }

    @Test func terms() {
        let fix = { WhisperTranscriber.repairTerms($0) }
        #expect(fix("Komiti push etme.") == "Commit'i push etme.")
        #expect(fix("Son komit'i geri al.") == "Son commit'i geri al.")
        #expect(fix("Komit at.") == "Commit at.")
        #expect(fix("Komite at.") == "Commit at.")
        #expect(fix("Komite toplantısı var.") == "Komite toplantısı var.")
        #expect(fix("Önce buyult al.") == "Önce build al.")
        #expect(fix("Komitleri puş et.") == "Commit'leri push et.")
    }

    @Test func vocabularyFromRequest() {
        let r = request(.call, prompt: "Formu Ahmet Bey'e göndereyim mi?", summary: "Checkout ekranını HomeView.swift içinde bitirdim. Anahtar sk1234567890abcdef99.")
        let terms = Vocabulary.terms(for: r)
        #expect(terms.contains("Ahmet"))
        #expect(terms.contains("HomeView.swift"))
        #expect(!terms.contains { $0.hasPrefix("sk1234") })
        #expect(terms.count <= 14)
    }

    @Test func silenceIsFoundWithoutWhisper() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("era-test-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try Wave.write((0..<16000).map { Int16($0 % 7) }, to: url)
        #expect(try await WhisperTranscriber(whisperPath: "/nonexistent", modelPath: "").transcribe(wav: url, terms: []) == .silence)
        try Wave.write((0..<16000).map { Int16(3000 * sin(Double($0) / 8)) }, to: url)
        #expect(try Wave.hasSpeech(url))
        await #expect(throws: (any Error).self) { try await WhisperTranscriber(whisperPath: "/nonexistent", modelPath: "").transcribe(wav: url, terms: []) }
        try Data("junk".utf8).write(to: url)
        #expect(throws: (any Error).self) { try Wave.hasSpeech(url) }
    }

    @Test func manyShortProgramsAllReturn() async throws {
        try await withThrowingTaskGroup(of: String.self) { group in
            for i in 0..<60 { group.addTask { try await Tool.run("/bin/echo", ["\(i)"], timeout: 10) } }
            var seen = 0
            for try await _ in group { seen += 1 }
            #expect(seen == 60)
        }
    }

    @Test func slowProgramsAreStopped() async {
        let start = Date()
        await #expect(throws: (any Error).self) { try await Tool.run("/bin/sleep", ["20"], timeout: 0.3) }
        #expect(Date().timeIntervalSince(start) < 5)
    }
}

@Suite struct QuestionDetectorTests {
    @Test(arguments: [
        "Testler geçti. Commit atayım mı?", "İki yol var:\n\n1. SQLite\n2. Postgres\n\nHangisini tercih edersin?", "Hangisini istersin?\n\n- Mavi\n- Yeşil", "Should I push this to main?",
        "Planı yazdım. Onayını bekliyorum.", "Onaylarsan migration'ı çalıştırıyorum.", "Let me know which option you prefer.", "I'm waiting for your approval before deleting the table.",
        "Dosyaları sileyim mi, yoksa arşivleyeyim mi?\n\nBaşka bir şey olursa haber ver.", "**Bu şekilde devam edeyim mi?**", "Formu doldurdum, göndermem için onayın gerekiyor.", "Do you want me to run the migration now? It takes about a minute.",
    ]) func asks(_ s: String) { #expect(QuestionDetector.needsAnswer(s), "\(s)") }

    @Test(arguments: [
        "", "Bitti. 12 test geçti.", "Hepsi hazır. Başka bir şey var mı?", "Tamamlandı. Yardımcı olabileceğim başka bir konu var mı?", "Done. Let me know if you need anything else.", "All tests pass. Anything else?",
        "İstersen testleri de ekleyebilirim.", "Bir sorun olursa haber ver.", "Neden yavaştı? Çünkü her istekte dosya okunuyordu.", "Is there anything else you'd like me to do?", "If you'd like, I can also add tests.",
        "Soru şuydu: neden çöküyor?\n\nNull kontrolü eklendi ve sorun çözüldü.\n\nTestler geçti.", "```\nread -p 'Devam?' x\n```\nBetik hazır.", "Sorun giderildi. İstersen README'yi de güncelleyeyim mi?", "Kolay gelsin!", "Sorun geçince buraya yazarsan devam ederim.", "Kullanım sınırına takıldım.", "Claude oturumu kapanmış, bilgisayarda yeniden giriş yapman gerekiyor.", "Would you like me to also update the docs?",
    ]) func doesNotAsk(_ s: String) { #expect(!QuestionDetector.needsAnswer(s), "\(s)") }
}
