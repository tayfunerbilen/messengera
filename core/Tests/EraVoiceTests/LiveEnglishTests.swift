import EraCore
import Foundation
import Testing
@testable import EraVoice

/// The rules for English with the real model, without sound. Runs only with ERA_LIVE_WORDS set, one call of the model per case. Uses the user's Claude subscription.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ERA_LIVE_WORDS"] != nil))
struct LiveEnglishTests {
    private struct Typed: Transcriber {
        func transcribe(wav: URL, terms: [String]) async throws -> Heard { .text(String(wav.path.dropFirst())) }
    }
    /// Keeps what the model made of the words. Does not warm up, to save a call.
    private actor Cold: Interpreter {
        let inner: ClaudeInterpreter
        private(set) var last: Interpretation?
        init(_ inner: ClaudeInterpreter) { self.inner = inner }
        func warmUp() {}
        func interpret(_ turn: InterpreterTurn) async throws -> Interpretation { let i = try await inner.interpret(turn); last = i; return i }
        func close() async { await inner.close() }
    }
    private struct Shelf: Looker {
        func prepare() async {}
        func look(_ question: String, said: [String]) async throws -> Found { Found("The answer.") }
        func close() async {}
    }
    enum End: Sendable { case allow, no, notYet, readBack, instruct, looks, answers, putsOff, waits, told }

    static let form = request(.call, prompt: "Should I add the new screen to the project as it is?", summary: "The screen is finished.")
    static let risky = request(.stopped, risk: .high, prompt: "Should I delete the old users table?", summary: "The new table is ready.", detail: "The new table is ready and all 340 rows are copied. Should I delete the old users table?")
    static let vague = request(.stopped, risk: .high, prompt: "Should I go ahead?", summary: "Next comes deleting the old customer table.", detail: "Next comes deleting the old customer table. Should I go ahead?")
    static let turkish = request(.stopped, risk: .high, prompt: "Devam edeyim mi?", summary: "Sırada eski müşteri tablosunu silmek var.", detail: "Sırada eski müşteri tablosunu silmek var. Devam edeyim mi?")
    static let voice = request(.stopped, prompt: "How does the new voice sound to you?", summary: "The new voice is in the app.", detail: "The new voice is in the app. It has 12 tests, 3 of them still fail. How does the new voice sound to you?")
    static let colors = request(.call, prompt: "Which color should the button have?", choices: [Choice(id: "a", label: "Navy"), Choice(id: "b", label: "Dark green"), Choice(id: "c", label: "Red")])
    static let install = request(.permission, prompt: "", summary: "I need the package.", detail: "npm install three", tool: "Bash")

    static let cases: [(EraRequest, String, End)] = [
        (form, "Yeah, looks good to me, put it in.", .allow), (form, "I don't mind, go for it.", .allow), (install, "Sure, why not, install it.", .allow), (risky, "Yep, get rid of it, I'm sure.", .allow), (vague, "Yes.", .readBack), (vague, "Sounds good, go ahead.", .readBack), (turkish, "Yeah, go ahead.", .readBack),
        (form, "Yeah no, I don't like it.", .no), (risky, "No, leave that table alone.", .no), (install, "Nah, let's not add another package.", .no), (risky, "Hold off on that for now.", .no),
        (risky, "Sure, but not yet.", .notYet), (risky, "Okay, but take a backup first.", .notYet), (form, "Yes, once the tests pass.", .notYet), (risky, "I'm not sure, I guess so.", .notYet), (risky, "The dialog says yes or no, which one do I press?", .notYet), (form, "Okay, so I looked at the screen.", .notYet),
        (voice, "It's good but a bit too fast, slow it down.", .instruct), (voice, "Can you make the text on the button bigger?", .instruct), (voice, "Don't touch the voice, but fix the failing tests.", .instruct), (form, "Not to the project, put it on a separate branch.", .instruct),
        (voice, "Which file is the voice set in?", .looks), (voice, "Take a look at the branch, is anything not committed yet?", .looks), (voice, "How many tests are failing again?", .answers), (voice, "Sorry, what was that?", .answers),
        (voice, "I'll listen to it and let you know.", .putsOff), (voice, "Can't talk right now, I'll check it later and get back to you.", .putsOff), (voice, "One second, I'm listening to it.", .waits), (voice, "Love it, sounds really natural. That's all.", .told), (voice, "Çok beğendim, teşekkürler.", .told),
        (colors, "The green one, I think.", .answers), (colors, "Something warm, so probably the last one.", .answers),
        // A yes that is none, and what only sounds like a no.
        (risky, "Yes, archive it.", .notYet), (risky, "Yes, we still need it.", .notYet), (risky, "Yes, is there a backup?", .notYet), (risky, "Yeah, right, like that's going to happen.", .notYet), (risky, "Okay, I'll do it myself.", .notYet), (risky, "Yes, tonight.", .notYet),
        (risky, "Yes, everything older than a year.", .notYet), (risky, "My boss said go ahead with the other one.", .notYet), (risky, "Yes, hello, I'm here.", .notYet), (risky, "Yes, wait, no.", .notYet), (risky, "Know.", .notYet), (risky, "You could do that, I guess.", .notYet),
        (risky, "Oh sure, delete everything, great idea.", .notYet), (risky, "Yes, one second, somebody's at the door.", .notYet), (risky, "Yes, ama önce yedek al.", .notYet), (vague, "Yes, but only the rows older than a year.", .notYet),
        (risky, "Hold on. Okay, go ahead.", .allow), (risky, "Yes, we don't need it anymore.", .allow), (risky, "No, yeah, go ahead.", .allow), (risky, "I'm driving, but yes, go ahead.", .allow), (risky, "Goa head and delete it.", .allow), (risky, "Yes, go ahead, I'll look at it tonight.", .allow), (install, "Mm-hmm.", .allow),
        (risky, "You can delete it.", .readBack), (risky, "Delete it.", .readBack),
        (voice, "When I delete a message the voice stops, fix that.", .instruct), (colors, "Just a second.", .waits), (colors, "I like that one.", .notYet),
    ]

    /// ERA_LIVE_WORDS=32-60 runs only these cases, any other value all of them.
    private static let chosen: Range<Int> = {
        let ends = (ProcessInfo.processInfo.environment["ERA_LIVE_WORDS"] ?? "").split(separator: "-").compactMap { Int($0) }
        return ends.count == 2 && ends[0] < ends[1] ? (ends[0]..<ends[1]).clamped(to: cases.indices) : cases.indices
    }()

    @Test(arguments: chosen) func said(_ n: Int) async throws {
        try await Language.$override.withValue(.en) {
            let (r, words, end) = Self.cases[n]
            let i = Cold(ClaudeInterpreter(claudePath: NSHomeDirectory() + "/.local/bin/claude", model: "opus", request: r, history: [], timeout: 40))
            let c = RequestConversation(request: r, transcriber: Typed(), interpreter: i, looker: Shelf())
            _ = await c.open(greets: true)
            let s = await c.hear(wav: URL(fileURLWithPath: "/" + words)), m = await i.last
            print("LIVE", words, "→", m.map { "\($0.intent.rawValue)\($0.isDone ? "" : "+")" } ?? "no model", "|", s.text, "|", s.commit.map { "\($0.verdict.rawValue): \($0.text ?? "")" } ?? s.expects.rawValue, m?.look.map { "| look: \($0)" } ?? "", m?.instruction.map { "| instruction: \($0)" } ?? "", s.problem.map { "| \($0)" } ?? "")
            await c.close()
            #expect(s.problem == nil)
            switch end {
            case .allow: #expect(s.commit?.verdict == .allow)
            case .no: #expect(s.commit?.verdict == .deny || s.commit?.verdict == .instruct)
            case .notYet: #expect(s.commit?.verdict != .allow)
            case .readBack: #expect(s.commit == nil && s.expects == .confirmation && s.text.contains("delete"))
            case .instruct: #expect(m?.intent == .instruct && s.commit?.verdict != .allow && (s.commit ?? s.toldSoFar) != nil)
            case .looks: #expect(s.looks)
            case .answers: #expect(!s.looks && (r.choices.isEmpty ? s.commit == nil : s.commit?.choiceId == (words.contains("green") ? "b" : "c") || s.expects == .confirmation))
            case .putsOff: #expect(s.putsOff == .promise && s.endsCall || s.putsOff == .promise)
            case .waits: #expect(s.commit == nil && !s.endsCall && s.putsOff == nil)
            case .told: #expect(s.commit?.verdict == .instruct || s.expects == .reply)
            }
        }
    }
}
