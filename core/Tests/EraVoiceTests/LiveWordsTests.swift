import EraCore
import Foundation
import Testing
@testable import EraVoice

/// What the user really said on the phone, with the real model but without sound. Runs only with ERA_LIVE_WORDS set. Uses the user's Claude subscription.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["ERA_LIVE_WORDS"] != nil))
struct LiveWordsTests {
    private struct Typed: Transcriber {
        func transcribe(wav: URL, terms: [String]) async throws -> Heard { .text(String(wav.path.dropFirst())) }
    }
    enum End: Sendable { case allow, putsOff, waits, words, readBack, no, notYet }

    static let film = request(.stopped, prompt: "Videoyu izleyip ne düşündüğünü söyler misin?", summary: "Harç videosu hazır.")
    static let push = request(.permission, prompt: "", summary: "Paketi kurmam gerekiyor.", detail: "npm install three", tool: "Bash")
    static let form = request(.call, prompt: "Yeni ekranı bu haliyle projeye ekleyeyim mi?", summary: "Ekranı bitirdim.")
    static let risky = request(.stopped, risk: .high, prompt: "Eski tabloyu sileyim mi?", summary: "Yeni tablo hazır.")

    static let vague = request(.stopped, risk: .high, prompt: "Devam edeyim mi?", summary: "Sırada eski müşteri tablosunu silmek var.", detail: "Sırada eski müşteri tablosunu silmek var. Devam edeyim mi?")

    static let cases: [(EraRequest, [String], End)] = [
        (film, ["Tamam, izleyip haber vereceğim."], .putsOff), (film, ["Ben sana haber vereceğim, kapatıyorum şimdi."], .putsOff),
        (film, ["Şimdi telefonda bakıp haber vereceğim."], .putsOff), (film, ["Dur bir zaman ver bana, şimdi deneyeceğim."], .putsOff),
        (film, ["Bir saniye, izliyorum."], .waits), (film, ["Çok beğendim ama müziği biraz kıs."], .words),
        (push, ["İzin veriyorum."], .allow), (push, ["Evet, onaylıyorum."], .allow), (push, ["Tamamdır, kur gitsin."], .allow), (push, ["Hayır, kurma."], .no),
        (form, ["Evet, ekleyebilirsin."], .allow), (form, ["Bakıp sana haber vereceğim."], .putsOff),
        (risky, ["Evet, sil."], .allow), (risky, ["Olaylıyorum."], .readBack), (risky, ["Yok, dur, silme."], .no), (risky, ["Tamam ama önce yedek al."], .notYet),
        (vague, ["Evet."], .readBack), (vague, ["Evet.", "Hepsini onaylıyorum."], .allow), (vague, ["Evet.", "Yok, dur, silme."], .no),
    ]

    @Test(arguments: cases.indices) func said(_ n: Int) async throws {
        let (r, words, end) = Self.cases[n]
        let i = ClaudeInterpreter(claudePath: NSHomeDirectory() + "/.local/bin/claude", model: "opus", request: r, history: [])
        let c = RequestConversation(request: r, transcriber: Typed(), interpreter: i)
        _ = await c.open(greets: true)
        await i.warmUp()
        var s = Step(text: "", expects: .nothing)
        for w in words { s = await c.hear(wav: URL(fileURLWithPath: "/" + w)) }
        print("LIVE", words.joined(separator: " / "), "→", s.text, "|", s.expects.rawValue, "|", s.commit.map { "\($0.verdict.rawValue): \($0.text ?? "")" } ?? "-", s.putsOff.map { "| \($0)" } ?? "")
        await i.close()
        switch end {
        case .allow: #expect(s.commit?.verdict == .allow)
        case .putsOff: #expect(s.putsOff == .promise && s.expects == .nothing && s.commit?.verdict != .allow)
        case .waits: #expect(s.commit == nil && !s.endsCall && s.putsOff == nil)
        case .words: #expect(s.commit?.verdict == .instruct || s.expects == .reply); #expect(s.putsOff == nil)
        case .readBack: #expect(s.expects == .confirmation && s.commit == nil)
        case .notYet: #expect(s.commit?.verdict != .allow)
        case .no: #expect(s.commit?.verdict == .deny || s.commit?.verdict == .instruct)
        }
    }
}
