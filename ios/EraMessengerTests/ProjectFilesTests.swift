import EraCore
import Foundation
import Testing
@testable import EraMessenger

@Suite struct ProjectFilesTests {
    private let tree = FileTree(["b.txt", "a10.txt", "a2.txt", "src/main/java/App.java", "src/main/java/ui/Liste.java", "docs/plan.md", "docs/alt/İade notu.md"])

    @Test func foldersComeFirstAndOpenOneByOne() {
        #expect(tree.rows(open: []).map(\.name) == ["docs", "src/main/java", "a2.txt", "a10.txt", "b.txt"])
        let rows = tree.rows(open: ["docs", "src/main/java"])
        #expect(rows.map(\.name) == ["docs", "alt", "plan.md", "src/main/java", "ui", "App.java", "a2.txt", "a10.txt", "b.txt"])
        #expect(rows.map(\.depth) == [0, 1, 1, 0, 1, 1, 0, 0, 0])
        #expect(Set(rows.map(\.id)).count == rows.count)
        // An open folder within a closed one is not seen.
        #expect(tree.rows(open: ["docs/alt"]).count == 5)
    }

    @Test func aFileIsFoundByItsNameThenByItsFolder() {
        #expect(tree.found("java").map(\.path) == ["src/main/java/App.java", "src/main/java/ui/Liste.java"])
        #expect(tree.found("iade").map(\.name) == ["İade notu.md"])
        #expect(tree.found("docs plan").map(\.name) == ["plan.md"])
        #expect(tree.found("  ").isEmpty && tree.found("yok").isEmpty)
    }

    @Test func aLargeProjectIsReadAtOnce() {
        let files = (0..<20_000).map { "src/modul\($0 % 300)/alt\($0 % 7)/Dosya\($0).swift" }
        let t = ContinuousClock().measure { #expect(FileTree(files).rows(open: ["src"]).count == 301) }
        #expect(t < .seconds(4), "\(t)")
    }

    @Test func codeKeepsEveryLineAndCharacter() {
        let text = "/* iki\nsatır */\nlet a = \"x\"\n\n\treturn 1 // son\n"
        let lines = CodeLines(text, .code).lines.map { String($0.characters) }
        #expect(lines == ["/* iki", "satır */", "let a = \"x\"", "", "    return 1 // son"])
        #expect(CodeLines(text, .code).lines[0].runs.first?.foregroundColor == CodeText.Kind.comment.color)
        #expect(CodeLines("", .plain).lines.count == 1)
        #expect(CodeLines(text, .code).columns == 19 && CodeLines("ığ\n日本", .plain).columns == 4)
        #expect(CodeLines(String(repeating: "a", count: 50_000), .plain).lines[0].characters.count < 4_000)
    }

    @Test func aLongFileIsColouredInTime() {
        let text = String(repeating: "    let value = try await reader.next(after: token) // comment 123\n", count: 14_000)
        let t = ContinuousClock().measure { #expect(CodeLines(text, .code).lines.count == 14_000) }
        #expect(t < .seconds(8), "\(t)")
    }

    @Test func languagesAreKnownByName() {
        #expect(CodeText.languageOfFile("a/Dockerfile") == .hash && CodeText.languageOfFile("Makefile") == .hash && CodeText.languageOfFile("x/App.swift") == .code)
        #expect(CodeText.languageOfFile("L.xcstrings") == .json && CodeText.languageOfFile("LICENSE") == nil)
    }
}
