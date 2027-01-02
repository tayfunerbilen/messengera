import EraCore
import Foundation
import Testing
@testable import Messengera

@Suite struct WidgetTests {
    private let hour: Millis = 3_600_000, now: Millis = 1_800_000_000_000

    private func glance(_ at: Millis) -> Glance {
        Glance(at: at, chats: [.init(id: "a", name: "A", isAsking: true, since: at), .init(id: "b", name: "B", isAsking: false, since: at)], asking: 1, working: 1, accounts: [
            AccountUsage(id: "x@example.com", limits: [UsageLimit(id: UsageLimit.weekly, percent: 20, resetsAt: at + 48 * hour), UsageLimit(id: UsageLimit.session, percent: 38.7, resetsAt: at + hour)], at: at),
            AccountUsage(id: "y@example.com", limits: [UsageLimit(id: UsageLimit.weekly, percent: 90, resetsAt: at + 72 * hour)], at: at),
        ])
    }

    @Test func showsWhatIsLeftOfTheChosenLimit() {
        let g = glance(now)
        #expect(Entry(date: now.date, glance: g).left == 62)
        #expect(Entry(date: now.date, glance: g, choice: .weekly).left == 80)
        // That account has no limit of five hours.
        #expect(Entry(date: now.date, glance: g, account: "y@example.com").left == 10)
        // An account that is gone.
        #expect(Entry(date: now.date, glance: g, account: "z@example.com").left == 62)
        #expect(Entry(date: now.date, glance: nil).left == nil)
    }

    @Test func changesByItselfWithTheTime() {
        let g = glance(now), all = Entry.all(g, now: now.date)
        #expect(all.map(\.date) == [now, now + hour, now + Glance.life, now + 48 * hour, now + 72 * hour].map(\.date))
        #expect(all[0].left == 62 && all[0].resetsAt == now + hour && all[1].left == 100 && all[1].resetsAt == nil)
        // Work without news is no longer shown, a question is.
        #expect(all[1].chats.map(\.id) == ["a", "b"] && all[1].working == 1)
        #expect(all[2].chats.map(\.id) == ["a"] && all[2].working == 0 && all[2].asking == 1)
    }

    @Test func anOldPushChangesNothing() {
        #expect(glance(2).isNewer(than: nil) && glance(2).isNewer(than: glance(1)) && !glance(1).isNewer(than: glance(2)) && !glance(1).isNewer(than: glance(1)))
    }

    @Test func aTapLeadsToTheChat() throws {
        for l in [WidgetLink.chat("a b/ç&id=c"), .usage] { #expect(WidgetLink(l.url) == l) }
        for s in ["messengera://chat", "messengera://chat?id=", "messengera://pair?x=1", "https://chat?id=a"] { #expect(try WidgetLink(#require(URL(string: s))) == nil) }
    }

    @MainActor @Test func onlyAChatThatIsThereIsOpened() {
        var s = ChatState()
        s.apply(.session(SessionInfo(id: "s", name: "Fatura", project: "", isEnabled: true, isOnline: true)))
        let m = AppModel(useCallKit: false, demo: s)
        m.open(.chat("other"))
        #expect(m.chat == nil)
        m.open(.chat("s"))
        #expect(m.chat == "s" && m.tab == .chats)
        m.open(.usage)
        #expect(m.tab == .settings && m.settingsPage == .usage)
    }

    @Test func onlyThisPhoneReadsTheCard() throws {
        func pairing() -> Pairing { Pairing(config: RelayConfig(relay: "http://localhost:1", room: "r", token: "t", rootKey: SecureChannel.newRootKey().base64url), macName: "Mac") }
        let mine = pairing(), card = WorkCard(at: now, sessionId: "a", name: "Fatura", since: now - hour, isAsking: true, jobs: 3, others: 1)
        // As iOS hands it on from the push of the Mac.
        let push = try JSONEncoder().encode(["era": mine.config.channel(role: .mac).sealPush(card, kind: "card")])
        let state = try JSONDecoder().decode(WorkAttributes.ContentState.self, from: push)
        #expect(state.card(mine) == card && state.card(pairing()) == nil && state.card(nil) == nil)
        #expect(!String(decoding: push, as: UTF8.self).contains("Fatura"))
    }

    @Test func comesAloneOrBesideAnAlert() throws {
        let key = SecureChannel.newRootKey().base64url
        let pairing = Pairing(config: RelayConfig(relay: "http://localhost:1", room: "r", token: "t", rootKey: key), macName: "Mac")
        let channel = try pairing.config.channel(role: .mac)
        let box = try channel.sealPush(glance(5), kind: "glance"), alert = try channel.sealPush(AlertContent(title: "T", body: "B", sessionId: "s"), kind: "alert")
        #expect(PushPayload.glance(["era": box], pairing: pairing)?.at == 5)
        #expect(PushPayload.glance(["era": alert, "glance": box], pairing: pairing)?.at == 5 && PushPayload.alert(["era": alert, "glance": box], pairing: pairing)?.title == "T")
        #expect(PushPayload.glance(["era": alert], pairing: pairing) == nil && PushPayload.glance(["era": box], pairing: nil) == nil)
    }
}
