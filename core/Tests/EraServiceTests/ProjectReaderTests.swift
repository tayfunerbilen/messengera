import EraVoice
import Foundation
import Testing
@testable import EraService

/// What may be read during a call, and how it gets there.
@Suite struct ProjectReaderTests {
    private func project() async throws -> String {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("era-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: f.appendingPathComponent("app/Views"), withIntermediateDirectories: true)
        try "struct PayButton {\n    let color = \"navy\"\n}\n".write(to: f.appendingPathComponent("app/Views/PayButton.swift"), atomically: true, encoding: .utf8)
        try "TOKEN=abc".write(to: f.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        for a in [["init", "-q"], ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "one"]] { _ = await Tools.run("/usr/bin/git", a, folder: f, timeout: 20) }
        return f.resolvingSymlinksInPath().path
    }

    @Test func theWholeProjectIsRead() async throws {
        let root = try await project()
        defer { try? FileManager.default.removeItem(atPath: root) }
        // The session was started in one of its folders.
        #expect(await Service.folders(of: root + "/app/Views", story: "") == [root])
        let map = await ProjectReader.map(of: root), names = await ProjectReader.names(in: root)
        #expect(names?.contains("app/Views/PayButton.swift: PayButton color") == true)
        #expect(map?.contains("PayButton.swift") == true && map?.contains(".env") == false && names?.contains(".env") == false)
        let opened = await ProjectReader.open([Wanted("app/Views/PayButton.swift", words: ["color"]), Wanted(".env", words: []), Wanted("../../../etc/hosts", words: [])], in: root)
        #expect(opened.count == 1 && opened[0].contains("2     let color = \"navy\""))
    }

    @Test func aCopyOfTheSameProjectIsFoundAndAnotherProjectIsNot() async throws {
        let root = try await project(), other = try await project(), copy = root + "-copy"
        defer { for p in [root, other, copy] { try? FileManager.default.removeItem(atPath: p) } }
        _ = await Tools.run("/usr/bin/git", ["clone", "-q", root, copy], folder: URL(fileURLWithPath: root), timeout: 20)
        // Its first commit has another time.
        _ = await Tools.run("/usr/bin/git", ["-c", "user.name=x", "-c", "user.email=x@x", "commit", "-q", "--amend", "--allow-empty", "-m", "two"], folder: URL(fileURLWithPath: other), timeout: 20)
        let story = "  did Bash: Derle | cd \(copy)/ && swift build\n  did Edit: \(other)/app/Views/PayButton.swift"
        // Nothing is newer there: somebody only had a look at it.
        #expect(await Service.folders(of: root, story: story) == [root])
        try await Task.sleep(for: .milliseconds(20))
        try "// new".write(toFile: copy + "/new.swift", atomically: true, encoding: .utf8)
        #expect(await Service.folders(of: root, story: story) == [root, copy])
        // Back in the own folder since then.
        #expect(await Service.folders(of: root, story: story + "\n  did Edit: \(root)/app/Views/PayButton.swift") == [root])
    }

    @Test func aSecretStaysOutAlsoInPieces() async throws {
        let root = try await project()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try "{\n  \"password\":\n    \"hunter2-prod\",\n  \"color\": \"navy\"\n}\n".write(toFile: root + "/app/a.json", atomically: true, encoding: .utf8)
        let key = "-----BEGIN PRIVATE KEY-----\n" + String(repeating: "MIIEvQIBADANBgkqhkiG9w0BAQEFAASC\n", count: 600) + "-----END PRIVATE KEY-----\nlet patience = 3\n"
        try key.write(toFile: root + "/app/b.swift", atomically: true, encoding: .utf8)
        let opened = await ProjectReader.open([Wanted("app/a.json", words: []), Wanted("app/b.swift", words: ["patience"])], in: root).joined()
        #expect(opened.contains("navy") && opened.contains("let patience = 3") && !opened.contains("hunter2") && !opened.contains("MIIE"))
    }

    @Test func aFileOfOneLineIsNoFlood() {
        let long = String(repeating: "a color b ", count: 30_000)
        #expect(ProjectReader.lines(of: long, with: ["color"]).count < 1000)
        #expect(ProjectReader.lines(of: long.replacingOccurrences(of: " b ", with: "\r\n"), with: ["color"]).count < 14_000)
    }

    @Test func onlyTheLinesThatMatterAreTaken() {
        let text = (1...3000).map { "line \($0)" }.joined(separator: "\n") + "\nlet patience = 1.2"
        let t = ProjectReader.lines(of: text, with: ["patience"])
        #expect(t.contains("3001 let patience = 1.2") && t.count < 1000 && t.hasPrefix("[…]"))
    }
}
