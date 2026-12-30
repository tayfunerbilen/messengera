import EraCore
import Foundation
import Testing
@testable import EraMessenger

private func request(kind: RequestKind = .call, risk: Risk = .medium, title: String = "Form gönderilecek", summary: String = "Formu doldurdum.", prompt: String = "Göndereyim mi?",
                     detail: String? = nil, choices: [Choice] = [], questions: [Question] = []) -> EraRequest {
    EraRequest(id: "r", sessionId: "s", sessionName: "S", kind: kind, risk: risk, title: title, summary: summary, prompt: prompt, detail: detail,
               choices: choices, questions: questions, createdAt: 1, expiresAt: .max)
}

/// The bubble of a question says everything once and hides nothing.
@Suite struct QuestionWordsTests {
    typealias Line = QuestionWords.Line

    /// The Mac writes the message as summary and prompt.
    private func lines(_ r: EraRequest) -> [Line] { QuestionWords(r, message: r.summary + "\n\n" + r.prompt).lines }

    @Test func theQuestionStandsOnceRightAboveTheButtons() {
        let r = request(detail: "Alıcı: a@b.com")
        let expected = [Line(kind: .text, text: "Formu doldurdum."), Line(kind: .detail, text: "Alıcı: a@b.com"), Line(kind: .question, text: "Göndereyim mi?")]
        #expect(lines(r) == expected)
        #expect(QuestionWords(r).lines == expected, "the same without a message")
        #expect(QuestionWords(r, message: "Göndereyim mi? Yarın kapanıyor.").lines.map(\.kind) == [.text, .detail], "already asked in the middle")
    }

    @Test func aDangerousActionIsAlwaysSpelledOut() {
        let r = request(kind: .permission, risk: .high, title: "Build adlı öğeyi silmek istiyor", summary: "", prompt: "İzin veriyor musun?", detail: "rm -rf build")
        #expect(lines(r).map(\.text) == ["Build adlı öğeyi silmek istiyor", "rm -rf build", "İzin veriyor musun?", "Bu geri alınamaz."])
        #expect(QuestionWords(r, message: "Bir şey").lines.map(\.kind) == [.title, .text, .detail, .question, .warning])
    }

    @Test func aPermissionNamesItsActionButNoEmptyTitle() {
        #expect(lines(request(kind: .permission, title: "Paket kurmak istiyor")).first == Line(kind: .title, text: "Paket kurmak istiyor"))
        #expect(lines(request(kind: .permission, title: "İzin isteği")).first?.kind == .text)
        #expect(lines(request()).first?.kind == .text)
        #expect(lines(request(kind: .permission, title: "Göndereyim mi?")).map(\.kind) == [.text, .question], "the title is the question")
    }

    @Test func theLastMessageOfASessionIsNotRepeated() {
        let words = QuestionWords(request(kind: .stopped, summary: "Bitti. Göndereyim mi?", detail: "## Bitti.\n\n**Göndereyim mi?**"), message: "Bitti. Göndereyim mi?\n\nGöndereyim mi?")
        #expect(words.lines.map(\.kind) == [.detail, .question] && words.detailAsks && words.unshortened.map(\.kind) == [.detail])
        #expect(words.all == "## Bitti.\n\n**Göndereyim mi?**")
        // An error text does not contain what the phone asks, so nothing is dropped.
        let failed = request(kind: .stopped, summary: "Bağlantı koptu.", prompt: "Yazarsan devam ederim.", detail: "ECONNRESET")
        #expect(lines(failed).map(\.text) == ["Bağlantı koptu.", "ECONNRESET", "Yazarsan devam ederim."])
    }

    /// What Claude wrote before its question is in the chat already. The call screen stands alone, so it shows everything.
    @Test func whatTheChatShowsIsNotRepeated() {
        var r = request(kind: .stopped, summary: "Baktım. Göndereyim mi?", detail: "Baktım.\n\nForm hazır.\n\nGöndereyim mi?")
        r.newDetail = "Form hazır.\n\nGöndereyim mi?"
        #expect(QuestionWords(r, message: "Baktım. Göndereyim mi?\n\nGöndereyim mi?").unshortened == [Line(kind: .detail, text: "Form hazır.\n\nGöndereyim mi?")])
        #expect(QuestionWords(r, isInChat: false).unshortened == [Line(kind: .detail, text: r.detail!)])
        #expect(r.computeActionHash() == r.actionHash, "the decision is about the whole answer")
        // Everything was sent before a small model found out that Claude waits.
        r.newDetail = ""
        #expect(QuestionWords(r, message: "Baktım.").lines == [Line(kind: .question, text: "Göndereyim mi?")])
    }

    @Test func aFormAsksAboveItsAnswers() {
        let q = [Question(id: "Göndereyim mi?", choices: [Choice(id: "1", label: "A")]), Question(id: "Ne zaman?", choices: [Choice(id: "2", label: "B")])]
        #expect(lines(request(kind: .question, questions: q)).map(\.text) == ["Formu doldurdum."])
        #expect(lines(request(kind: .question, questions: [q[0]])).map(\.kind) == [.text, .question])
    }

    /// The plugin sends all questions as the prompt, too.
    @Test(arguments: ["Göndereyim mi?\nNe zaman?", "Göndereyim mi?\nNe za…", ""]) func aFormDoesNotRepeatItsQuestions(prompt: String) {
        let q = [Question(id: "Göndereyim mi?", choices: [Choice(id: "1", label: "A")]), Question(id: "Ne zaman?", choices: [Choice(id: "2", label: "B")])]
        #expect(lines(request(kind: .question, prompt: prompt, questions: q)).map(\.text) == ["Formu doldurdum."])
        #expect(lines(request(kind: .question, summary: "", prompt: prompt, questions: q)).isEmpty)
        #expect(lines(request(kind: .question, summary: "Formu doldurdum. Göndereyim mi? Ne zaman?", prompt: prompt, questions: q)).map(\.text) == ["Formu doldurdum."])
        #expect(lines(request(kind: .question, prompt: prompt + "\nBir de şunu oku.", questions: q)).map(\.kind) == [.text, .question], "something else is not lost")
    }

    @Test func thereIsAlwaysSomethingToRead() {
        #expect(QuestionWords(request(title: "Onay", summary: "", prompt: "")).lines == [Line(kind: .question, text: "Onay")])
    }

    // MARK: Buttons

    @Test func oneQuestionWithOneAnswerNeedsOneTap() {
        let a = Choice(id: "1", label: "A"), b = Choice(id: "2", label: "B")
        let one = request(kind: .question, questions: [Question(id: "?", choices: [a, b])])
        #expect(!one.needsForm && one.hasButtons && one.tapAnswers.map(\.answer) == [.form(["?": ["A"]]), .form(["?": ["B"]])])
        #expect(request(choices: [a]).tapAnswers.map(\.answer) == [.choice(a)])
        let many = request(kind: .question, questions: [Question(id: "?", choices: [a, b], allowsMultiple: true)])
        #expect(many.needsForm && many.hasButtons && many.tapAnswers.isEmpty)
        #expect(!request(kind: .question, questions: [Question(id: "?", choices: [])]).hasButtons, "only words can answer")
        #expect(request().hasButtons && !request(kind: .stopped, prompt: "Hangisi?").hasButtons)
    }
}

@Suite struct AgentTextTests {
    /// The parts that are drawn differently.
    private func marked(_ s: String, _ intent: InlinePresentationIntent) -> [String] {
        let a = AgentText.parsed(s)
        return a.runs.filter { $0.inlinePresentationIntent?.contains(intent) == true }.map { String(a[$0.range].characters) }
    }

    @Test func marksBecomeStyle() {
        let text = "## Özet\n\n- **Fatura:** `a_b` hazır\n  * iki\n1. üç\n```bash\nnpm run build -- **/*.ts\n# not\n```\nBitti."
        #expect(AgentText.plain(text) == "Özet\n\n• Fatura: a_b hazır\n  • iki\n1. üç\nnpm run build -- **/*.ts\n# not\nBitti.")
        #expect(marked(text, .stronglyEmphasized) == ["Özet", "Fatura:"])
        #expect(marked(text, .code) == ["a_b", "npm run build -- **/*.ts\n# not"])
        #expect(marked("## **Özet** ve `x`", .stronglyEmphasized) == ["Özet ve ", "x"])
        #expect(marked("**`foo` eksik**, (**bu** da). **Fatura**'yı", .stronglyEmphasized) == ["foo", " eksik", "bu", "Fatura"])
    }

    /// The user approves what stands there, so no path, command or address may change.
    @Test(arguments: [
        "rm -rf build/*.o ~/*.log komutunu çalıştırıp https://baska-adres.example/x adresine göndereyim mi?",
        "src/__init__.py ve a*b*c.txt", "rm -rf src/**/*.o lib/**/x **/*.log dist/** ~/a/** b/**/c", "cp **.env** x", "2 ** 3 ** 4", "***çok*** _az_ ~~yok~~",
        "-rf / sil", "#!/bin/sh", "*.log", "a ` b", "``", "****", "> alıntı", "| a | b |", "<b>x</b> \\*", "---", "* ", "#", "", "\n\n", "echo ``x`",
    ]) func everythingElseStays(text: String) {
        #expect(AgentText.plain(text) == text)
    }

    @Test func aCodeBlockLosesOnlyItsFence() {
        #expect(AgentText.plain("```\nrm `x`\n") == "rm `x`\n", "cut off by the Mac")
        #expect(AgentText.plain("```rm -rf /\nx\n```") == "rm -rf /\nx", "no name of a language")
        #expect(AgentText.plain("````\n```\n````") == "```")
        #expect(AgentText.plain("```rm -rf /```") == "rm -rf /")
    }

    @Test func anAddressLeadsWhereItSays() {
        let a = AgentText.styled("Bak: [banka.example](https://kotu.example/a?b=1), [**rapor**](https://www.iyi.example/r), [iyi.example/r](https://iyi.example/r).")
        #expect(a.runs.compactMap(\.link).map(\.absoluteString) == ["https://kotu.example/a?b=1", "https://www.iyi.example/r", "https://iyi.example/r"])
        #expect(String(a.characters) == "Bak: banka.example (kotu.example), rapor (iyi.example), iyi.example/r.")
    }

    @Test(arguments: [
        ("https://a.example/b?c=1.", ["https://a.example/b?c=1"]), ("(www.ornek.com.tr)", ["www.ornek.com.tr"]), ("ornek.com'a ve ali@ornek.com’a yaz", ["ornek.com", "ali@ornek.com"]),
        ("README.md, app.sh, main.rs ve Menu.ts", []), ("era://pair?x=1.2", []),
    ]) func onlyAddressesCanBeTapped(text: String, links: [String]) {
        for a in [AgentText.styled(text), AgentText.linked(text)] {
            #expect(a.runs.filter { $0.link != nil }.map { String(a[$0.range].characters) } == links)
            #expect(String(a.characters) == text)
        }
    }

    @Test(arguments: ["bash", "json", "diff", "html", "sql", "python", "swift", ""]) func coloursChangeNoCharacter(language: String) {
        for code in ["rm -rf \"$HOME/x\" 'a\\' && echo ${Y} \\\n  -f # son\n", "{\"a\": [1, \"b\\\"\", null], // x\n", "- a\n+ b\n@@ c\n\n", "<a href='x'>Mac'te</a><!-- y", "SELECT 'x' -- y", "def f(x): return f'{x}' + \"\"\"a\nb\"\"\"",
                     "let s = `a\n${b}` /* açık", "\"", "\\", "$", "é👩‍👩‍👧 'x", ""] {
            #expect(AgentText.plain("```\(language)\n\(code)\n```") == code)
            #expect(String(AgentText.styled("```\(language)\n\(code)\n```").characters) == code)
        }
    }

    @Test func aLongPlanIsFast() {
        let file = "```swift\n" + String(repeating: "    let x = try await load(\"dosya\", 12) // not\n", count: 600) + "```"
        let code = ContinuousClock().measure { _ = AgentText.styled(file) }
        print("CODE \(file.count) characters:", code)
        #expect(code < .milliseconds(100))
        let plan = String(repeating: "## Adım\n- **Dosya** `src/x.ts` için https://a.example/b bak ve değiştir.\n", count: 420)
        let time = ContinuousClock().measure { _ = AgentText.styled(plan) }
        let chat = ContinuousClock().measure { for _ in 0..<300 { _ = AgentText.styled(String(repeating: "Dosyaların çoğu değişmedi, **testler** geçti. ", count: 5)) } }
        print("AGENT TEXT \(plan.count) characters:", time, "chat:", chat)
        #expect(time < .milliseconds(500))
    }
}

@Suite struct ThreadLineTests {
    private func message(_ id: String, _ author: ChatMessage.Author, minute: Millis = 0, text: String = "?") -> ThreadItem {
        ThreadItem(id: id, kind: .message(ChatMessage(id: id, sessionId: "s", author: author, text: text, createdAt: minute * 60_000), card: nil))
    }

    @Test func whatOneSideWritesInARowStandsTogether() {
        let lines = ThreadLine.lines([message("1", .agent), message("2", .agent, minute: 4), message("3", .agent, minute: 9), message("4", .user, minute: 9),
                                      message("5", .system, minute: 9), message("6", .user, minute: 9), message("7", .user, minute: 10)])
        #expect(lines.filter(\.endsGroup).map(\.id) == ["2", "3", "4", "5", "7"], "only the last bubble has a tail")
        #expect(lines.map(\.gap) == [12, 2, 8, 12, 16, 12, 2])
    }

    @Test(arguments: [(CardPhase.open(notice: nil), nil as String?, true), (.sent(.allow, at: 1), nil, false), (.sent(.allow, at: 1), "Süresi doldu", true)])
    func buttonsEndAGroup(phase: CardPhase, note: String?, ends: Bool) {
        let question = ThreadItem(id: "q", kind: .card(RequestCardModel(request: request(), phase: phase, note: note)))
        #expect(ThreadLine.lines([question, message("1", .agent)])[0].endsGroup == ends)
    }

    @Test func theNoteAboutACallWithoutADecisionIsLeftOut() {
        #expect(ThreadLine.lines([message("1", .system, text: "Arama karar verilmeden bitti."), message("2", .system)]).map(\.id) == ["2"])
    }
}

@Suite struct SwipeToReplyTests {
    @Test(arguments: [(30, 30), (60, 60), (80, 65), (400, 72), (-20, 0)] as [(CGFloat, CGFloat)]) func theBubbleFollowsTheFingerAndSlowsDown(distance: CGFloat, offset: CGFloat) {
        #expect(SwipeToReply.offset(for: distance) == offset)
    }

    @Test(arguments: [(20.0, 5.0, true), (20, -5, true), (14, 10, false), (-20, 0, false), (0, 20, false)]) func onlyAClearMovementToTheRightCounts(x: Double, y: Double, isMeant: Bool) {
        #expect(RightPanDelegate.isMeant(CGPoint(x: x, y: y)) == isMeant)
    }
}

struct StepPlaceTests {
    private func says(_ id: String, _ author: ChatMessage.Author, _ at: Millis) -> ChatMessage { ChatMessage(id: id, sessionId: "s", author: author, text: id, createdAt: at) }
    private func did(_ id: String, after: String? = nil, _ since: Millis, until: Millis? = nil) -> StepGroup {
        StepGroup(id: id, sessionId: "s", after: after, since: since, until: until, steps: [ActivityStep(id: 1, kind: .read, text: "Dosya okudu", isDone: true)])
    }
    private func order(_ m: [ChatMessage], _ g: [StepGroup]) -> [String] { ThreadItem.build(m, cards: [], groups: g).map(\.id).filter { !$0.hasPrefix("day") } }

    @Test func whatIsOverStaysBelowItsMessage() {
        let m = [says("soru", .user, 1_000), says("cevap", .agent, 5_000), says("soru2", .user, 9_000), says("cevap2", .agent, 20_000)]
        #expect(order(m, [did("a", 2_000, until: 4_000), did("b", after: "cevap", 6_000, until: 7_000), did("c", 10_000, until: 19_000)])
            == ["soru", "steps-a", "cevap", "steps-b", "soru2", "steps-c", "cevap2"])
    }

    @Test func whatGoesOnStandsAtTheEnd() {
        let m = [says("soru", .user, 1_000), says("cevap", .agent, 5_000), says("ek", .user, 9_000)]
        #expect(order(m, [did("a", 2_000, until: 4_000), did("b", after: "cevap", 6_000)]) == ["soru", "steps-a", "cevap", "ek", "steps-b"])
    }
}
