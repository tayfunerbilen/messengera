import EraCore
import Foundation
import Testing
@testable import EraMessenger

@Suite struct MarkdownTests {
    private func read(_ text: String) throws -> [MarkdownBlock] { try #require(MarkdownBlock.all(in: text)) }
    private func words(_ b: MarkdownBlock) -> String { String(b.text.characters) }

    @Test func marksBecomeBlocks() throws {
        let b = try read("# Baş **lık**\n\nbir\niki `a*b*`\n\n1. üç\n   - dört\n\n     beş\n2. altı\n\n- [x] yedi\n- [ ] sekiz\n\n> dokuz\n\n---\n\n```swift\nlet a = 1\n\n```\n")
        #expect(b.map(words) == ["Baş lık", "bir iki a*b*", "üç", "dört", "beş", "altı", "yedi", "sekiz", "dokuz", "", "let a = 1"])
        #expect(b.map(\.kind) == [.heading(1)] + Array(repeating: .paragraph, count: 8) + [.rule, .code])
        #expect(b.map(\.marker) == [nil, nil, .number(1), .bullet, nil, .number(2), .box(isDone: true), .box(isDone: false), nil, nil, nil])
        #expect(b.map(\.depth) == [0, 0, 1, 2, 2, 1, 1, 1, 0, 0, 0])
        #expect(b.map(\.quotes) == [0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0])
        #expect(b.map(\.id) == Array(0..<11))
    }

    @Test func emptyCellsKeepTheirPlace() throws {
        let b = try read("| A | B |\n|---|--:|\n| 1 | |\n| | **x** |\n\n| C |\n|---|\n| 2 |")
        #expect(b.count == 2, "two tables behind each other are not one")
        guard case .table(let t) = b[0].kind else { Issue.record("no table"); return }
        #expect(t.columns == [.leading, .trailing])
        #expect(t.rows.map { $0.map { String($0.characters) } } == [["A", "B"], ["1", ""], ["", "x"]])
    }

    @Test func picturesAreTheirWords() throws {
        let b = try read("![Ana ekran](a.png)\n\n| | |\n|---|---|\n| <img src=\"a.png\"> | <img src=\"b.png\" alt=\"\"> |\n| <img src=\"c.png\" alt=\"Arama\"> | iki |\n\n<p><img alt=\"Logo\" src=\"d\"></p>")
        #expect(words(b[0]) == "Ana ekran")
        guard case .table(let t) = b[1].kind else { Issue.record("no table"); return }
        #expect(t.shown.map { $0.cells.map { String($0.characters) } } == [["Arama", "iki"]])
        #expect(t.shown.map(\.isHead) == [false])
        #expect(words(b[2]) == "Logo")
    }

    @Test func nothingIsLostThatOnlyLooksLikeATag() throws {
        #expect(try read("Array<String> ve<br>List<T>").map(words) == ["Array<String> ve\nList<T>"])
        #expect(try read("<p align=\"center\">Merhaba &amp; <b>hoş geldin</b></p>\n\n<!-- gizli -->\n\nson").map(words) == ["Merhaba & hoş geldin", "son"])
    }

    @Test func onlyAddressesThatLeadSomewhereCanBeTapped() throws {
        let b = try read("[a](https://iyi.example) [b](docs/x.md) [c](#adımlar) [d](era://pair?x=1) [e](javascript:1)")
        #expect(b[0].text.runs.compactMap(\.link).map { String($0.absoluteString.prefix(8)) }.count == 2)
        #expect(words(b[0]) == "a b c d e")
    }

    @Test func headingsCanBeFound() throws {
        let b = try read("# Plan\n\n## Ne olacak?\n\n## Ne olacak?\n")
        #expect(b.map(\.anchor) == ["plan", "ne-olacak", "ne-olacak-1"])
    }

    @Test func valuesAtTheTopStandInABox() throws {
        let b = try read("---\nname: x\ntags: [a]\n---\n# Baş\n")
        #expect(b.map(\.kind) == [.code, .heading(1)])
        #expect(words(b[0]) == "name: x\ntags: [a]")
        #expect(try read("---\n\nmetin\n\n---\n").map(\.kind) == [.rule, .paragraph, .rule])
    }

    @Test func columnsFit() {
        #expect(MarkdownTableLayout.widths([50, 50], in: 300) == [150, 150])
        let w = MarkdownTableLayout.widths([60, 900, 40], in: 360)
        #expect(abs(w.reduce(0, +) - 360) < 0.01 && w[0] >= 60 && w[2] >= 40, "the long one is broken, the short ones stay")
        #expect(MarkdownTableLayout.widths([900, 900, 900, 900], in: 360) == [280, 280, 280, 280], "scrolled")
    }

    @Test func otherFilesAreLeftToTheSystem() async {
        func file(_ name: String, _ mime: String = "text/plain") -> EraCore.Attachment { .init(id: UUID().uuidString, number: 1, name: name, mime: mime, size: 9) }
        #expect(await MarkdownDocument.read(file("a.md"), Data("# A".utf8)) != nil)
        #expect(await MarkdownDocument.read(file("NOTES", "text/markdown"), Data("# A".utf8)) != nil)
        #expect(await MarkdownDocument.read(file("a.txt"), Data("# A".utf8)) == nil)
        #expect(await MarkdownDocument.read(file("a.md"), Data([0xFF, 0xFE, 0x00])) == nil)
        #expect(await MarkdownDocument.read(file("a.md"), Data()) == nil)
    }
}
