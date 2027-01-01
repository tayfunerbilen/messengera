import EraCore
import Foundation
import Testing
@testable import EraMessenger

struct CallWorkTests {
    private func text(_ work: CallWork.State?, _ phase: SessionActivity.Phase, _ step: String? = nil, cause: SessionActivity.Cause? = nil) -> CallWorkText? {
        var store = ActivityStore()
        let now = Millis.now
        store.apply(.activity(SessionActivity(sessionId: "s", phase: phase, text: step, cause: cause, until: nil, since: now, at: now, rev: 1)), now: now)
        let status = ChatStatus(problem: nil, session: SessionInfo(id: "s", name: "S", project: "p", isEnabled: true, isOnline: true), live: store.current("s", now: now))
        return CallWorkText(work: work, status: status, line: status.line(now: now))
    }

    @Test func itSaysThatTheWordsArrivedAndWhatIsBeingDone() {
        #expect(text(.waiting, .working, "Right now: Runs the tests")?.step == "Runs the tests")
        #expect(text(.working, .working, "Right now: Runs the tests")?.step == "Runs the tests")
        #expect(text(.waiting, .working)?.title != text(.working, .working)?.title)
        #expect(text(.done, .idle)?.isDone == true)
    }

    @Test func withoutWorkOfTheirsOnlyTheStepStandsThere() {
        #expect(text(nil, .working, "Right now: Runs the tests")?.title == "Runs the tests")
        #expect(text(nil, .working, "Right now: Runs the tests")?.step == nil)
        #expect(text(nil, .idle) == nil)
        #expect(text(.gone, .waitingForYou) == nil)
        #expect(text(nil, .waitingAtMac, cause: .permission) == nil)
    }

    @Test func itSaysWhoseTurnItIs() {
        #expect(CallTurnText(stage: .talking(.listening), isMuted: false) == .listening)
        #expect(CallTurnText(stage: .talking(.listening), isMuted: true) == .muted)
        // Muted after the question: the answer to it is on its way.
        #expect(CallTurnText(stage: .talking(.thinking), isMuted: true) == .thinking)
        #expect(CallTurnText(stage: .talking(.speaking), isMuted: true) == .speaking)
        #expect(CallTurnText(stage: .reconnecting, isMuted: true) == nil && CallTurnText(stage: .talking(nil), isMuted: false) == nil)
    }

    @Test func aWindowAtTheMacIsNamedWhileTheyWait() {
        #expect(text(.working, .waitingAtMac, cause: .permission)?.title.contains("Mac") == true)
    }
}
