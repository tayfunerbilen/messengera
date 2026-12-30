import EraCore
import Foundation
import Observation
import SwiftUI
import Testing
import UIKit
import UserNotifications
@testable import EraMessenger

@MainActor
@Suite(.serialized) struct AppModelTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "model-\(UUID())")
    let defaults = UserDefaults(suiteName: "model-\(UUID())")!
    let keys = try! DeviceKeys.create()
    let pairing = Pairing(config: RelayConfig(relay: "http://127.0.0.1:1", room: "oda", token: "t", rootKey: SecureChannel.newRootKey().base64url), macName: "Mac")
    var chats: URL { folder.appending(path: "chats.json") }

    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

    func connected() throws { try Data("{}".utf8).write(to: folder.appending(path: "relay-oda.json")) }
    func model(microphone: Permissions.State = .granted, _ secrets: @escaping () throws -> (Pairing, DeviceKeys)?) -> AppModel {
        AppModel(folder: folder, audio: ScriptedAudio(), useCallKit: false, defaults: defaults, secrets: secrets, permissions: Permissions(microphone: microphone))
    }
    func paired() -> AppModel { model { [pairing, keys] in (pairing, keys) } }
    func savedChat() throws -> Data {
        var s = ChatState()
        s.apply(.chat(ChatMessage(id: "m", sessionId: "s", author: .agent, text: "Merhaba", createdAt: 1)))
        return try EraJSON.encode(s)
    }
    func protect(_ on: Bool) throws { try FileManager.default.setAttributes([.posixPermissions: on ? 0 : 0o600], ofItemAtPath: chats.path) }

    @Test func launchBeforeTheFirstUnlockIsMadeUpForLater() async throws {
        try connected()
        let saved = try savedChat()
        try saved.write(to: chats)
        try protect(true)
        var isLocked = true
        let m = model { [pairing, keys] in if isLocked { throw Keychain.Failure(status: errSecInteractionNotAllowed) }; return (pairing, keys) }
        #expect(!m.isPaired && m.store.rows.isEmpty)
        m.store.update { $0.add(ChatMessage(id: "x", sessionId: "x", author: .user, text: "", createdAt: 1)) }
        m.store.flush()
        try protect(false)
        #expect(try Data(contentsOf: chats) == saved, "an unread history must not be overwritten")

        isLocked = false
        NotificationCenter.default.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        for _ in 0..<50 where !m.isPaired { try await Task.sleep(for: .milliseconds(20)) }
        #expect(m.isPaired && m.hello() != nil)
        #expect(m.store.rows.map(\.id) == ["s"])
    }

    @Test func aPairingWithoutItsFilesIsALeftover() throws {
        #expect(!paired().isPaired)
        try connected()
        #expect(paired().isPaired)
    }

    @Test func pairingLeavesItsFileAtOnce() throws {
        try RelayLink().configure(pairing.config, folder: folder)
        #expect(RelayLink.hasState(room: "oda", folder: folder))
    }

    @Test func theFirstHelloAfterALaunchHasTheAlertToken() async throws {
        try connected()
        let first = paired()
        #expect(first.hello()?.alertToken == nil)
        first.received(alertToken: Data([0xAB, 1]))
        let second = paired()
        #expect(second.hello()?.alertToken == "ab01")
        let goodbye = try #require(second.hello(hasTokens: false))
        #expect(goodbye.alertToken == nil && goodbye.voipToken == nil && goodbye.tapKey == keys.tapKey)

        await second.unpair()
        #expect(!second.isPaired && second.hello() == nil)
        try connected()
        #expect(paired().hello()?.alertToken == nil)
    }

    @Test func aMessageThatIsTooLongIsNotKept() async throws {
        try connected()
        let m = paired()
        let quote = Quote(messageId: "1", author: .agent, text: "Bitti")
        m.store.thread("s").reply = quote
        #expect(await m.send(String(repeating: "uzun ", count: 80_000), to: "s") == AppModel.tooLong)
        #expect(m.store.thread("s").items.isEmpty && m.store.thread("s").reply == quote)
        m.store.thread("s").reply = nil
        #expect(await m.send("kısa", to: "s") == nil)
        #expect(m.store.thread("s").items.count == 2)
    }

    @Test func aMessageNamesTheRequestAndKeepsItWhenSentAgain() async throws {
        let m = model { nil }  // no connection, so sending fails
        m.store.update { $0.apply(.request(EraRequest(id: "r", sessionId: "s", sessionName: "S", kind: .permission, risk: .low, title: "t", summary: "", prompt: "p", expiresAt: .now + 60_000))) }
        #expect(await m.send("önce test et", to: "s") == nil)
        let sent = try #require(m.store.state.messages["s"]?.last)
        #expect(sent.requestId == "r" && sent.delivery == .failed)
        m.store.update { $0.apply(.request(EraRequest(id: "r", sessionId: "s", sessionName: "S", kind: .permission, status: .applied, risk: .low, title: "t", summary: "", prompt: "p", expiresAt: .now + 60_000))) }
        m.resend(sent)
        m.resend(sent)  // a second tap
        for _ in 0..<50 where m.store.state.messages["s"]?.last.map({ $0.id == sent.id || $0.delivery != .failed }) != false { try await Task.sleep(for: .milliseconds(20)) }
        #expect(m.store.state.messages["s"]?.map(\.requestId) == ["r"] && m.store.state.messages["s"]?.first?.id != sent.id)
        // The Mac still has the old one and sends it with every connection.
        m.store.update { $0.apply(.chat(sent)) }
        #expect(m.store.state.messages["s"]?.count == 1)
    }

    /// The call screen reads the card while the list of waiting requests stays the same.
    @Test func aReceiptRedrawsTheCard() async throws {
        let store = ChatStore(url: nil)
        let r = EraRequest(id: "r", sessionId: "s", sessionName: "S", kind: .permission, risk: .low, title: "t", summary: "", prompt: "p", expiresAt: .now + 60_000)
        let d = r.decision(.allow)
        store.update { $0.apply(.request(r)); $0.decided(d) }
        let changed = Flag()
        withObservationTracking { _ = store.card("r") } onChange: { changed.set() }
        store.update { $0.apply(.receipt(DecisionReceipt(decisionId: d.id, requestId: "r", result: .accepted, message: ""))) }
        #expect(changed.isSet)
    }

    @Test(arguments: [1, 3]) func theCardUnderItsMessageShowsThePictures(count: Int) {
        let m = model { nil }
        func height(_ pictures: [EraCore.Attachment]) -> CGFloat {
            let r = EraRequest(id: "r", sessionId: "s", sessionName: "S", kind: .call, risk: .low, title: "t", summary: "", prompt: "p", attachments: pictures, expiresAt: .now + 60_000)
            let card = QuestionView(card: RequestCardModel(request: r, phase: .open(notice: nil)))
            return UIHostingController(rootView: card.environment(m)).sizeThatFits(in: CGSize(width: 390, height: 5000)).height
        }
        let pictures = (1...count).map { EraCore.Attachment(id: UUID().uuidString, number: $0, name: "a.png", mime: "image/png", size: 1, width: 400, height: 400) }
        #expect(height(pictures) > height([]) + 250)
    }

    @Test func theChatsStayOutOfTheBackup() throws {
        _ = paired()
        #expect(try URL(filePath: folder.path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    /// The extension counts what the app may not know yet, and also what is read on the screen at that moment.
    @Test func theBadgeKeepsWhatOnlyTheExtensionKnows() throws {
        defer { AppGroup.unreadChats = [] }
        try connected()
        AppGroup.unreadChats = ["a", "b"]
        let m = paired()
        m.becameActive()
        #expect(AppGroup.unreadChats == ["a", "b"], "without a connection nothing was read")
        m.open(session: "a")
        m.enteredBackground()
        #expect(AppGroup.unreadChats == ["b"])
        m.markRead("b", upTo: .now)
        #expect(AppGroup.unreadChats.isEmpty)
    }

    @Test func noRecordingBeginsInAChatThatWasLeft() async throws {
        let m = model { nil }, gate = VoiceMessageTests.Gate()
        m.recorder.mayRecord = { await gate.wait(); return true }
        m.becameActive()
        m.chat = "s"
        let start = Task { try? await m.recorder.start(for: "s") }
        try await Task.sleep(for: .milliseconds(50))
        m.chat = nil
        await gate.open()
        await start.value
        #expect(m.recorder.phase == .idle && m.recorder.chat == nil)
        m.recorder.cancel()
    }

    /// The recording that waits in "a" would be lost, and the new one would go on unseen.
    @Test func goingBackToAWaitingRecordingKeepsIt() async throws {
        let m = model { nil }, gate = VoiceMessageTests.Gate()
        m.recorder.mayRecord = { await gate.wait(); return true }
        m.becameActive()
        m.chat = "b"
        m.recorder.show(.stopped, in: "a", levels: [], seconds: 3)
        let start = Task { try? await m.recorder.start(for: "b") }
        try await Task.sleep(for: .milliseconds(50))
        m.chat = "a"
        await gate.open()
        await start.value
        #expect(m.recorder.phase == .stopped && m.recorder.chat == "a" && SoundSession.user !== m.recorder)
        m.recorder.cancel()
    }

    // MARK: Folding

    @Test func foldingKeepsTheChatTheDraftAndTheCall() async throws {
        let request = EraRequest(id: "r", sessionId: "s", sessionName: "S", kind: .call, risk: .low, title: "t", summary: "", prompt: "p", expiresAt: .now + 60_000)
        var state = ChatState()
        state.apply(.request(request))
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, demo: state)
        m.demo(pairing: pairing, callRequest: nil)
        m.chat = "s"
        m.store.setDraft("yarım kal", in: "s")

        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: RootView().environment(m))
        window.isHidden = false
        defer { window.isHidden = true }
        func texts(_ v: UIView) -> [String] { ((v as? UITextView)?.text).map { [$0] } ?? v.subviews.flatMap(texts) }
        for width in [UIUserInterfaceSizeClass.regular, .compact, .regular] {
            window.traitOverrides.horizontalSizeClass = width
            try await Task.sleep(for: .milliseconds(700))
            #expect(m.chat == "s" && m.tab == .chats && m.store.draft("s") == "yarım kal", "\(width)")
            #expect(texts(window).contains("yarım kal"), "\(width)")
        }
        m.calls.show(CallMachine.Active(ring: CallRing(callId: "c", requestId: "r", sessionId: "s", callerName: "S", hasImages: false, expiresAt: .now + 30_000), uuid: UUID()), levels: [], route: .earpiece)
        window.traitOverrides.horizontalSizeClass = .compact
        try await Task.sleep(for: .milliseconds(700))
        #expect(m.calls.call != nil && m.chat == "s")
    }

    // MARK: Calling back

    func session(_ id: String = "s") -> Message { .session(SessionInfo(id: id, name: "Fatura", project: "", isEnabled: true, isOnline: true)) }

    @Test func withoutTheMicrophoneNobodyIsCalled() {
        let m = model(microphone: .denied) { nil }
        m.store.update { $0.apply(session()) }
        m.call("s")
        #expect(m.needsMicrophone && m.calls.call == nil && m.store.calls.isEmpty)
        // It does not matter for a call that comes in.
        m.calls.ring(CallRing(callId: UUID().uuidString, requestId: "r", sessionId: "s", callerName: "Fatura", hasImages: false, expiresAt: .now + 30_000), mustReport: nil)
        #expect(m.calls.call?.phase == .ringing)
        m.calls.hangUp()
    }

    @Test func aCallNobodyAnswersStaysOnTheScreen() async throws {
        var state = ChatState()
        state.apply(session())
        // The Mac is known to be away, or the session takes no calls.
        for (chat, status) in [("s", RelayLink.Status.refused), ("closed", .connected)] {
            let m = AppModel(audio: ScriptedAudio(), useCallKit: false, defaults: defaults, demo: state, permissions: Permissions(microphone: .granted), demoStatus: status)
            m.becameActive()
            m.call(chat)
            #expect(m.isCallShown && m.callStage == .connecting && m.chat == nil)
            for _ in 0..<60 where m.calls.ended == nil { try await Task.sleep(for: .milliseconds(50)) }
            #expect(m.isCallShown && m.callStage == .ended(.unreachable) && m.store.calls.map(\.call.result) == [.unreachable])
            m.callAgain()
            #expect(m.calls.ended == nil && m.calls.call?.ring.sessionId == chat && m.isCallShown)
            m.calls.hangUp()
            #expect(m.callStage == .ended(.over))
            for _ in 0..<60 where m.isCallShown { try await Task.sleep(for: .milliseconds(50)) }
            #expect(!m.isCallShown && m.calls.ended == nil)
        }
    }

    @Test func aRingTakesTheEndedCallAway() async throws {
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, defaults: defaults, demo: ChatState(), permissions: Permissions(microphone: .granted))
        m.becameActive()
        m.call("closed")
        for _ in 0..<60 where m.calls.ended == nil { try await Task.sleep(for: .milliseconds(50)) }
        m.calls.ring(CallRing(callId: UUID().uuidString, requestId: "r", sessionId: "s", callerName: "Fatura", hasImages: false, expiresAt: .now + 30_000), mustReport: nil)
        #expect(m.calls.ended == nil && m.calls.call?.phase == .ringing)
        m.calls.hangUp()
        #expect(m.calls.ended == nil, "it never was on the screen")
    }

    @Test(arguments: [true, false]) func aCallCutOffByACrashKeepsItsTime(isOutgoing: Bool) throws {
        func controller() -> CallController { CallController(link: RelayLink(), audio: ScriptedAudio(), kit: nil, defaults: defaults) }
        let ring = CallRing(callId: UUID().uuidString, requestId: "", sessionId: "s", callerName: "Fatura", hasImages: false, expiresAt: .now + 30_000)
        let first = controller(), began = Millis.now
        if isOutgoing { first.dial(ring, talks: true) } else { first.ring(ring, mustReport: nil); first.answerWithoutCallKit() }
        // The process is gone here.
        let summary = try #require(controller().recoverAfterCrash(now: .now + 3_600_000))
        #expect(summary.ring == ring && summary.isOutgoing == isOutgoing && abs(summary.startedAt - began) < 2000 && summary.notice == nil)
        #expect(CallRecord(summary).title == "Sesli arama")
        #expect(controller().recoverAfterCrash() == nil, "only once")

        defaults.set(try EraJSON.encode(ring), forKey: "calls.active")
        let old = try #require(controller().recoverAfterCrash(), "as the version before wrote it")
        #expect(old.ring == ring && !old.isOutgoing && old.notice != nil)
        first.hangUp()
    }

    @Test func theAppOpensWhereItWasLeft() throws {
        try connected()
        try savedChat().write(to: chats)
        let first = paired()
        #expect(first.chat == nil && first.tab == .chats)
        first.open(session: "s")
        first.enteredBackground()
        #expect(paired().chat == "s")
        first.tab = .calls
        first.enteredBackground()
        #expect(paired().tab == .calls)
        let place = try #require(defaults.data(forKey: "place")), old = String(decoding: place, as: UTF8.self).replacing(/"at":\d+/, with: "\"at\":\(Millis.now - 3_700_000)")
        defaults.set(Data(old.utf8), forKey: "place")
        #expect(paired().tab == .chats)
    }

    @Test func notificationsGetAPictureOfEveryChat() async throws {
        let target = folder.appending(path: "shared")
        let store = AvatarStore(folder: folder.appending(path: "avatars"))
        let url: @Sendable (String) -> URL? = { target.appending(path: "\($0).png") }
        func files() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: target.path)) ?? []).sorted() }
        func until(_ expected: [String]) async throws { for _ in 0..<100 where files() != expected { try await Task.sleep(for: .milliseconds(20)) }; #expect(files() == expected) }
        store.share(["a": .init(name: "Fatura"), "b": .init(name: "Kargo", look: ChatAvatar(emoji: "🚚", color: 3))], to: url)
        try await until(["a.png", "b.png"])
        #expect(UIImage(contentsOfFile: target.appending(path: "a.png").path)?.size == CGSize(width: 180, height: 180))
        store.share(["b": .init(name: "Kargo")], to: url)
        try await until(["b.png"])
    }

    @Test func callingAsksAboutTheOpenQuestion() {
        let m = model { nil }
        m.store.update { $0.apply(.request(EraRequest(id: "r", sessionId: "s", sessionName: "Fatura", kind: .call, risk: .low, title: "t", summary: "", prompt: "p", expiresAt: .now + 60_000))) }
        m.call("s", about: "closed")
        #expect(m.calls.call?.isOutgoing == true && m.calls.call?.ring.requestId == "r" && m.calls.call?.ring.callerName == "Fatura")
        m.calls.hangUp()
        #expect(m.calls.call == nil && m.store.calls.map(\.call.result) == [.dismissed])
    }

    @Test func messagesAreReadOnlyWhileTheChatIsOnTheScreen() {
        let m = model { nil }
        m.chat = "s"
        #expect(m.store.visible == nil, "the app is not active yet")
        m.becameActive()
        #expect(m.store.visible == "s")
        m.tab = .calls
        #expect(m.store.visible == nil)
    }

    // MARK: Callbacks of the system on foreign threads

    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }
    /// Answers the few messages that the delegate sends to UIKit's classes, which cannot be created by an app.
    private final class FakeNotification: NSObject {
        @objc let request: UNNotificationRequest
        @objc let date = Date.now
        @objc var notification: FakeNotification { self }
        @objc var actionIdentifier: String { UNNotificationDefaultActionIdentifier }
        init(session: String) {
            let c = UNMutableNotificationContent()
            c.userInfo = ["sessionId": session]
            request = UNNotificationRequest(identifier: "n", content: c, trigger: nil)
        }
    }

    @Test func notificationHandlersRunOnTheMainThread() async throws {
        let delegate = AppDelegate()
        for isBackground in [false, true] {
            nonisolated(unsafe) let fake = FakeNotification(session: "s-\(isBackground)")
            let isMain = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                let call: @Sendable () -> Void = {
                    delegate.userNotificationCenter(.current(), didReceive: unsafeBitCast(fake, to: UNNotificationResponse.self)) { c.resume(returning: Thread.isMainThread) }
                }
                if isBackground { DispatchQueue.global().async(execute: call) } else { call() }
            }
            #expect(isMain)
            #expect(delegate.model.chat == "s-\(isBackground)" && delegate.model.tab == .chats)
            let shown = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                let call: @Sendable () -> Void = {
                    delegate.userNotificationCenter(.current(), willPresent: unsafeBitCast(fake, to: UNNotification.self)) { c.resume(returning: Thread.isMainThread && $0.isEmpty) }
                }
                if isBackground { DispatchQueue.global().async(execute: call) } else { call() }
            }
            #expect(shown, "the chat on screen needs no banner")
        }
    }

    /// CallKit in the simulator ends every call by itself a moment after it began to ring.
    @Test func aCallEndedByTheSystemIsNotDeclined() async throws {
        let calls = CallController(link: RelayLink(), audio: ScriptedAudio(), kit: CallKitAdapter(), defaults: defaults)
        var reason: CallEnd.Reason?
        calls.onEnded = { reason = $0.reason }
        let ring = CallRing(callId: UUID().uuidString, requestId: "r", sessionId: "s", callerName: "Test", hasImages: false, expiresAt: .now + 30_000)
        calls.ring(ring, mustReport: nil)
        calls.ring(ring, mustReport: true)  // the push that follows the relay
        for _ in 0..<60 where reason == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(reason == nil || reason == .failed)
        if reason == nil { calls.hangUp() }
    }

    @Test func callKitMayAnswerOnAQueueOfItsOwn() async {
        let done = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            CallKitAdapter().report(UUID(), caller: "Test", sessionId: "s", hasVideo: false) { _ in c.resume(returning: Thread.isMainThread) }
        }
        #expect(done)
        let onMainThread = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            DispatchQueue.global().async { onMain { c.resume(returning: Thread.isMainThread) } }
        }
        #expect(onMainThread)
    }
}
