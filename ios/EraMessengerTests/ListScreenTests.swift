import EraCore
import SwiftUI
import Testing
import UIKit
@testable import EraMessenger

private extension UIView {
    func all<V: UIView>(_ type: V.Type) -> [V] { [self as? V].compactMap(\.self) + subviews.flatMap { $0.all(type) } }
}

/// The chat list, the call list, the settings and pairing.
@MainActor @Suite(.serialized) struct ListScreenTests {
    private func say(_ store: ChatStore, _ session: String, _ text: String, _ at: Millis) {
        store.update { $0.add(ChatMessage(id: "\(session)\(at)", sessionId: session, author: .agent, text: text, createdAt: at)) }
    }

    @Test func tappingTheTabAgainScrollsToTheTop() async throws {
        var state = ChatState()
        for i in 0..<40 {
            state.add(ChatMessage(id: "m\(i)", sessionId: "s\(i)", author: .agent, text: "Merhaba", createdAt: .now - Int64(i) * 60_000))
        }
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, demo: state)
        m.demo(pairing: Pairing(config: RelayConfig(relay: "http://127.0.0.1:1", room: "oda", token: "", rootKey: ""), macName: "Mac"), callRequest: nil)
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.rootViewController = UIHostingController(rootView: RootView().environment(m))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(700))

        let list = try #require(window.all(UICollectionView.self).first { $0.contentSize.height > 2000 })
        // In steps, as a finger does it: rows that were never shown have only an estimated height.
        for y in stride(from: 0.0, through: 1500, by: 300) {
            list.setContentOffset(CGPoint(x: 0, y: y), animated: false)
            try await Task.sleep(for: .milliseconds(50))
        }
        let tabs = try #require(window.all(UITabBar.self).first?.delegate as? UITabBarController)
        // What UIKit calls after a tap differs between versions of iOS.
        if #available(iOS 18, *), let tab = tabs.selectedTab { tabs.delegate?.tabBarController?(tabs, didSelectTab: tab, previousTab: tab) }
        if m.tabTaps == 0 { tabs.delegate?.tabBarController?(tabs, didSelect: try #require(tabs.selectedViewController)) }
        #expect(m.tabTaps == 1 && m.tab == .chats)
        for _ in 0..<20 where list.contentOffset.y > 0 { try await Task.sleep(for: .milliseconds(100)) }
        try await Task.sleep(for: .milliseconds(500))
        #expect(list.contentOffset.y <= -list.adjustedContentInset.top)
    }

    @Test func anotherTabIsNoTapOnTheSame() {
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, demo: ChatState())
        m.select(.calls)
        #expect(m.tab == .calls && m.tabTaps == 0)
        m.select(.calls)
        #expect(m.tab == .calls && m.tabTaps == 1)
    }

    @Test func theFiltersShowWhatChatsAre() {
        func row(_ id: String, unread: Int = 0, marked: Bool = false, online: Bool = false) -> ChatRow {
            ChatRow(id: id, name: id, preview: ChatPreview(kind: .message, text: ""), at: 0, unread: unread, isMarkedUnread: marked, isOnline: online, status: "", canCall: true, project: "")
        }
        let rows = [row("a", unread: 2), row("b", online: true), row("c", marked: true), row("d")]
        #expect(ChatFilter.all.rows(rows, open: nil) == rows)
        #expect(ChatFilter.unread.rows(rows, open: nil).map(\.id) == ["a", "c"] && ChatFilter.online.rows(rows, open: nil).map(\.id) == ["b"])
        // Beside its chat a row does not vanish by being read.
        #expect(ChatFilter.unread.rows(rows, open: "d").map(\.id) == ["a", "c", "d"])
    }

    @Test func aSearchInOneChatFindsOnlyItsMessagesAndSaysWhoWroteThem() async {
        let store = ChatStore(url: nil)
        store.update { $0.apply(.session(SessionInfo(id: "a", name: "Kargo", project: "", isEnabled: true, isOnline: true))) }
        say(store, "a", "Rapor hazır", 1)
        say(store, "b", "Rapor bitti", 2)
        store.update { $0.add(ChatMessage(id: "own", sessionId: "a", author: .user, text: "Raporu yolla", createdAt: 3)) }
        let hits = await store.search("rapor", in: "a")
        #expect(hits.map(\.name) == ["Sen", "Kargo"] && hits.allSatisfy { $0.chat == "a" })
        let none = await store.search(" ", in: "a"), other = await store.search("rapor", in: "yok")
        #expect(none.isEmpty && other.isEmpty)
        // Over all chats the name of the chat stays.
        #expect(await store.search("yolla").messages.first?.name == "Kargo")
    }

    @Test func searchIgnoresCaseAndAccents() async {
        let store = ChatStore(url: nil)
        say(store, "a", "Rapor hazır, kasım verisinde üç gün eksik", 1)
        let found = await store.search("KASIM").messages.first, plain = await store.search("kasim").messages.first
        #expect(found?.text == "Rapor hazır, kasım verisinde üç gün eksik" && found?.at == 1 && plain == found)
        #expect(await store.search("yok").messages.isEmpty)
        let text = "İstanbul'a ıspanak"
        #expect(text.match("ISPANAK").map { text[$0] } == "ıspanak" && text.match("istan").map { text[$0] } == "İstan")
    }

    @Test func aMatchFarBehindIsBroughtForward() {
        let long = "Bütün testler geçti, yalnız fatura ekranındaki tarih yanlış"
        #expect(long.starting(near: "TARİH") == "…ekranındaki tarih yanlış")
        #expect(long.starting(near: "testler") == long)
        #expect(long.starting(near: "yok") == long)
        #expect((String(repeating: "a", count: 30) + " b").starting(near: "b") == "…b")
    }

    @Test func onlyARefusedPhoneIsAskedToPairAgain() {
        #expect(ConnectionProblem(status: .connected, isMacOnline: true) == nil)
        #expect(ConnectionProblem(status: .connected, isMacOnline: false) == .macOffline)
        #expect(ConnectionProblem(status: .connected, isMacOnline: true, isUpToDate: false) == .connecting)
        #expect(ConnectionProblem(status: .offline, isMacOnline: false) == .connecting)
        #expect(ConnectionProblem(status: .refused, isMacOnline: false) == .refused)
    }

    /// It once doubled its work with every level, and a tap on "Sabitle" waited for a second.
    @Test func aDeepListIsFoundAtOnce() {
        let list = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout()), marker = UIView(), root = UIView()
        root.addSubview(marker)
        var inner = root
        for _ in 0..<20 {
            let next = UIView()
            inner.addSubview(next)
            inner = next
        }
        inner.addSubview(list)
        let time = ContinuousClock().measure { #expect(marker.nearestList === list) }
        #expect(time < .milliseconds(200))
    }

    @Test func aPastedCodeMayBeWrappedButMustBeComplete() throws {
        let code = PairingCode(relay: "https://relay.example", room: "r", code: "c", key: SecureChannel.newRootKey().base64url, macName: "Mac")
        let text = try code.url.absoluteString
        let middle = text.index(text.startIndex, offsetBy: 40)
        #expect(PairingCode(pasted: " \(text[..<middle])\n  \(text[middle...])\n") == code)
        // The field uses a code as soon as it is one, so the beginning of a code must not be taken for it.
        #expect(PairingCode(pasted: String(text.dropLast(8))) == nil)
        #expect(PairingCode(pasted: "https://example.com") == nil)
    }

    /// Anyone can send a link, so it is never followed without a question.
    @Test(arguments: [false, true]) func aLinkAsksBeforeItPairs(isPaired: Bool) async throws {
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, demo: ChatState())
        if isPaired { m.demo(pairing: Pairing(config: RelayConfig(relay: "http://127.0.0.1:1", room: "oda", token: "", rootKey: ""), macName: "Eski"), callRequest: nil) }
        m.offeredPairing = PairingCode(relay: "https://relay.example", room: "r", code: "c", key: "k", macName: "Yeni Mac")
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.rootViewController = UIHostingController(rootView: RootView().environment(m))
        window.isHidden = false
        defer { window.isHidden = true }
        var alert: UIAlertController? { window.rootViewController?.presentedViewController as? UIAlertController }
        for _ in 0..<30 where alert == nil { try await Task.sleep(for: .milliseconds(100)) }
        let message = try #require(alert?.message)
        #expect(message.contains("Yeni Mac") && message.contains(isPaired ? "silinir" : "relay.example"))
    }
}
