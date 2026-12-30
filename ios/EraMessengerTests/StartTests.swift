import EraCore
import Foundation
import Testing
@testable import EraMessenger

@MainActor @Suite struct StartTests {
    private final class Sent { var all: [Message] = [] }
    private let sent = Sent()
    private let defaults = UserDefaults(suiteName: "starts-\(UUID())")!
    private let web = StartProject(id: "/w", name: "web", place: "~"), api = StartProject(id: "/a", name: "api", place: "~")
    private let one = ClaudeApp(id: "1", name: "bir", chats: []), two = ClaudeApp(id: "2", name: "iki", chats: [])

    private func starts() -> SessionStarts { SessionStarts(defaults: defaults) { [sent] m, _ in sent.all.append(m) } }
    private var requests: [StartRequest] { sent.all.compactMap { if case .start(let r) = $0 { r } else { nil } } }
    private func snapshot(_ s: StartSettings?) -> Snapshot { Snapshot(macName: "Mac", sessions: [], requests: [], messages: [], starts: s) }

    @Test func onlyWithAMacThatCan() {
        let s = starts()
        #expect(!s.isPossible)
        s.receive(snapshot(StartSettings(isAutomatic: true)))
        #expect(s.isPossible && starts().settings?.isAutomatic == true)
        s.receive(snapshot(nil))
        #expect(!s.isPossible && !starts().isPossible)
    }

    private func words(_ text: String) -> ChatMessage { let id = UUID().uuidString.lowercased(); return ChatMessage(id: id, sessionId: id, author: .user, text: text) }
    private func request(_ n: Int) async throws -> StartRequest {
        for _ in 0..<100 where requests.count < n { try await Task.sleep(for: .milliseconds(10)) }
        return try #require(requests.count == n ? requests.last : nil)
    }

    @Test func startsWhatWasChosen() async throws {
        let s = starts()
        s.receive(.startOptions(StartOptions(projects: [web, api], apps: [one, two], newPlace: "~/Documents")))
        #expect(s.chosenProject == nil && s.chosenApp == one)
        s.project = "/a"; s.app = "2"
        let m = words("Merhaba")
        s.start(m)
        let r = try await request(1)
        #expect(r.id == m.id && r.projectId == "/a" && r.projectName == nil && r.appId == "2" && r.text == "Merhaba" && s.progress == .opening && s.message == m)
        s.start(words("Merhaba"))
        s.receive(.startState(StartState(id: r.id, phase: .waitsForMac)))
        #expect(s.progress == .waitsForMac)
        s.receive(.startState(StartState(id: "other", phase: .started)))
        #expect(s.started == nil)
        s.receive(.startState(StartState(id: r.id, phase: .started)))
        #expect(s.started == r.id && s.progress == nil && s.message == nil && requests.count == 1)

        let next = starts()
        next.receive(.startOptions(StartOptions(projects: [web, api], apps: [one, two], newPlace: "~/Documents")))
        #expect(next.chosenProject == nil && next.chosenApp == two)
        // Closed meanwhile, and a Mac that cannot make projects.
        next.receive(.startOptions(StartOptions(projects: [web], apps: [one])))
        #expect(next.chosenProject == web && next.chosenApp == nil)
    }

    @Test func aNewProjectHasANameOrNot() async throws {
        let s = starts()
        s.receive(.startOptions(StartOptions(projects: [web], apps: [one], newPlace: "~/Documents")))
        s.projectName = " Hava "
        s.start(words("Merhaba"))
        let r = try await request(1)
        #expect(r.projectId == nil && r.projectName == "Hava" && r.appId == "1")
        s.receive(.startState(StartState(id: r.id, phase: .failed, failure: .newFolder)))
        s.projectName = " "
        s.tryAgain()
        let again = try await request(2)
        #expect(again.projectName == nil && again.id != r.id && again.text == "Merhaba")
    }

    @Test func projectsOfTheAccountComeFirst() {
        let s = starts(), more = (1...4).map { StartProject(id: "/\($0)", name: "\($0)", place: "~") }
        let app = ClaudeApp(id: "1", name: "bir", chats: [], projects: ["/a", "/4"])
        s.receive(.startOptions(StartOptions(projects: [web, api] + more, apps: [app, two], newPlace: "~/Documents")))
        #expect(s.projects.used.map(\.id) == ["/a", "/4"] && s.projects.others.map(\.id) == ["/w", "/1", "/2", "/3"])
        #expect(s.nearProjects.map(\.id) == ["/a", "/4"])
        s.project = "/2"
        #expect(s.nearProjects.map(\.id) == ["/2", "/a", "/4"])
        s.app = "2"; s.project = nil
        #expect(s.projects.used.isEmpty && s.nearProjects.map(\.id) == ["/w", "/a", "/1"])
    }

    @Test func anotherTryBringsItsFilesAgain() async throws {
        var uploads: [[String]] = []
        let s = SessionStarts(defaults: defaults) { m, files in
            uploads.append(files.map(\.id))
            if uploads.count == 1 { throw RelayError.offline }
            return m
        } send: { [sent] m, _ in sent.all.append(m) }
        s.receive(.startOptions(StartOptions(projects: [web], apps: [], newPlace: "~/Documents")))
        var m = words("")
        m.attachments = [Attachment(id: "f", number: 1, name: "a.jpg", mime: "image/jpeg", size: 1)]
        s.start(m, files: [("f", Data([1]))])
        for _ in 0..<100 where s.progress?.isRunning != false { try await Task.sleep(for: .milliseconds(10)) }
        #expect(requests.isEmpty && s.message == m)
        s.tryAgain()
        let r = try await request(1)
        #expect(uploads.count == 2 && uploads[1] == r.attachments?.map(\.id) && uploads[1] != ["f"])
        s.receive(.startState(StartState(id: r.id, phase: .failed, failure: .notOpened)))
        #expect(s.takeBack()?.attachments.count == 1 && s.message == nil && s.progress == nil)
    }

    @Test func asksAgainAfterALostConnection() async throws {
        let s = starts()
        s.connected()
        #expect(sent.all.isEmpty)
        s.receive(.startOptions(StartOptions(projects: [web], apps: [])))
        s.start(words("Merhaba"))
        _ = try await request(1)
        s.connected()
        #expect(requests.count == 2 && requests[0] == requests[1])
        s.receive(.startState(StartState(id: requests[0].id, phase: .failed, failure: .appClosed)))
        #expect(s.progress == .failed(SessionStarts.words(.appClosed)))
        s.connected()
        #expect(requests.count == 2)
    }

    @Test func theSwitch() {
        let s = starts()
        s.receive(snapshot(StartSettings(isAutomatic: false)))
        s.setAutomatic(true)
        #expect(sent.all == [.startSettings(StartSettings(isAutomatic: true))] && s.settings?.isAutomatic == true)
    }
}
