import EraCore
import Foundation
import Testing
@testable import EraService

@Suite struct StepDetailTests {
    @Test func aChangeShowsWhatWentAndCame() {
        #expect(StepDetails.difference("a\nb\nc", "a\nx\nc") == "  a\n- b\n+ x\n  c")
        #expect(StepDetails.difference("", "a") == "+ a")
        #expect(StepDetails.withoutNumbers("     1\tlet a = 1\n    12→  b") == "let a = 1\n  b")
    }

    @Test func isFoundInALongConversation() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), id = UUID().uuidString.lowercased(), tool = "toolu_0123456789"
        try FileManager.default.createDirectory(at: root.appending(path: "p"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let filler = #"{"type":"user","message":{"content":"\#(String(repeating: "x", count: 3 << 20))"}}"#
        let lines = [filler, #"{"message":{"content":[{"type":"tool_use","id":"\#(tool)","name":"Bash","input":{"command":"ls"}}]}}"#, filler, filler,
                     #"{"message":{"content":[{"type":"tool_result","tool_use_id":"\#(tool)","content":"API_KEY=abcdefgh12345678 a.txt"}]}}"#,
                     #"{"message":{"content":[{"type":"tool_use","id":"\#(tool)","name":"Bash","input":{"command":"ls"}}]}}"#, filler]
        try lines.joined(separator: "\n").write(to: root.appending(path: "p/\(id).jsonl"), atomically: true, encoding: .utf8)
        let d = StepDetails.find(StepQuery(sessionId: id, toolUse: tool), projects: root.path)
        #expect(d.parts.map(\.title) == ["Komut", "Çıktı"] && d.parts.first?.text == "ls" && d.isRunning == false)
        #expect(d.parts.last?.text.contains("abcdefgh") == false)
        #expect(StepDetails.find(StepQuery(sessionId: "../x", toolUse: tool), projects: root.path).parts.isEmpty)
        #expect(StepDetails.find(StepQuery(sessionId: id, toolUse: "toolu_yokyokyok"), projects: root.path).parts.isEmpty)
    }

    @Test func aPictureComesAsClaudeSawIt() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), id = UUID().uuidString.lowercased(), tool = "toolu_0123456789"
        try FileManager.default.createDirectory(at: root.appending(path: "p"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let lines = [#"{"message":{"content":[{"type":"tool_use","id":"\#(tool)","name":"Read","input":{"file_path":"/a/ekran.png"}}]}}"#,
                     #"{"message":{"content":[{"type":"tool_result","tool_use_id":"\#(tool)","content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"AAEC"}}]}]}}"#]
        try lines.joined(separator: "\n").write(to: root.appending(path: "p/\(id).jsonl"), atomically: true, encoding: .utf8)
        let q = StepQuery(sessionId: id, toolUse: tool), found = StepDetails.pictures(q, projects: root.path)
        #expect(found.map(\.name) == ["ekran.png"] && found.first?.data == Data([0, 1, 2]))
        #expect(StepDetails.find(q, projects: root.path).parts.map(\.title) == ["/a/ekran.png"])
    }
}
