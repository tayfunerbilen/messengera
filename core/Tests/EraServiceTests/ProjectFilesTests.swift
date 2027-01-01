import EraCore
import Foundation
import Testing
@testable import EraService

/// What the phone may see of a project.
@Suite struct ProjectFilesTests {
    private func folder(git: Bool) async throws -> String {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("era-test-\(UUID().uuidString)")
        for d in ["src/alt", "node_modules/x", ".gizli"] { try FileManager.default.createDirectory(at: f.appendingPathComponent(d), withIntermediateDirectories: true) }
        func write(_ name: String, _ text: String) throws { try text.write(to: f.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        try write("src/a.swift", "let a = 1\n"); try write("src/alt/ığ ü.md", "# Baş\n"); try write("node_modules/x/i.js", "x"); try write(".gizli/b", "x")
        try write(".env", "TOKEN=abc"); try write("ayar.json", "{\"password\": \"hunter2-prod\", \"renk\": \"mavi\"}")
        try write("logo.svg", "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"20\" height=\"10\"><rect width=\"20\" height=\"10\" fill=\"red\"/></svg>")
        try Data([1, 0, 2]).write(to: f.appendingPathComponent("x.bin"))
        try FileManager.default.createSymbolicLink(atPath: f.appendingPathComponent("disari").path, withDestinationPath: "/etc/hosts")
        try FileManager.default.createSymbolicLink(atPath: f.appendingPathComponent("masum.txt").path, withDestinationPath: ".env")
        if git {
            try write(".gitignore", "node_modules\n.gizli\n")
            _ = await Tools.run("/usr/bin/git", ["init", "-q"], folder: f, timeout: 20)
        }
        return f.resolvingSymlinksInPath().path
    }

    @Test(arguments: [true, false]) func aProjectListsItsOwnFiles(git: Bool) async throws {
        let root = try await folder(git: git)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let all = await ProjectFiles.list(in: root)
        #expect(Set(all).isSuperset(of: ["src/a.swift", "src/alt/ığ ü.md", "ayar.json", "logo.svg", ".env"]))
        #expect(!all.contains { $0.contains("node_modules") || $0.contains(".gizli") || $0.hasPrefix("/") || $0.hasPrefix(".git/") })
        if git {
            #expect(await ProjectFiles.root(of: root + "/src/alt") == root)
            _ = await Tools.run("/usr/bin/git", ["add", "."], folder: URL(fileURLWithPath: root), timeout: 20)
            try FileManager.default.removeItem(atPath: root + "/src/a.swift")
            #expect(await !ProjectFiles.list(in: root).contains("src/a.swift"), "deleted and not committed")
        }
    }

    @Test(arguments: [true, false]) func nothingElseIsOpened(git: Bool) async throws {
        let root = try await folder(git: git)
        defer { try? FileManager.default.removeItem(atPath: root) }
        for p in ["../../etc/hosts", "/etc/hosts", "disari", "node_modules/x/i.js", ".gizli/b", "yok.txt", "src", ""] { #expect(await ProjectFiles.place(of: p, in: root) == nil, "\(p)") }
        let env = try #require(await ProjectFiles.place(of: ".env", in: root))
        #expect(ProjectFiles.isSecret(".env", env.file, in: root))
        if let link = await ProjectFiles.place(of: "masum.txt", in: root) { #expect(ProjectFiles.isSecret("masum.txt", link.file, in: root), "a link to a secret is one") }
        #expect(await ProjectFiles.root(of: NSHomeDirectory()) == nil)
        #expect(await ProjectFiles.root(of: NSHomeDirectory() + "/Documents") == nil)
    }

    @Test func everyKindIsTold() async throws {
        let root = try await folder(git: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        func read(_ name: String, size: Int = 10) -> ProjectFiles.Found { ProjectFiles.read(URL(fileURLWithPath: root + "/" + name), name: (name as NSString).lastPathComponent, size: size) }
        guard case .text("let a = 1\n", false) = read("src/a.swift") else { Issue.record("text"); return }
        guard case .text(let json, true) = read("ayar.json"), json.contains("mavi"), !json.contains("hunter2") else { Issue.record("cleaned"); return }
        guard case .picture(let p) = read("logo.svg"), p.width == 1024, p.height == 512, p.mime == "image/png" else { Issue.record("picture"); return }
        guard case .nothing(.other) = read("x.bin") else { Issue.record("binary"); return }
        guard case .nothing(.tooLarge) = read("src/a.swift", size: 5_000_000) else { Issue.record("large"); return }
        // `ts` is also the ending of a kind of video.
        try "const a: number = 1".write(toFile: root + "/src/b.ts", atomically: true, encoding: .utf8)
        guard case .text = read("src/b.ts") else { Issue.record("TypeScript"); return }
    }

    @Test func thePhoneLooksThroughTheProject() async throws {
        let root = try await folder(git: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let b = try await Bench()
        _ = try await b.service.updateSession(id: "s1", cwd: root + "/src", name: nil, enabled: true, online: true)
        func ask(_ path: String?) async throws -> FileReport {
            await b.link.clear()
            let q = FileQuery(sessionId: "s1", path: path)
            b.link.phone(.fileQuery(q))
            return try await eventually(path ?? "tree") { await b.link.sent.compactMap { if case .fileReport(let r) = $0, r.query == q { r } else { nil } }.first }
        }
        let tree = try await ask(nil)
        #expect(tree.kind == .tree && tree.text?.contains("src/a.swift") == true && tree.more == nil)
        #expect(try await ask("src/a.swift").text == "let a = 1\n")
        let env = try await ask(".env")
        #expect(env.kind == .secret && env.text == nil && env.file == nil)
        #expect(try await ask("masum.txt").kind == .secret)
        #expect(try await ask("../../etc/hosts").kind == .gone)
        let logo = try await ask("logo.svg"), again = try await ask("logo.svg")
        #expect(logo.kind == .picture && logo.file?.mime == "image/png" && logo.file == again.file, "sent once")
        // Too long for a message.
        try String(repeating: "satır\n", count: 20_000).write(toFile: root + "/uzun.txt", atomically: true, encoding: .utf8)
        let long = try await ask("uzun.txt"), blob = try #require(long.file?.id)
        let sent = try await b.link.download(blob)
        #expect(long.text == nil && sent.count == long.size)
    }

    @Test func anAnswerOfALaterMacCanBeRead() throws {
        let m = try JSONDecoder().decode(Message.self, from: Data(#"{"type":"fileReport","body":{"sessionId":"s","path":"a","kind":"hologram"}}"#.utf8))
        #expect(m == .fileReport(FileReport(FileQuery(sessionId: "s", path: "a"), .other)))
    }

    @Test func aLongFileIsCleanedInTime() async throws {
        let root = try await folder(git: false)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let text = String(repeating: "    let value = try await reader.next(after: token) // comment 123\n", count: 14_000)
        try text.write(toFile: root + "/uzun.swift", atomically: true, encoding: .utf8)
        let t = ContinuousClock().measure { _ = ProjectFiles.read(URL(fileURLWithPath: root + "/uzun.swift"), name: "uzun.swift", size: text.utf8.count) }
        print("CLEANED", text.utf8.count, t)
        #expect(t < .seconds(6))
    }
}
