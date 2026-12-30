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

    @Test func startsWhatWasChosenAndRemembersIt() throws {
        let s = starts()
        s.receive(.startOptions(StartOptions(projects: [web, api], apps: [one, two])))
        #expect(s.chosenProject == web && s.chosenApp == one)
        s.project = "/a"; s.app = "2"
        s.start(" Merhaba ")
        let r = try #require(requests.first)
        #expect(r.projectId == "/a" && r.appId == "2" && r.text == "Merhaba" && s.progress == .opening)
        s.start("Merhaba")
        #expect(requests.count == 1)
        s.receive(.startState(StartState(id: r.id, phase: .waitsForMac)))
        #expect(s.progress == .waitsForMac)
        s.receive(.startState(StartState(id: "other", phase: .started)))
        #expect(s.started == nil)
        s.receive(.startState(StartState(id: r.id, phase: .started)))
        #expect(s.started == r.id && s.progress == nil)

        let next = starts()
        next.receive(.startOptions(StartOptions(projects: [web, api], apps: [one, two])))
        #expect(next.chosenProject == api && next.chosenApp == two)
        // Closed meanwhile.
        next.receive(.startOptions(StartOptions(projects: [web], apps: [one])))
        #expect(next.chosenProject == web && next.chosenApp == nil)
    }

    @Test func asksAgainAfterALostConnection() throws {
        let s = starts()
        s.connected()
        #expect(sent.all.isEmpty)
        s.receive(.startOptions(StartOptions(projects: [web], apps: [])))
        s.start("Merhaba")
        s.connected()
        #expect(requests.count == 2 && requests[0] == requests[1])
        s.receive(.startState(StartState(id: requests[0].id, phase: .failed, failure: .appClosed)))
        #expect(s.progress == .failed(SessionStarts.words(.appClosed)))
        s.connected()
        #expect(requests.count == 2)
        // The Mac has refused that one for good.
        s.start("Merhaba")
        #expect(requests.count == 3 && requests[2].id != requests[0].id)
    }

    @Test func theSwitch() {
        let s = starts()
        s.receive(snapshot(StartSettings(isAutomatic: false)))
        s.setAutomatic(true)
        #expect(sent.all == [.startSettings(StartSettings(isAutomatic: true))] && s.settings?.isAutomatic == true)
    }
}
