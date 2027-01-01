import EraCore
@testable import EraVoice
import Foundation
import Testing
@testable import EraService

/// What whoever speaks in a call remembers of the session.
@Suite struct BriefTests {
    private let id = UUID().uuidString.lowercased()

    /// Lines of Claude Code's record, one a second.
    private func record(_ lines: [(second: Int, line: String)]) throws -> String {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appending(path: "p"), withIntermediateDirectories: true)
        try lines.map { #"{"timestamp":"\#(at($0.second))",\#($0.line)}"# }.joined(separator: "\n").write(to: root.appending(path: "p/\(id).jsonl"), atomically: true, encoding: .utf8)
        return root.path
    }
    private func at(_ second: Int) -> String { String(format: "2027-01-01T10:%02d:%02d.000Z", second / 60, second % 60) }
    private func user(_ t: String) -> String { #""type":"user","message":{"content":"\#(t)"}"# }
    private func claude(_ t: String) -> String { #""type":"assistant","message":{"content":[{"type":"text","text":"\#(t)"}]}"# }
    private func summary(_ t: String) -> String { #""type":"user","isCompactSummary":true,"message":{"content":"\#(t)"}"# }
    private let result = #""type":"user","message":{"content":[{"type":"tool_result","content":"432 tests passed"}]}"#
    private func files() -> BriefFiles { BriefFiles(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)) }

    @Test func onlyWhatIsNewerIsReadAlsoBehindOlderLines() throws {
        // After a compaction Claude Code repeats a few old lines.
        let root = try record([(1, user("bir")), (2, claude("iki")), (3, user("üç")), (1, user("bir")), (2, claude("iki")), (4, result), (5, claude("dört"))])
        let all = Story.entries(id, after: at(2), isTalkOnly: true, projects: root).map(\.text)
        #expect(all.count == 2 && all[0].hasSuffix("USER: üç") && all[1].hasSuffix("CLAUDE: dört"))
        #expect(Story.tell(id, projects: root).contains("432 tests passed"))
        #expect(Story.entries("../x", projects: root).isEmpty)
    }

    @Test func aYoungSessionIsRememberedWordForWord() throws {
        let root = try record([(1, user("Logo siyah olsun.")), (2, claude("Yaptım."))]), f = files()
        #expect(f.due(id, projects: root) == nil)
        let m = f.memory(of: id, projects: root)
        #expect(m.brief.isEmpty && m.lately.contains("USER: Logo siyah olsun.") && m.lately.hasSuffix("CLAUDE: Yaptım."))
    }

    @Test func theFirstAccountIsMadeOfTheLastSummaryAndWhatFollows() throws {
        let long = String(repeating: "söz ", count: 1_000)
        let root = try record([(1, user("çok eski")), (2, summary("ÖZET " + long + long))] + (3..<12).map { ($0, claude("\($0) " + long)) })
        let f = files(), due = try #require(f.due(id, projects: root))
        #expect(due.old == nil && due.new.contains("ÖZET") && !due.new.contains("çok eski") && due.end == at(11))
        try f.write(Brief(text: "Kısaca her şey.", end: due.end), id)
        #expect(f.due(id, projects: root) == nil)
        #expect(f.memory(of: id, projects: root) == Memory(brief: "Kısaca her şey."))
    }

    /// Whatever is not in the account yet reaches the call as it was said.
    @Test func nothingFallsBetweenTheAccountAndTheRest() throws {
        let long = String(repeating: "söz ", count: 1_000)
        let root = try record((1..<7).map { ($0, claude("\($0). " + long)) }), f = files()
        try f.write(Brief(text: "Eskisi.", end: at(1)), id)
        let due = try #require(f.due(id, projects: root)), lately = f.memory(of: id, projects: root).lately
        for n in 2..<7 { #expect(due.new.contains("CLAUDE: \(n). ") && lately.contains("CLAUDE: \(n). ")) }
        #expect(!due.new.contains("CLAUDE: 1. ") && BriefFiles.enough < BriefFiles.lately)
    }

    @Test func theNewestEntriesStayWhole() {
        let e = ["aaaa", "bbbb", "cccc"].map { Story.Entry(at: nil, text: $0) }
        #expect(Story.end(of: e, 9) == "bbbb\ncccc")
        #expect(Story.end(of: e, 3) == "[…] ccc")
        #expect(Story.end(of: [], 3) == "")
    }

    @Test func anExcuseIsNoAccount() {
        let good = String(repeating: "Karar: logo siyah. ", count: 60)
        #expect(BriefWriter.accepted(good, old: "") == Text.trimmed(good))
        #expect(BriefWriter.accepted("Bunu yapamam.", old: "") == nil)
        #expect(BriefWriter.accepted(good, old: String(repeating: "x", count: 15_000)) == nil)
    }

    // MARK: In the service

    private func bench(_ root: String, _ asked: Shared<[String]>, answer: String? = "Karar: logo siyah. API_KEY=abcdefgh12345678") async throws -> Bench {
        try await Bench { d in
            d.projects = root
            d.writeBrief = { old, _, _ in asked.value.append(old); return answer }
        }
    }
    private func says(_ b: Bench, _ phase: String) async throws {
        try await b.service.updateActivity(try EraJSON.decode(ActivityInput.self, from: Data(#"{"sessionId":"\#(id)","phase":"\#(phase)"}"#.utf8)))
    }
    private func longRecord() throws -> String {
        try record((1..<12).map { ($0, claude(String(repeating: "söz ", count: 1_000))) })
    }

    @Test func anAccountIsKeptWhileTheSessionWorks() async throws {
        let asked = Shared<[String]>([]), b = try await bench(longRecord(), asked)
        _ = try await b.service.updateSession(id: id, cwd: "/tmp/proje", name: nil, enabled: true, online: true)
        try await says(b, "working")
        let files = BriefFiles(folder: b.home.briefs), id = id
        let brief = try await eventually("the account") { files.read(id) }
        #expect(brief.text.hasPrefix("Karar: logo siyah.") && !brief.text.contains("abcdefgh") && brief.end == at(11))
        #expect(try FileManager.default.attributesOfItem(atPath: b.home.briefs.appending(path: id + ".json").path)[.posixPermissions] as? Int == 0o600)
        // Nothing new was said since.
        await b.pass(700)
        try await says(b, "idle")
        try await Task.sleep(for: .milliseconds(100))
        #expect(asked.value == [""])
        // It goes with its chat.
        files.keep(only: [])
        #expect(files.read(id) == nil)
    }

    @Test func oneThatFailsIsTriedAgainLater() async throws {
        let asked = Shared<[String]>([]), b = try await bench(longRecord(), asked, answer: nil)
        _ = try await b.service.updateSession(id: id, cwd: "/tmp/proje", name: nil, enabled: true, online: true)
        try await says(b, "working")
        _ = try await eventually("the first try") { asked.value.count == 1 ? true : nil }
        _ = try await eventually("it gave up") { await b.service.briefing == nil ? true : nil }
        await b.pass(900)
        try await says(b, "working")
        try await Task.sleep(for: .milliseconds(100))
        #expect(asked.value.count == 1)
        await b.pass(1_000)
        try await says(b, "working")
        _ = try await eventually("the second try") { asked.value.count == 2 ? true : nil }
    }

    @Test func aChatThatIsOffIsNotWrittenDown() async throws {
        let asked = Shared<[String]>([]), b = try await bench(longRecord(), asked)
        for on in [true, false] { _ = try await b.service.updateSession(id: id, cwd: "/tmp/proje", name: nil, enabled: on, online: true) }
        try await says(b, "working")
        try await Task.sleep(for: .milliseconds(100))
        #expect(asked.value.isEmpty)
    }
}
