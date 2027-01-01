import EraCore
import Foundation
import Testing
@testable import EraService

@Suite struct TaskDetailTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), id = UUID().uuidString.lowercased()

    private func write(_ name: String, _ lines: String...) throws {
        let url = root.appending(path: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
    private func find(_ task: String, running: [String]? = nil) -> StepDetail { TaskDetails.find(StepQuery(sessionId: id, toolUse: task), running: running ?? [task], projects: root.path) }
    private func call(_ name: String, _ input: String, _ answer: String) -> String {
        #"{"message":{"content":[{"type":"tool_use","id":"toolu_\#(name)1","name":"\#(name)","input":\#(input)}]}}"# + "\n"
            + #"{"message":{"content":[{"type":"tool_result","tool_use_id":"toolu_\#(name)1","content":"ok"}]},"toolUseResult":\#(answer)}"#
    }

    @Test func aCommandShowsItsNewestLines() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "tasks/b12345678.output").path
        try write("p/\(id).jsonl", call("Bash", #"{"command":"make film"}"#, #"{"backgroundTaskId":"b12345678","backgroundOutputPath":"\#(file)"}"#))
        #expect(find("b12345678").parts.map(\.title) == ["Son çıktı", "Komut"])
        try write("tasks/b12345678.output", "\u{1B}[32mBaşladı\u{1B}[0m", "%10\r%20\r%30", "API_KEY=abcdefgh12345678")
        let d = find("b12345678")
        #expect(d.parts[0].text.hasPrefix("Başladı\n%30\n") && !d.parts[0].text.contains("abcdefgh") && d.parts[1].text == "make film" && d.isRunning == true)
        #expect(find("b00000000").parts.isEmpty)
    }

    @Test func onlyItsOwnFileIsRead() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try write("gizli.txt", "özel")
        try write("p/\(id).jsonl", call("Bash", #"{"command":"ls"}"#, #"{"backgroundTaskId":"b12345678","backgroundOutputPath":"\#(root.path)/gizli.txt"}"#))
        #expect(!find("b12345678").parts.contains { $0.text.contains("özel") })
    }

    @Test func aHelperShowsWhatItHasDone() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try write("p/\(id).jsonl", call("Agent", #"{"prompt":"Ödemeyi incele"}"#, #"{"isAsync":true,"agentId":"a0123456789abcdef"}"#))
        try write("p/\(id)/subagents/agent-a0123456789abcdef.jsonl",
                  #"{"type":"user","message":{"content":"Ödemeyi incele"}}"#,
                  #"{"type":"assistant","message":{"content":[{"type":"text","text":"Bakıyorum."},{"type":"tool_use","name":"Read","input":{"file_path":"/a/iade.ts"}}]}}"#,
                  #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"x","description":"Testleri çalıştırır"}}]}}"#)
        let d = find("a0123456789abcdef")
        #expect(d.parts.map(\.text) == ["Okudu: iade.ts\nTestleri çalıştırır", "Bakıyorum.", "Ödemeyi incele"])
        #expect(d.parts[0].rows == [.init(kind: .read, text: "Okudu", object: "iade.ts"), .init(kind: .run, text: "Testleri çalıştırır")])
        #expect(d.state == .running && d.since != nil && d.until == nil)
    }

    @Test func aWorkflowShowsWhoIsDone() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try write("p/\(id).jsonl", call("Workflow", #"{"script":"x"}"#, #"{"taskId":"w12345678","runId":"wf_1234","summary":"İnceleme"}"#))
        try write("p/\(id)/subagents/workflows/wf_1234/journal.jsonl", #"{"type":"launched"}"#, #"{"type":"started","agentId":"a111","label":"Oku"}"#, #"{"type":"started","agentId":"a222","label":"Sına"}"#, #"{"type":"result","agentId":"a111"}"#)
        try write("p/\(id)/subagents/workflows/wf_1234/agent-a222.jsonl", #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Grep","input":{"pattern":"iade"}}]}}"#)
        let d = find("w12345678")
        #expect(d.parts.map(\.text) == ["✓ Oku\n• Sına\n   Dosyalarda aradı: iade", "İnceleme"] && d.parts[0].title == "Yardımcılar, 2 işten 1 tanesi bitti")
        #expect(d.parts[0].rows?.map(\.state) == [.done, .running] && d.parts[0].rows?[1].now == "Dosyalarda aradı: iade")
        // Each of them opens as well.
        let one = find("a222", running: ["w12345678"])
        #expect(one.state == .running && one.parts[0].rows == [.init(kind: .search, text: "Dosyalarda aradı", object: "iade")])
        #expect(find("a222", running: []).state == .stopped)
    }

    @Test func whoWasCutOffDoesNotSeemToWork() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let answer = #"{"timestamp":"\#(Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true)))","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_1","content":"ok"}]},"toolUseResult":{"taskId":"w87654321","runId":"wf_5678","summary":"İnceleme"}}"#
        try write("p/\(id).jsonl", answer)
        let folder = "p/\(id)/subagents/workflows/wf_5678"
        try write(folder + "/journal.jsonl", #"{"type":"started","agentId":"a111","label":"Kesilen"}"#, #"{"type":"started","agentId":"a222","label":"Süren"}"#, #"{"type":"started","agentId":"a333","label":"Yeni"}"#)
        try write(folder + "/agent-a111.jsonl", "{}")
        try write(folder + "/agent-a222.jsonl", "{}")
        for (name, seconds) in [("a111", -600.0), ("a222", 60)] {
            try FileManager.default.setAttributes([.modificationDate: Date.now + seconds], ofItemAtPath: root.appending(path: "\(folder)/agent-\(name).jsonl").path)
        }
        let d = find("w87654321")
        #expect(d.parts[0].rows?.map(\.state) == [.stopped, .running, .running] && d.parts[0].title == "Yardımcılar, 2 işten 0 tanesi bitti")
        #expect(find("w87654321", running: []).parts[0].rows?.map(\.state) == [.stopped, .stopped, .stopped])
    }

    @Test(arguments: [("completed", StepDetail.State.done), ("failed", .failed), ("killed", .stopped)]) func theNoticeTellsHowItEnded(_ word: String, _ state: StepDetail.State) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try write("p/\(id).jsonl", call("Bash", #"{"command":"make"}"#, #"{"backgroundTaskId":"b12345678"}"#),
                  #"{"type":"user","message":{"content":"<task-notification>\n<task-id>b12345678</task-id>\n<status>\#(word)</status>"}}"#)
        #expect(find("b12345678", running: []).state == state && find("b12345678").state == .running)
    }

    @Test func secretsAreNotShownInTheList() {
        let tasks = ActivityText.clean([SessionTask(id: "b1", kind: .run, text: "API_KEY=abcdefgh12345678", now: "Dosya okuyor a.ts", since: 900)], now: 500)
        #expect(tasks == [SessionTask(id: "b1", kind: .run, text: "Arka plan işi", now: "Dosya okuyor a.ts", since: 500)])
        #expect(ActivityText.clean([SessionTask](), now: 1) == nil)
    }
}
