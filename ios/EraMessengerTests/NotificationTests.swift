import EraCore
import Foundation
import Testing
import UserNotifications
@testable import EraMessenger

@MainActor
@Suite struct NotificationTests {
    private func alert(_ kind: AlertKind?, isComplete: Bool? = true, hash: String? = "h", yes: String? = "Evet, gönder", body: String = "Göndereyim mi?") -> AlertContent {
        AlertContent(title: "Fatura", body: body, sessionId: "s", requestId: "r", kind: kind, isComplete: isComplete, actionHash: hash, yesTitle: yes)
    }

    @Test func onlyASmallQuestionInFullIsDecidedFromANotification() {
        #expect(AlertCategory(alert(nil)) == .message, "from an older Mac")
        #expect(AlertCategory(alert(.yesno)) == .yes)
        #expect(AlertCategory(alert(.yesno, yes: "İzin ver")) == .allow)
        for a in [alert(.decide), alert(.yesno, isComplete: false), alert(.yesno, isComplete: nil), alert(.yesno, hash: nil)] {
            #expect(AlertCategory(a) == .decide && !AlertCategory(a).takesYesNo)
        }
        for c in AlertCategory.all where c.identifier != "yesno" && c.identifier != "yesno.allow" {
            #expect(!c.actions.contains { $0.identifier == AlertAction.yes || $0.identifier == AlertAction.no })
        }
    }

    @Test func theTextIsPlainAndAMissedCallSaysSo() {
        let c = UNMutableNotificationContent()
        c.show(alert(.message, body: "**Form** hazır.\n\nBak: `a.txt`"))
        #expect(c.title == "Fatura" && c.body == "Form hazır.\nBak: a.txt" && c.threadIdentifier == "s" && c.userInfo["requestId"] as? String == "r")
        c.show(alert(.missedCall))
        #expect(c.body == "Cevapsız sesli arama\nGöndereyim mi?")
        c.show(alert(.missedCall, body: "Cevapsız sesli arama"))
        #expect(c.body == "Cevapsız sesli arama")
    }

    @Test func whatIsOnTheScreenDecidesHowItAppears() {
        let m = AppModel(useCallKit: false, demo: ChatState())
        #expect(m.presentation(of: "s", isQuiet: false) == [.list, .sound])
        m.tab = .calls
        #expect(m.presentation(of: "s", isQuiet: false) == [.banner, .list, .sound])
        #expect(m.presentation(of: "s", isQuiet: true) == .list)
        m.open(session: "s")
        #expect(m.presentation(of: "s", isQuiet: false) == [])
        #expect(m.presentation(of: "t", isQuiet: false) == [.banner, .list, .sound])
        m.isCallShown = true
        #expect(m.presentation(of: "t", isQuiet: false) == .list)
    }

    @Test func aHighRiskIsNeverDecidedFromANotification() async {
        let r = EraRequest(id: "r", sessionId: "s", sessionName: "S", kind: .call, risk: .high, title: "", summary: "", prompt: "?", expiresAt: .now + 60_000)
        let m = AppModel(useCallKit: false, demo: ChatState())
        m.store.update { $0.apply(.request(r)) }
        #expect(await m.answerNotification(true, to: alert(.decide, hash: r.actionHash)) != nil)
        #expect(await m.answerNotification(true, to: alert(.yesno, hash: r.actionHash)) != nil, "even if the Mac called it harmless")
        #expect(m.store.state.decisions.isEmpty)
    }

    @Test func readAlsoCoversWhatIsStillOnItsWay() {
        var s = ChatState()
        s.markRead("s", upTo: 10)
        s.apply(.chat(ChatMessage(id: "1", sessionId: "s", author: .agent, text: "a", createdAt: 9)))
        #expect(s.unread("s") == 0)
        s.apply(.chat(ChatMessage(id: "2", sessionId: "s", author: .agent, text: "b", createdAt: 11)))
        #expect(s.unread("s") == 1)
    }

    @Test func theIconCallsTheFirstChatsThatTakeCalls() {
        let rows = (0..<5).map { ChatRow(id: "\($0)", name: "Sohbet \($0)", preview: ChatPreview(kind: .message, text: ""), at: 0, unread: 0, isMarkedUnread: false, isOnline: true, canCall: $0 != 1) }
        #expect(QuickActions.items(rows).map(\.localizedTitle) == ["Sohbet 0", "Sohbet 2", "Sohbet 3"])
    }
}
