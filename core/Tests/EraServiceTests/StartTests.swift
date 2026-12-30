import EraCore
import Foundation
import Testing
@testable import EraService

@Suite struct StartTests {
    private func states(_ b: Bench) async -> [StartState] { await b.link.sent.compactMap { if case .startState(let s) = $0 { s } else { nil } } }
    private func options(_ b: Bench) async -> StartOptions? { await b.link.sent.compactMap { if case .startOptions(let o) = $0 { o } else { nil } }.last }
    private func end(_ b: Bench) async throws -> StartState { try await eventually("the start is over") { await states(b).last { $0.phase == .started || $0.phase == .failed } } }

    /// Claude as it is: the new session reports in and leaves, and comes back once the app has opened it.
    private func works(_ b: Bench, process: Int32 = 71) {
        b.processes.value[process] = 5
        b.starter.onCreate.value = { [service = b.service] id in
            _ = try await service.updateSession(id: id, cwd: "/tmp/proje", name: nil, enabled: true, online: true, pid: 70)
            _ = try await service.updateSession(id: id, cwd: "/tmp/proje", name: nil, enabled: true, online: false, endReason: "closed", pid: 70)
        }
        b.starter.onOpen.value = { [service = b.service] id in
            _ = try await service.updateSession(id: id, cwd: "/tmp/proje", name: nil, enabled: true, online: true, pid: process)
        }
    }

    @Test func startsWithTheFirstMessage() async throws {
        let b = try await Bench()
        b.starter.run("/c/Claude")
        works(b)
        let r = StartRequest(projectId: "/tmp/proje", text: "  Testleri çalıştır ")
        b.link.phone(.start(r))
        #expect(try await end(b) == StartState(id: r.id, phase: .started))
        #expect(await states(b).map(\.phase) == [.opening, .started])
        #expect(b.starter.created.value == ["Testleri çalıştır"])
        #expect(b.starter.opened.value == [.init(id: r.id, folder: "/c/Claude")])
        #expect(try await b.inbox(r.id).text == "Testleri çalıştır")
        let chat = try #require(await b.link.chats.last { $0.sessionId == r.id })
        #expect(chat.author == .user && chat.delivery == .queued)
    }

    @Test func startsWithoutAMessage() async throws {
        let b = try await Bench()
        works(b)
        let r = StartRequest(projectId: "/tmp/proje", text: " ")
        b.link.phone(.start(r))
        #expect(try await end(b).phase == .started)
        #expect(b.starter.created.value == ["Yeni sohbet"])
        #expect(await !b.link.chats.contains { $0.sessionId == r.id })
    }

    @Test func aRepeatedMessageStartsOneSession() async throws {
        let b = try await Bench()
        works(b)
        let r = StartRequest(projectId: "/tmp/proje", text: "Merhaba")
        b.link.phone(.start(r)); b.link.phone(.start(r))
        _ = try await end(b)
        b.link.phone(.start(r))
        try await b.settle()
        #expect(b.starter.created.value.count == 1)
        #expect(await states(b).last?.phase == .started)
    }

    @Test func onlyOfferedFoldersAndGoodIds() async throws {
        let b = try await Bench()
        works(b)
        b.link.phone(.start(StartRequest(projectId: "/etc", text: "Merhaba")))
        #expect(try await end(b).failure == .folder)
        b.link.phone(.start(StartRequest(id: "--resume", projectId: "/tmp/proje", text: "Merhaba")))
        try await b.settle()
        #expect(b.starter.created.value.isEmpty)
        #expect(await !states(b).contains { $0.id == "--resume" })
    }

    @Test func theChosenAccountCounts() async throws {
        let b = try await Bench()
        b.starter.run("/c/Claude", "/c/Claude-2")
        works(b)
        b.link.phone(.start(StartRequest(projectId: "/tmp/proje", text: "Merhaba")))
        #expect(try await end(b).failure == .appClosed)
        let r = StartRequest(projectId: "/tmp/proje", appId: "/c/Claude-2", text: "Merhaba")
        b.link.phone(.start(r))
        _ = try await eventually { await states(b).first { $0.id == r.id && $0.phase == .started } }
        #expect(b.starter.opened.value == [.init(id: r.id, folder: "/c/Claude-2")])
        let gone = StartRequest(projectId: "/tmp/proje", appId: "/c/Claude-3", text: "Merhaba")
        b.link.phone(.start(gone))
        #expect(try await eventually { await states(b).last { $0.id == gone.id && $0.phase == .failed } }.failure == .appClosed)
    }

    @Test func saysWhenItOpenedInAnotherAccount() async throws {
        let b = try await Bench()
        b.starter.run("/c/Claude", "/c/Claude-2")
        b.starter.homes.value = [71: "/c/Claude"]
        works(b)
        let r = StartRequest(projectId: "/tmp/proje", appId: "/c/Claude-2", text: "Merhaba")
        b.link.phone(.start(r))
        _ = try await end(b)
        #expect(await b.link.chats.contains { $0.sessionId == r.id && $0.author == .system && $0.text == "Bu sohbet Claude hesabında açıldı." })
    }

    @Test func tellsThatTheMacAsks() async throws {
        let b = try await Bench()
        works(b)
        b.starter.takes.value = .milliseconds(1_800)
        b.link.phone(.start(StartRequest(projectId: "/tmp/proje", text: "Merhaba")))
        _ = try await end(b)
        #expect(await states(b).map(\.phase) == [.opening, .waitsForMac, .opening, .started])
    }

    @Test func aRefusalMakesNoSession() async throws {
        let b = try await Bench()
        b.starter.run("/c/Claude", "/c/Claude-2")
        works(b)
        b.starter.mayOpen.value = false
        b.link.phone(.start(StartRequest(projectId: "/tmp/proje", appId: "/c/Claude-2", text: "Merhaba")))
        #expect(try await end(b).failure == .appAccess)
        b.starter.mayRead.value = false
        let r = StartRequest(projectId: "/tmp/proje", appId: "/c/Claude", text: "Merhaba")
        b.link.phone(.start(r))
        #expect(try await eventually { await states(b).last { $0.id == r.id && $0.phase == .failed } }.failure == .folderAccess)
        #expect(b.starter.created.value.isEmpty)
    }

    @Test func theMessageFailsWhenClaudeDoesNotOpen() async throws {
        let b = try await Bench()
        works(b)
        b.starter.problem.value = StartProblem(.notOpened)
        let r = StartRequest(projectId: "/tmp/proje", text: "Merhaba")
        b.link.phone(.start(r))
        #expect(try await end(b).failure == .notOpened)
        #expect(await b.link.chats.last { $0.id == r.id }?.delivery == .failed)
        // Opened later by hand, the session does not do it after all.
        try await b.online(r.id)
        #expect(await b.service.inbox(r.id, timeoutMs: 0).isEmpty)
    }

    @Test func withoutThePluginThereIsNoChat() async throws {
        let b = try await Bench()
        b.link.phone(.start(StartRequest(projectId: "/tmp/proje", text: "Merhaba")))
        #expect(try await end(b).failure == .noPlugin)
        #expect(b.starter.opened.value.isEmpty)
    }

    @Test func offersFoldersAndAccounts() async throws {
        let b = try await Bench()
        b.starter.run("/c/Claude", "/c/Claude-2")
        b.starter.homes.value = [71: "/c/Claude"]
        b.processes.value[71] = 5
        _ = try await b.service.handle(SocketCommand(cmd: "plugin.session", args: .object(["sessionId": .string("s1"), "cwd": .string("/tmp/proje"), "enabled": .bool(true), "online": .bool(true),
                                                                                           "pid": .int(71), "account": .string("a@example.com")])))
        b.link.phone(.startQuery)
        let o = try await eventually { await options(b) }
        #expect(o.projects.map(\.id) == ["/tmp/proje"])
        #expect(o.apps.map(\.name) == ["a@example.com", "Claude-2"])
        #expect(o.apps.map(\.chats.count) == [1, 0])
    }

    @Test func theSwitchForTheMac() async throws {
        let b = try await Bench()
        #expect(await b.link.snapshots.last?.starts == StartSettings(isAutomatic: false))
        b.link.phone(.startSettings(StartSettings(isAutomatic: true)))
        _ = try await eventually { await b.link.sent.contains(.startSettings(StartSettings(isAutomatic: true))) ? true : nil }
        let reply = try await b.service.handle(SocketCommand(cmd: "plugin.starts", args: nil))
        #expect(reply.body["isAutomatic"] == .bool(true))
    }

    @Test func titles() {
        #expect(Service.title("Merhaba") == "Merhaba")
        #expect(Service.title("\n  Giriş   sayfasını düzelt\nsonra test et") == "Giriş sayfasını düzelt")
        #expect(Service.title("Giriş sayfasındaki hatayı bul ve düzelt, sonra testleri çalıştır").count <= 41)
        #expect(Service.title("--help") == "help")
        #expect(Service.title("/") == "Yeni sohbet")
    }

    @Test func readsTheArgumentsOfAProcess() {
        let raw: [UInt8] = [3, 0, 0, 0] + Array("/a/Claude\0\0\0\0Claude\0--user-data-dir=/x y\0\0SECRET=1\0".utf8)
        #expect(ClaudeDesktop.arguments(in: raw[...]) == ["Claude", "--user-data-dir=/x y", ""])
        #expect(ClaudeDesktop.arguments(of: getpid()) == CommandLine.arguments)
    }

    @Test func offersOnlyFoldersOfTheUser() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("era-home-\(UUID().uuidString.prefix(6))").path
        for f in ["Documents/uygulama", "Documents/uygulama/.claude/worktrees/a", "Library/x", "eski", "yeni", ".claude/projects/\(home.map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined())-yeni"] {
            try FileManager.default.createDirectory(atPath: "\(home)/\(f)", withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(atPath: home) }
        try Data().write(to: URL(fileURLWithPath: "\(home)/.claude/projects/\(home.map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined())-yeni/a.jsonl"))
        let trusted = ["Documents/uygulama", "Documents/uygulama/.claude/worktrees/a", "Library/x", "yeni", "silinmiş"]
        var all = Dictionary(uniqueKeysWithValues: trusted.map { ("\(home)/\($0)", ["hasTrustDialogAccepted": true]) })
        all["\(home)/eski"] = ["hasTrustDialogAccepted": false]
        try JSONEncoder().encode(["projects": all]).write(to: URL(fileURLWithPath: "\(home)/.claude.json"))
        var d = ClaudeDesktop()
        d.home = home; d.configFolder = nil
        #expect(await d.projects() == [StartProject(id: "\(home)/yeni", name: "yeni", place: "~"), StartProject(id: "\(home)/Documents/uygulama", name: "uygulama", place: "~/Documents")])
    }
}
