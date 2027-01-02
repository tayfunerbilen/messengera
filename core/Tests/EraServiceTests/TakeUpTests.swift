import EraCore
import Foundation
import Testing
@testable import EraService

private extension Service {
    func runsInBackground(_ id: String) { state.background = [id: ""] }
}

/// The process of a session ends while it waits for an answer, and another one goes on with the conversation.
@Suite struct TakeUpTests {
    private func ask(_ b: Bench, _ kind: RequestKind = .call, session: String = "s1", outlives: Bool = true) async throws -> EraRequest {
        var i = b.input(kind, session: session)
        i.outlives = outlives ? true : nil
        let id = try await b.service.createRequest(i, fromPlugin: true)
        return try await eventually("request on the phone") { await b.link.requests.last { $0.id == id } }
    }

    @Test func theNewestQuestionStaysAndTheRestIsTakenBack() async throws {
        let b = try await Bench()
        let first = try await ask(b), permission = try await ask(b, .permission, outlives: false), last = try await ask(b), other = try await ask(b, session: "s2")
        let taken = await b.service.takeUp("s1")
        #expect(taken.requestId == last.id && taken.question == "Göndereyim mi?")
        for (r, s) in [(first, RequestStatus.cancelled), (permission, .cancelled), (last, .open), (other, .open)] { #expect(await b.status(r.id) == s) }
        b.link.phone(.decision(b.phone.decide(last, .allow)))
        _ = try await eventually { await b.status(last.id) == .decided ? true : nil }
        #expect(try await b.service.wait(last.id, timeoutMs: 0).outcome?.verdict == .allow)
    }

    @Test func anAnswerThatNobodyHeardIsStillThere() async throws {
        let b = try await Bench()
        let r = try await ask(b)
        b.link.phone(.decision(b.phone.decide(r, .allow)))
        _ = try await eventually { await b.status(r.id) == .decided ? true : nil }
        #expect(await b.service.takeUp("s1").requestId == r.id)
        // Claude has it now.
        await b.service.markApplied(r.id)
        #expect(await b.service.takeUp("s1").requestId == nil)
    }

    @Test func anAnswerThatWasHeardComesOnlyOnce() async throws {
        let b = try await Bench()
        let r = try await ask(b)
        let heard = Task { try await b.service.wait(r.id, timeoutMs: 60_000) }
        try await b.settle()
        b.link.phone(.decision(b.phone.decide(r, .allow)))
        #expect(try await heard.value.outcome?.verdict == .allow)
        #expect(await b.service.takeUp("s1").requestId == nil)
    }

    @Test func whatSomebodyStillWaitsForStays() async throws {
        let b = try await Bench()
        let r = try await ask(b, outlives: false)
        let heard = Task { try await b.service.wait(r.id, timeoutMs: 60_000) }
        try await b.settle()
        #expect(await b.service.takeUp("s1").requestId == nil)
        b.link.phone(.decision(b.phone.decide(r, .allow)))
        #expect(try await heard.value.outcome?.verdict == .allow)
    }

    @Test func anOldAnswerIsNotBroughtUpAgain() async throws {
        let b = try await Bench()
        let r = try await ask(b)
        b.link.phone(.decision(b.phone.decide(r, .allow)))
        _ = try await eventually { await b.status(r.id) == .decided ? true : nil }
        await b.pass(25 * 3600)
        #expect(await b.service.takeUp("s1").requestId == nil)
    }

    /// An update of the service ends the sessions that it runs. Their goodbye must not take the question from the phone.
    @Test(arguments: [true, false]) func aQuestionOutlastsAnUpdate(isOwn: Bool) async throws {
        let b = try await Bench()
        try await b.online()
        let r = try await ask(b)
        if isOwn { await b.service.runsInBackground("s1") }
        let service = b.service
        b.starter.onStop.value = { _ = try await service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: true, online: false, endReason: "closed") }
        await b.service.stop()
        let again = try await Bench(home: b.home, paired: false)
        #expect(await again.status(r.id) == (isOwn ? .open : .cancelled))
        #expect(await again.service.takeUp("s1").requestId == (isOwn ? r.id : nil))
    }

    /// Work goes on by itself after an update, once. A session that had nothing to do stays quiet.
    @Test(arguments: ["work", "idle", "question", "foreign", "late"]) func workThatWasCutGoesOn(_ what: String) async throws {
        let b = try await Bench()
        try await b.online()
        if what != "foreign" { await b.service.runsInBackground("s1") }
        if what != "idle" { try await b.service.updateActivity(EraJSON.decode(ActivityInput.self, from: Data(#"{"sessionId":"s1","phase":"working"}"#.utf8))) }
        let r = what == "question" ? try await ask(b) : nil
        await b.service.stop()
        let again = try await Bench(home: b.home, paired: false)
        if what == "late" { await again.pass(2 * 3600) }
        let taken = await again.service.takeUp("s1")
        #expect(taken.wasCut == (what == "work" ? true : nil)); #expect(taken.requestId == r?.id)
        #expect(await again.service.takeUp("s1").wasCut == nil)
    }

    @Test func aGoodbyeTakesEverythingBackOtherwise() async throws {
        let b = try await Bench()
        try await b.online()
        await b.service.runsInBackground("s1")
        let r = try await ask(b)
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: true, online: false, endReason: "closed")
        #expect(await b.status(r.id) == .cancelled)
    }
}
