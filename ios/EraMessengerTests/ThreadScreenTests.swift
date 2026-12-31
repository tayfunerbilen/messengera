import EraCore
import os
import SwiftUI
import Testing
import UIKit
@testable import EraMessenger

/// The chat as it stands on the screen.
@MainActor @Suite(.serialized) struct ThreadScreenTests {
    /// A question that is out of sight looks like no question at all.
    @Test(arguments: [10, 95, 290]) func aChatOpensAtItsNewestEntry(count: Int) async throws {
        var state = ChatState()
        for i in 0..<count {
            let text = i % 4 == 1 ? "İlk deneme 42 saniye sürdü. Dosyaların çoğu değişmediği için ikincisi çok daha hızlı olacak." : "Tamam."
            state.add(ChatMessage(id: "m\(i)", sessionId: "s", author: i % 3 == 0 ? .user : .agent, text: text, createdAt: .now - Int64(count - i) * 60_000))
        }
        state.apply(.request(EraRequest(id: "r", sessionId: "s", sessionName: "Yedek", kind: .permission, risk: .medium, title: "Komut çalıştırmak istiyor", summary: "", prompt: "İzin veriyor musun?",
                                        detail: "rsync -a \\\n  ~/Projeler/ \\\n  /Volumes/Yedek/ \\\n  --log-file=x\necho bitti", toolName: "Bash", expiresAt: .now + 60_000)))
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, demo: state)
        m.demo(pairing: Pairing(config: RelayConfig(relay: "http://127.0.0.1:1", room: "oda", token: "", rootKey: ""), macName: "Mac"), callRequest: nil)
        m.chat = "s"
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.rootViewController = UIHostingController(rootView: RootView().environment(m))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(2))

        let below = try pointsBelow(window)
        #expect(abs(below) < 2, "\(below) points are out of sight")
    }

    private func pointsBelow(_ window: UIWindow) throws -> CGFloat {
        func scrolls(_ v: UIView) -> [UIScrollView] { [v as? UIScrollView].compactMap(\.self) + v.subviews.flatMap(scrolls) }
        let list = try #require(scrolls(window).filter { !($0 is UICollectionView) && !($0 is UITextView) }.max { $0.contentSize.height < $1.contentSize.height })
        return list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.maxY
    }

    /// Claude's answer comes in several messages, sometimes all at once.
    @Test(arguments: [0, 40, 80, 160, 300]) func theChatFollowsMessagesInARow(gap: Int) async throws {
        var state = ChatState()
        for i in 0..<30 { state.add(ChatMessage(id: "m\(i)", sessionId: "s", author: .agent, text: "Tamam.", createdAt: .now - Int64(60 - i) * 60_000)) }
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, demo: state)
        m.demo(pairing: Pairing(config: RelayConfig(relay: "http://127.0.0.1:1", room: "oda", token: "", rootKey: ""), macName: "Mac"), callRequest: nil)
        m.chat = "s"
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.rootViewController = UIHostingController(rootView: RootView().environment(m))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(2))
        for i in 0..<6 {
            m.store.update { $0.add(ChatMessage(id: "n\(i)", sessionId: "s", author: .agent, text: String(repeating: "Dosyaların çoğu değişmediği için ikincisi çok daha hızlı olacak. ", count: 5), createdAt: .now)) }
            if gap > 0 { try await Task.sleep(for: .milliseconds(gap)) }
        }
        try await Task.sleep(for: .seconds(2.5))
        let below = try pointsBelow(window)
        #expect(abs(below) < 2, "\(below) points are out of sight")
    }

    /// The model and the window of a chat with short messages from both sides.
    private func open(_ change: (inout ChatState) -> Void) async throws -> (AppModel, UIWindow) {
        var state = ChatState()
        change(&state)
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, demo: state)
        m.demo(pairing: Pairing(config: RelayConfig(relay: "http://127.0.0.1:1", room: "oda", token: "", rootKey: ""), macName: "Mac"), callRequest: nil)
        m.chat = "s"
        // What the model does itself while the app is in front.
        m.store.visible = "s"
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.rootViewController = UIHostingController(rootView: RootView().environment(m))
        window.isHidden = false
        try await Task.sleep(for: .seconds(2))
        return (m, window)
    }

    private func message(_ i: Int) -> ChatMessage {
        ChatMessage(id: "m\(i)", sessionId: "s", author: i % 3 == 0 ? .user : .agent, text: "Tamam.", createdAt: .now - Int64(200 - i) * 60_000)
    }

    @MainActor private final class Frames: NSObject {
        var seen: [CGFloat] = []
        let look: () -> CGFloat?
        private var link: CADisplayLink?
        init(_ look: @escaping () -> CGFloat?) {
            self.look = look
            super.init()
            link = CADisplayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
        }
        @objc private func tick() { if let y = look() { seen.append(y) } }
        func stop() { link?.invalidate() }
    }

    /// From the first frame on, and nothing moves afterwards: also with unread messages, and when more arrives while the page slides in.
    @Test(arguments: [(290, 0, false), (290, 40, false), (290, 3, true), (60, 25, true), (12, 2, false)]) func aChatIsAtItsEndInEveryFrame(count: Int, unread: Int, arrives: Bool) async throws {
        var state = ChatState()
        state.apply(.session(SessionInfo(id: "s", name: "Yedek", project: "", isEnabled: true, isOnline: true)))
        for i in 0..<count {
            let text = i % 4 == 1 ? "İlk deneme **42 saniye** sürdü. Dosyaların çoğu değişmediği için ikincisi çok daha hızlı olacak.\n\n- Birinci adım\n- İkinci adım\n\nSonra `build` ile devam ederim." : "Tamam."
            state.add(ChatMessage(id: "m\(i)", sessionId: "s", author: i % 3 == 0 && i < count - unread ? .user : .agent, text: text, createdAt: .now - Int64(count - i) * 600_000))
            if i == count - unread - 1 { state.markRead("s") }
        }
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, demo: state)
        m.demo(pairing: Pairing(config: RelayConfig(relay: "http://127.0.0.1:1", room: "oda", token: "", rootKey: ""), macName: "Mac"), callRequest: nil)
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.rootViewController = UIHostingController(rootView: RootView().environment(m))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(1))
        let frames = Frames {
            func scrolls(_ v: UIView) -> [UIScrollView] { [v as? UIScrollView].compactMap(\.self) + v.subviews.flatMap(scrolls) }
            guard let list = scrolls(window).filter({ !($0 is UICollectionView) && !($0 is UITextView) && $0.bounds.height > 300 }).max(by: { $0.contentSize.height < $1.contentSize.height }), list.contentSize.height > 100 else { return nil }
            return list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.maxY
        }
        m.store.visible = "s"
        m.chat = "s"
        if arrives {
            try await Task.sleep(for: .milliseconds(300))
            m.store.update { $0.add(ChatMessage(id: "late", sessionId: "s", author: .agent, text: "Bu arada bir şey daha buldum, onu da düzeltiyorum.", createdAt: .now)) }
        }
        try await Task.sleep(for: .seconds(3))
        frames.stop()
        // In the first one the page is still outside of the screen.
        let off = frames.seen.enumerated().dropFirst().filter { abs($0.element) > 2 }
        print("M: \(count) \(unread) \(arrives) frames \(frames.seen.count) off \(off.count): \(off.prefix(60).map { "\($0.offset):\(Int($0.element))" }.joined(separator: " "))")
        #expect(off.isEmpty)
    }

    @Test func aJumpLeavesTheEndAndIsDoneOnce() async throws {
        let (m, window) = try await open { state in
            for i in 0..<120 { state.add(message(i)) }
            state.markRead("s")
        }
        defer { window.isHidden = true }
        #expect(abs(try pointsBelow(window)) < 2)
        m.store.thread("s").target = "m10"
        try await Task.sleep(for: .seconds(2))
        #expect(try pointsBelow(window) > 1000)
        #expect(m.store.thread("s").target == nil)
    }

    /// Older entries come in above a message that somebody went to from the search, and it keeps its place.
    @Test(arguments: [true, false]) func aMessageThatWasLookedForStaysInSight(isOpen: Bool) async throws {
        let (m, window) = try await open { state in
            for i in 0..<200 { state.add(message(i)) }
            state.markRead("s")
        }
        defer { window.isHidden = true }
        if !isOpen {
            m.chat = nil
            try await Task.sleep(for: .seconds(1))
        }
        m.open(session: "s", at: "m60")
        try await Task.sleep(for: .seconds(3))
        func scrolls(_ v: UIView) -> [UIScrollView] { [v as? UIScrollView].compactMap(\.self) + v.subviews.flatMap(scrolls) }
        let list = try #require(scrolls(window).max { $0.contentSize.height < $1.contentSize.height })
        // All entries are the same: 139 of them stand below it, wherever the list begins.
        let below = list.contentSize.height - list.contentOffset.y - list.bounds.height / 2, all = list.contentSize.height
        #expect(all > 140 * 30)
        #expect(below / 139.5 > 30 && below / 139.5 < 60)
        let place = list.contentSize.height - list.contentOffset.y
        try await Task.sleep(for: .seconds(1))
        #expect(abs(list.contentSize.height - list.contentOffset.y - place) < 2)
    }

    /// They are not there when the chat opens, and what is being read does not move when they come.
    @Test func olderEntriesComeBeforeTheFirstOneIsReached() async throws {
        let (_, window) = try await open { state in
            for i in 0..<200 { state.add(message(i)) }
            state.markRead("s")
        }
        defer { window.isHidden = true }
        func scrolls(_ v: UIView) -> [UIScrollView] { [v as? UIScrollView].compactMap(\.self) + v.subviews.flatMap(scrolls) }
        let list = try #require(scrolls(window).max { $0.contentSize.height < $1.contentSize.height })
        for _ in 0..<40 {
            let height = list.contentSize.height
            list.contentOffset.y = 200
            let below = list.contentSize.height - list.contentOffset.y
            try await Task.sleep(for: .milliseconds(150))
            guard list.contentSize.height > height else { break }
            #expect(abs(list.contentSize.height - list.contentOffset.y - below) < 2)
        }
        #expect(list.contentSize.height > 200 * 30)
    }

    /// The end of the chat stays in sight, whatever comes and goes below the last message, and nothing moves for somebody who reads further up.
    @Test func dotsAndLinesDoNotMoveTheChat() async throws {
        let (m, window) = try await open { state in
            state.apply(.session(SessionInfo(id: "s", name: "Yedek", project: "", isEnabled: true, isOnline: true)))
            for i in 0..<60 { state.add(message(i)) }
            state.markRead("s")
        }
        defer { window.isHidden = true }
        let t = m.store.thread("s")
        var rev: Int64 = 0
        func tell(_ phase: SessionActivity.Phase, _ text: String? = nil) {
            rev += 1
            m.store.receive(.activity(SessionActivity(sessionId: "s", phase: phase, text: text, since: .now, rev: rev)))
        }
        for i in 0..<3 {
            tell(.writing)
            #expect(t.showsDots)
            try await Task.sleep(for: .seconds(1.8))
            #expect(abs(try pointsBelow(window)) < 2)
            m.store.receive(.chat(ChatMessage(id: "n\(i)", sessionId: "s", author: .agent, text: "Dosyaların çoğu değişmediği için ikincisi çok daha hızlı olacak.", createdAt: .now)))
            #expect(!t.showsDots, "the bubble takes their place in the same update")
            try await Task.sleep(for: .seconds(1.2))
            #expect(t.showsDots, "more is being written, so they stand below it")
            #expect(abs(try pointsBelow(window)) < 2)
        }
        tell(.working, "Şu an: Fatura testlerini çalıştırma")
        m.store.receive(.chat(ChatMessage(id: "q", sessionId: "s", author: .user, text: "Bitince haber ver.", delivery: .queued, createdAt: .now - 60_000)))
        try await Task.sleep(for: .seconds(3.5))
        #expect(t.line == "Şu an: Fatura testlerini çalıştırma" && t.waiting != nil)
        #expect(abs(try pointsBelow(window)) < 2)

        t.target = "m5"
        try await Task.sleep(for: .seconds(2))
        let before = try offset(window)
        tell(.writing)
        try await Task.sleep(for: .seconds(1.5))
        #expect(abs(try offset(window) - before) < 1)
    }

    private func offset(_ window: UIWindow) throws -> CGFloat {
        func scrolls(_ v: UIView) -> [UIScrollView] { [v as? UIScrollView].compactMap(\.self) + v.subviews.flatMap(scrolls) }
        return try #require(scrolls(window).filter { !($0 is UICollectionView) && !($0 is UITextView) }.max { $0.contentSize.height < $1.contentSize.height }).contentOffset.y
    }

    /// Before iOS 18 every place counts as the user's choice, but the list must not take that for a finger: it would stop on its way to the first unread message.
    @Test func withoutScrollPhasesOnlyThePlaceCounts() {
        let place = ListPlace()
        place.knowsWhoScrolls = false
        place.moved(to: .far)
        #expect(place.isFollowing && !place.isUserScrolling, "it is still opening")
        place.isOpening = false
        place.moved(to: .far)
        #expect(!place.isFollowing && !place.isUserScrolling)
        place.moved(to: .here)
        #expect(place.isFollowing)
    }

    private nonisolated static func picture() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 900)).pngData { UIColor.orange.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 1200, height: 900)) }
    }

    private func photo(_ number: Int) -> EraCore.Attachment {
        EraCore.Attachment(id: UUID().uuidString.lowercased(), number: number, name: "", mime: "image/png", size: 1, width: 1200, height: 900)
    }

    /// The relay gives it another id. It is the same picture and stays on the screen.
    @Test func aSentPhotoIsNotLoadedAgain() async throws {
        let photos = (1...3).map(photo), new = UUID().uuidString.lowercased(), asked = OSAllocatedUnfairLock(initialState: Set<String>())
        var state = ChatState()
        state.add(ChatMessage(id: "p", sessionId: "s", author: .user, text: "", attachments: photos, delivery: .sending, createdAt: .now))
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, demo: state, demoImages: { id in
            asked.withLock { _ = $0.insert(id) }
            return Self.picture()
        })
        m.demo(pairing: Pairing(config: RelayConfig(relay: "http://127.0.0.1:1", room: "oda", token: "", rootKey: ""), macName: "Mac"), callRequest: nil)
        m.chat = "s"
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.rootViewController = UIHostingController(rootView: RootView().environment(m))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(2))
        #expect(asked.withLock { $0 } == Set(photos.map(\.id)))
        m.store.update { $0.replaceAttachment(photos[0].id, with: new, of: "p", in: "s") }
        try await Task.sleep(for: .seconds(1))
        #expect(m.store.state.message("p", in: "s")?.attachments.first?.id == new && !asked.withLock { $0 }.contains(new))
    }

    /// Pictures, sounds and files in one message, also with very large text.
    @Test(arguments: [DynamicTypeSize.large, .accessibility3]) func aMessageWithEveryKindFitsTheChat(text: DynamicTypeSize) async throws {
        let id = { UUID().uuidString.lowercased() }
        let files = [
            EraCore.Attachment(id: id(), number: 1, name: "a.png", mime: "image/png", size: 1, width: 1200, height: 900),
            EraCore.Attachment(id: id(), number: 2, name: "film.mp4", mime: "video/mp4", size: 1, width: 1280, height: 720, durationMs: 42_000, poster: id()),
            EraCore.Attachment(id: id(), number: 3, name: "ezgi.mp3", mime: "audio/mpeg", size: 1, durationMs: 3_905_000, levels: [10, 80, 40]),
            EraCore.Attachment(id: id(), number: 4, name: String(repeating: "uzun-bir-ad-", count: 12) + ".pdf", mime: "application/pdf", size: 1),
        ]
        var state = ChatState()
        for i in 0..<20 { state.add(ChatMessage(id: "m\(i)", sessionId: "s", author: .agent, text: "Tamam.", createdAt: .now - Int64(60 - i) * 60_000)) }
        state.add(ChatMessage(id: "f", sessionId: "s", author: .agent, text: "Hepsi burada.", attachments: files, createdAt: .now))
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, demo: state, demoImages: { _ in Self.picture() })
        m.demo(pairing: Pairing(config: RelayConfig(relay: "http://127.0.0.1:1", room: "oda", token: "", rootKey: ""), macName: "Mac"), callRequest: nil)
        m.chat = "s"
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.rootViewController = UIHostingController(rootView: RootView().environment(m).dynamicTypeSize(text))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(2))
        #expect(abs(try pointsBelow(window)) < 2)
        func scrolls(_ v: UIView) -> [UIScrollView] { [v as? UIScrollView].compactMap(\.self) + v.subviews.flatMap(scrolls) }
        let list = try #require(scrolls(window).filter { !($0 is UICollectionView) && !($0 is UITextView) }.max { $0.contentSize.height < $1.contentSize.height })
        #expect(list.contentSize.width <= window.bounds.width, "nothing pushes the chat over the edge")
    }

    /// The folded iPhone Duo has its status bar at the side.
    @Test func aPhotoFillsItsPageAndStaysWhenThePhoneIsFolded() async throws {
        struct Viewer: View {
            @Namespace private var zoom
            let photos: [EraCore.Attachment]
            var body: some View { ImageViewer(photos: photos, start: photos[2].id, session: "s", zoom: zoom) }
        }
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, demo: ChatState(), demoImages: { _ in Self.picture() })
        let host = UIHostingController(rootView: Viewer(photos: (1...4).map(photo)).environment(m))
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.rootViewController = host
        defer { window.isHidden = true }
        func scrolls(_ v: UIView) -> [UIScrollView] { [v as? UIScrollView].compactMap(\.self) + v.subviews.flatMap(scrolls) }
        func resize(_ size: CGSize) async throws -> UIScrollView {
            window.frame = CGRect(origin: .zero, size: size)
            window.isHidden = false
            window.layoutIfNeeded()
            host.additionalSafeAreaInsets.right = (size == CallWindowTests.folded ? CallWindowTests.side : 0) - window.safeAreaInsets.right
            try await Task.sleep(for: .seconds(1))
            return try #require(scrolls(window).first { $0.isPagingEnabled })
        }
        for (size, page) in [(CallWindowTests.folded, 2.0), (CallWindowTests.unfolded, 2), (CallWindowTests.folded, 1)] {
            let pager = try await resize(size)
            #expect(pager.bounds.width == size.width && pager.contentSize.width == 4 * size.width, "\(pager.contentSize) in \(size)")
            #expect(abs(pager.contentOffset.x - page * size.width) < 1, "\(pager.contentOffset) in \(size)")
            guard size == CallWindowTests.unfolded else { continue }
            // As a finger does it.
            pager.delegate?.scrollViewWillBeginDragging?(pager)
            pager.contentOffset.x = size.width
            pager.delegate?.scrollViewDidEndDragging?(pager, willDecelerate: false)
            try await Task.sleep(for: .seconds(0.5))
        }
    }

    /// Saving and sharing act on the photo that `current` names, so another one on the screen would be the wrong one.
    @Test(arguments: [(2, 1), (3, 0), (3, 1), (3, 2), (5, 1), (5, 3)]) func theViewerOpensAtTheTappedPhoto(count: Int, start: Int) async throws {
        struct Chat: View {
            @Namespace private var zoom
            @State private var opened: EraCore.Attachment?
            let photos: [EraCore.Attachment], start: Int
            var body: some View {
                Color.orange.frame(width: 100, height: 100).photoSource(photos[start].id, in: zoom)
                    .fullScreenCover(item: $opened) { ImageViewer(photos: photos, start: $0.id, session: "s", zoom: zoom) }
                    .task { opened = photos[start] }
            }
        }
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, demo: ChatState(), demoImages: { _ in Self.picture() })
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.rootViewController = UIHostingController(rootView: Chat(photos: (1...count).map(photo), start: start).environment(m))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(2))
        func scrolls(_ v: UIView) -> [UIScrollView] { [v as? UIScrollView].compactMap(\.self) + v.subviews.flatMap(scrolls) }
        let viewer = try #require(window.rootViewController?.presentedViewController)
        let pager = try #require(scrolls(viewer.view).first { $0.isPagingEnabled })
        #expect(pager.contentSize.width == CGFloat(count) * pager.bounds.width)
        #expect(abs(pager.contentOffset.x - CGFloat(start) * pager.bounds.width) < 1, "page \(pager.contentOffset.x / pager.bounds.width) instead of \(start)")
    }

    @Observable final class Sent { var photos: [EraCore.Attachment] = [] }

    /// It is no longer kept under the old id then.
    @Test func aPhotoThatIsSentWhileTheViewerIsOpenIsLoadedUnderItsNewId() async throws {
        struct Viewer: View {
            @Namespace private var zoom
            let sent: Sent
            var body: some View { ImageViewer(photos: sent.photos, start: sent.photos[0].id, session: "s", zoom: zoom) }
        }
        let sent = Sent(), asked = OSAllocatedUnfairLock(initialState: Set<String>())
        sent.photos = (1...4).map(photo)
        let old = sent.photos[3].id, new = UUID().uuidString.lowercased()
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, demo: ChatState(), demoImages: { id in
            asked.withLock { _ = $0.insert(id) }
            return Self.picture()
        })
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.rootViewController = UIHostingController(rootView: Viewer(sent: sent).environment(m))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(1))
        sent.photos[3].id = new
        try await Task.sleep(for: .seconds(0.3))
        func scrolls(_ v: UIView) -> [UIScrollView] { [v as? UIScrollView].compactMap(\.self) + v.subviews.flatMap(scrolls) }
        let pager = try #require(scrolls(window).first { $0.isPagingEnabled })
        pager.contentOffset.x = 3 * window.bounds.width
        try await Task.sleep(for: .seconds(1))
        #expect(asked.withLock { $0.contains(new) && !$0.contains(old) })
    }

    /// Two chats may hold the same photo.
    @Test func aPhotoBelongsToTheChatItWasOpenedFrom() {
        var state = ChatState()
        for (n, chat) in ["a", "b"].enumerated() {
            state.add(ChatMessage(id: chat, sessionId: chat, author: .user, text: chat, attachments: [EraCore.Attachment(id: "p", number: 1, name: "", mime: "image/png", size: 1)], createdAt: Int64(n)))
        }
        #expect(state.origin(ofPhoto: "p", in: "b") == PhotoOrigin(at: 1, caption: "b") && state.origin(ofPhoto: "p", in: "c") == nil)
    }

    /// The keyboard makes the list shorter.
    @Test func theEndStaysInSightWhenTheListGetsShorter() async throws {
        let (_, window) = try await open { state in
            for i in 0..<60 { state.add(message(i)) }
            state.markRead("s")
        }
        defer { window.isHidden = true }
        window.rootViewController?.additionalSafeAreaInsets.bottom = 300
        try await Task.sleep(for: .seconds(1))
        #expect(abs(try pointsBelow(window)) < 2)
        window.rootViewController?.additionalSafeAreaInsets.bottom = 0
        try await Task.sleep(for: .seconds(1))
        #expect(abs(try pointsBelow(window)) < 2)
    }

    /// Otherwise pulling a message to the right would leave the chat.
    @available(iOS 26, *)
    @Test func aChatIsLeftFromTheEdgeOnly() async throws {
        let (m, window) = try await open { $0.add(message(1)) }
        defer { window.isHidden = true }
        func pages(_ c: UIViewController) -> [UINavigationController] { [c as? UINavigationController].compactMap(\.self) + c.children.flatMap(pages) }
        let chat = try #require(window.rootViewController.flatMap { pages($0).first { $0.viewControllers.count > 1 } })
        #expect(chat.interactiveContentPopGestureRecognizer?.isEnabled == false && chat.interactivePopGestureRecognizer?.isEnabled == true)
        m.chat = nil
        try await Task.sleep(for: .seconds(1))
        #expect(chat.interactiveContentPopGestureRecognizer?.isEnabled == true)
    }
}
