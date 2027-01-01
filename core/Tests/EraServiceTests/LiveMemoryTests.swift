import EraCore
@testable import EraVoice
import Foundation
import Testing
@testable import EraService

/// Asks as in a call about a real session, with and without the memory. `ERA_LIVE_MEMORY=<session id>`, questions in the file `ERA_LIVE_QUESTIONS`, one a line.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ERA_LIVE_MEMORY"] != nil))
struct LiveMemoryTests {
    private let env = ProcessInfo.processInfo.environment
    private let claude = NSHomeDirectory() + "/.local/bin/claude"

    @Test(.timeLimit(.minutes(20))) func whoeverSpeaksKnowsTheSession() async throws {
        let id = env["ERA_LIVE_MEMORY"]!, files = BriefFiles(folder: URL(fileURLWithPath: env["ERA_LIVE_BRIEFS"] ?? NSTemporaryDirectory() + "era-live-briefs"))
        var began = ContinuousClock.now
        func ms() -> Int { Int((ContinuousClock.now - began) / .milliseconds(1)) }
        if files.read(id) == nil || env["ERA_LIVE_ANEW"] != nil {
            let due = try #require(files.due(id, projects: Story.projects))
            print("DUE \(ms()) ms, \(due.new.count) characters, old \(due.old?.text.count ?? 0)")
            began = .now
            let text = try #require(await BriefWriter(claudePath: claude, model: "sonnet").write(old: due.old?.text ?? "", new: due.new))
            try files.write(Brief(text: Redactor.redact(text), end: due.end), id)
            print("WRITTEN \(ms()) ms, \(text.count) characters")
        }
        began = .now
        let memory = files.memory(of: id, projects: Story.projects)
        print("MEMORY \(ms()) ms, brief \(memory.brief.count), lately \(memory.lately.count)")
        let state = try EraJSON.decode(ServiceState.self, from: Data(contentsOf: EraHome.standard.state))
        let history = Array(state.messages.map(\.message).filter { $0.sessionId == id }.suffix(60))
        let questions = try String(contentsOfFile: env["ERA_LIVE_QUESTIONS"]!, encoding: .utf8).split(separator: "\n").map(String.init)
        let r = EraRequest(sessionId: id, sessionName: "Messengera", kind: .talk, risk: .low, title: "", summary: tx("The session waits.", tr: "Oturum bekliyor."), prompt: "", createdAt: 0, expiresAt: 0)
        for (name, m) in [("WITHOUT", Memory()), ("WITH", memory)] {
            let i = ClaudeInterpreter(claudePath: claude, model: "sonnet", request: r, history: history, memory: { m }, timeout: 40)
            began = .now
            await i.warmUp()
            _ = try await i.interpret(InterpreterTurn(question: "", options: [], allowsMultiple: false, review: [], lastSpoken: "Buyur?", mayAskBack: true, mayLook: true, userSaid: "Alo?"))
            print("== \(name): ready after \(ms()) ms")
            var times: [Int] = []
            for q in questions {
                began = .now
                let first = Took()
                let a = try await i.interpret(InterpreterTurn(question: "", options: [], allowsMultiple: false, review: [], lastSpoken: "Buyur?", mayAskBack: true, mayLook: true, userSaid: q)) { _ in first.stop() }
                times.append(first.ms ?? ms())
                print("[\(first.ms ?? ms()) / \(ms()) ms] \(q)\n   \(a.intent) reply=\(a.reply ?? "-") look=\(a.look ?? "-") instruction=\(a.instruction ?? "-")")
            }
            print("median \(times.sorted()[times.count / 2]) ms")
            await i.close()
        }
    }

    private final class Took: @unchecked Sendable {
        private let began = ContinuousClock.now
        private(set) var ms: Int?
        func stop() { ms = Int((ContinuousClock.now - began) / .milliseconds(1)) }
    }
}
