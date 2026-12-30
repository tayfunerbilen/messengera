import EraCore
import Foundation
import Testing
@testable import EraService

@Suite struct GitTests {
    @Test func aRepositoryHasAPage() {
        for remote in ["git@github.com:demir/site.git", "https://github.com/demir/site.git", "https://demir:ghp_gizli@github.com/demir/site", "ssh://git@github.com:22/demir/site.git"] {
            #expect(Git.page(of: remote) == "https://github.com/demir/site")
        }
        #expect(Git.page(of: "https://git.example.com:8443/a/b.git") == "https://git.example.com:8443/a/b")
        for remote in ["", "/Users/a/depo.git", "../depo", "file:///a/b.git"] { #expect(Git.page(of: remote) == nil) }
    }

    @Test func aProjectSaysHowItStands() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "git \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appending(path: "alt"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func git(_ a: String...) async { _ = await Tools.run("/usr/bin/git", ["-c", "user.name=T", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false"] + a, folder: root, timeout: 20) }
        func write(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: root.appending(path: name)) }

        #expect(await Git.state(of: root.path) == nil)
        await git("init", "-q", "-b", "ana dal".replacingOccurrences(of: " ", with: "-"))
        try write("a.txt", "bir\niki\nüç\n")
        let first = try #require(await Git.state(of: root.path))
        #expect(first.branch == "ana-dal" && first.files == 1 && first.added == 3 && first.unpushed == nil && first.page == nil)

        try write("eski.txt", "bir\niki\nüç\ndört\nbeş\n")
        try write("sil.txt", "x\n")
        await git("add", "."); await git("commit", "-qm", "ilk")
        #expect(await Git.state(of: root.path)?.files == 0)
        await git("remote", "add", "origin", "git@github.com:demir/site.git")
        try write("a.txt", "bir\n2\nüç\ndört\n")
        try write("alt/ığ ü.txt", "yeni\nsatır")
        try write("resim.bin", "a\0b")
        await git("mv", "eski.txt", "yeni ad.txt"); await git("rm", "-q", "sil.txt")
        // From a folder inside as well.
        let s = try #require(await Git.state(of: root.appending(path: "alt").path))
        #expect(s.files == 5 && s.added == 4 && s.removed == 2 && s.page == "https://github.com/demir/site")
        let kinds = Dictionary(uniqueKeysWithValues: s.changes.map { ($0.path.precomposedStringWithCanonicalMapping, $0.kind) })
        #expect(kinds == ["a.txt": .changed, "alt/ığ ü.txt": .new, "resim.bin": .new, "yeni ad.txt": .renamed, "sil.txt": .deleted])

        #expect(await Git.change("a.txt", in: root.path).map(\.text) == ["  bir\n- iki\n+ 2\n  üç\n+ dört"])
        let new = try #require(s.changes.first { $0.path.hasPrefix("alt/") }?.path)
        #expect(await Git.change(new, in: root.path).first?.text == "+ yeni\n+ satır")
        #expect(await Git.change("resim.bin", in: root.path).first?.language == "text")
        // Nothing that git did not name is opened.
        #expect(await Git.change("../../etc/hosts", in: root.path).isEmpty)
        #expect(await Git.change("yeni ad.txt.yok", in: root.path).isEmpty)
    }

    @Test func aSecretStaysOnTheMac() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = await Tools.run("/usr/bin/git", ["init", "-q"], folder: root, timeout: 20)
        try Data("API_KEY=abcdefgh12345678\n".utf8).write(to: root.appending(path: "ayar.env"))
        #expect(await Git.change("ayar.env", in: root.path).first?.text.contains("abcdefgh") == false)
    }
}

/// `ERA_GIT_FOLDERS=/a:/b`: how real projects stand, to look at.
@Test(.enabled(if: ProcessInfo.processInfo.environment["ERA_GIT_FOLDERS"] != nil)) func realProjects() async {
    for folder in (ProcessInfo.processInfo.environment["ERA_GIT_FOLDERS"] ?? "").split(separator: ":") {
        let start = Date(), s = await Git.state(of: String(folder))
        print("GIT", (folder as NSString).lastPathComponent, s.map { "\($0.branch ?? "-") files \($0.files) +\($0.added) -\($0.removed) unpushed \($0.unpushed ?? -1) page \($0.page != nil)" } ?? "none", "\(Int(Date().timeIntervalSince(start) * 1000)) ms")
    }
}
