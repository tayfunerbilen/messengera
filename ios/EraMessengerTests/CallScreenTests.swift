import EraCore
import SwiftUI
import Testing
import UIKit
@testable import EraMessenger

/// What the call screen shows besides the caller.
@MainActor @Suite struct CallScreenTests {
    let request = EraRequest(id: "r", sessionId: "s", sessionName: "Fatura", kind: .permission, risk: .high, title: "Tablo silinecek", summary: "", prompt: "Sileyim mi?",
                             detail: "DROP TABLE x;", toolName: "Bash", expiresAt: .now + 60_000)

    func call(_ expects: CallSay.Expects, _ phase: CallMachine.Phase, notice: String? = nil) -> CallMachine.Active {
        var a = CallMachine.Active(ring: CallRing(callId: "c", requestId: "r", sessionId: "s", callerName: "Fatura", hasImages: false, expiresAt: .now + 30_000), uuid: UUID())
        a.answeredAt = .now
        a.connectedAt = .now
        a.phase = phase
        a.say = CallSay(callId: "c", requestId: "r", turn: 1, text: "", expects: expects)
        a.notice = notice
        return a
    }

    @Test func nothingIsAddedWhileVoiceIsEnough() {
        let card = RequestCardModel(request: request, phase: .open(notice: nil))
        for phase in [CallMachine.Phase.speaking, .listening, .waiting] {
            let note = CallNote(call: call(.reply, phase), card: card)
            #expect(note.text == nil && note.card == nil)
        }
    }

    @Test func theQuestionAppearsWhenOnlyTheScreenCanAnswer() {
        let card = RequestCardModel(request: request, phase: .open(notice: nil))
        #expect(CallNote(call: call(.screenApproval, .speaking), card: card).card == card)
        let silent = CallNote(call: call(.reply, .waiting, notice: "Olmadı"), card: card)
        #expect(silent.card == card && silent.text == "Olmadı")
        // The reason matters even before the question has arrived.
        #expect(CallNote(call: call(.reply, .waiting, notice: "Ses yok"), card: nil).text == "Ses yok")
        // Why an earlier answer did not count.
        let refused = RequestCardModel(request: request, phase: .open(notice: "İmza geçersiz"))
        #expect(CallNote(call: call(.screenApproval, .screen), card: refused).text == "İmza geçersiz")
    }

    /// The mascot comes back at once, and the user is not told what they have done themselves.
    @Test func theQuestionLeavesWithTheAnswer() throws {
        var state = ChatState()
        state.apply(.request(request))
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, demo: state)
        m.store.update { $0.decided(request.decision(.allow)) }
        #expect(CallNote(call: call(.screenApproval, .waiting), card: m.store.card("r")) == CallNote())
        let d = try #require(m.store.state.decisions["r"])
        m.store.update { $0.apply(.receipt(DecisionReceipt(decisionId: d.id, requestId: "r", result: .accepted, message: ""))) }
        #expect(CallNote(call: call(.screenApproval, .waiting), card: m.store.card("r")) == CallNote())
    }

    @Test func choicesAreShownWhileTheVoiceReadsThem() throws {
        var r = EraRequest(id: "r", sessionId: "s", sessionName: "Site", kind: .question, risk: .low, title: "Taslak seç", summary: "", prompt: "Hangisi?",
                           choices: [Choice(id: "1", label: "Sade"), Choice(id: "2", label: "Koyu")], expiresAt: .now + 60_000)
        let pictures = (1...3).map { Attachment(id: "\($0)", number: $0, name: "", mime: "image/png", size: 1, width: 4, height: 3) }
        let note = CallNote(call: call(.reply, .speaking), card: RequestCardModel(request: r, phase: .open(notice: nil)))
        #expect(note.card != nil)
        #expect(note.pictureChoice("2", of: Array(pictures.prefix(2)))?.choice.id == "2")
        #expect(note.pictureChoice("2", of: pictures) == nil, "no picture for each choice")
        // Nothing can be answered before the other end is there.
        var early = call(.reply, .speaking)
        early.connectedAt = nil
        r.choices = []
        #expect(CallNote(call: early, card: note.card).card == nil)
        #expect(CallNote(call: call(.reply, .speaking), card: RequestCardModel(request: r, phase: .open(notice: nil))).card == nil)
    }

    @Test func theScreenClosesByItselfAndASecondCallWorks() async throws {
        let suite = "call-screen-\(UUID())", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var state = ChatState()
        state.apply(.session(SessionInfo(id: "s", name: "Fatura", project: "fatura", isEnabled: true, isOnline: true)))
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, defaults: defaults, demo: state, permissions: Permissions(microphone: .granted))
        for _ in 1...2 {
            m.call("s")
            #expect(m.calls.call != nil)
            m.isCallShown = true
            m.calls.hangUp()
            #expect(m.callStage == .ended(.over) && m.isCallShown)
            try await Task.sleep(for: .seconds(0.9))
            #expect(m.callStage == nil && !m.isCallShown)
        }
    }

    /// Without this the screen stays, black and without a button.
    @Test func callingAgainLeavesNoEmptyScreen() throws {
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, demo: ChatState(), permissions: Permissions(microphone: .denied))
        m.calls.show(try #require(EndedCall(CallMachine.Summary(ring: call(.reply, .waiting).ring, reason: .failed, wasAnswered: false, isOutgoing: true, startedAt: 0, seconds: nil))))
        m.isCallShown = true
        #expect(m.callStage == .ended(.unreachable))
        m.callAgain()
        #expect(!m.isCallShown && m.callStage == nil && m.needsMicrophone)
    }

    @Test func aTapCutsTheMacShortAndMuteIsShown() throws {
        // A finished call is remembered, and the next run would not let it ring again.
        let suite = "call-screen-\(UUID())", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, defaults: defaults, demo: ChatState())
        m.calls.ring(CallRing(callId: "c", requestId: "r", sessionId: "s", callerName: "Fatura", hasImages: false, expiresAt: .now + 30_000), mustReport: nil)
        m.calls.answerWithoutCallKit()
        m.calls.receive(.callSay(CallSay(callId: "c", requestId: "r", turn: 1, text: "Göndereyim mi?", expects: .reply)))
        #expect(m.calls.call?.phase == .speaking)
        m.calls.interrupt()
        #expect(m.calls.call?.phase == .listening)
        m.calls.setMuted(true)
        #expect(m.calls.call?.isMuted == true)
        m.calls.hangUp()
        #expect(m.calls.call == nil)
    }

    @Test func theCardSaysWhatTheChatSays() {
        var job = EraRequest(id: "r", sessionId: "s", sessionName: "Site", kind: .call, risk: .high, title: "Site güncellenecek",
                             summary: "Eski müşteri tablosunu da kalıcı olarak sileceğim.", prompt: "Başlayayım mı?", expiresAt: .now + 60_000)
        #expect(CallQuestion.lines(job) == QuestionWords(job).lines)
        #expect(CallQuestion.lines(job).map(\.text).contains("Eski müşteri tablosunu da kalıcı olarak sileceğim."))
        job = EraRequest(id: "r", sessionId: "s", sessionName: "Site", kind: .permission, risk: .medium, title: "Menu.tsx dosyasını değiştirmek istiyor",
                         summary: "", prompt: "İzin veriyor musun?", detail: "Eski:\nfalse\nYeni:\ntrue", toolName: "Edit", expiresAt: .now + 60_000)
        #expect(CallQuestion.lines(job).map(\.kind) == [.title, .detail, .question])
    }

    /// While the phone rings, iOS may end the time in the background; the hang-up needs new time.
    @Test func theHangUpGetsTimeInTheBackground() throws {
        let suite = "call-screen-\(UUID())", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, defaults: defaults, demo: ChatState())
        m.calls.ring(CallRing(callId: "b", requestId: "r", sessionId: "s", callerName: "Fatura", hasImages: false, expiresAt: .now + 30_000), mustReport: nil)
        m.calls.releaseBackground()
        m.calls.answerWithoutCallKit()
        m.calls.hangUp()
        #expect(m.calls.background != .invalid)
        m.calls.releaseBackground()
    }
}

/// The call screen in windows of the iPhone Duo. The folded one has the status bar at its side.
@MainActor @Suite(.serialized) struct CallWindowTests {
    static let folded = CGSize(width: 466, height: 678), unfolded = CGSize(width: 669, height: 951), side: CGFloat = 84

    @MainActor final class Screen {
        let model: AppModel, window: UIWindow, host: UIViewController

        init(_ r: EraRequest, needsScreen: Bool, size: CGSize, text: DynamicTypeSize = .large) throws {
            var state = ChatState()
            state.apply(.request(r))
            model = AppModel(audio: ScriptedAudio(), useCallKit: false, demo: state, demoImages: { _ in
                UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 900)).pngData { UIColor.orange.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 1200, height: 900)) }
            })
            model.demo(pairing: nil, callRequest: r.id)
            var a = CallMachine.Active(ring: CallRing(callId: "c", requestId: r.id, sessionId: "s", callerName: "Ana sayfa yenileme", hasImages: !r.attachments.isEmpty, expiresAt: .now + 30_000), uuid: UUID())
            a.answeredAt = .now
            a.connectedAt = .now
            a.phase = needsScreen ? .screen : .listening
            a.say = CallSay(callId: "c", requestId: r.id, turn: 1, text: "", expects: needsScreen ? .screenApproval : .reply)
            model.calls.show(a, levels: [], route: .earpiece)
            host = UIHostingController(rootView: CallView().environment(model).dynamicTypeSize(text))
            window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
            window.rootViewController = host
            resize(size)
            window.isHidden = false
        }

        func resize(_ size: CGSize) {
            window.frame = CGRect(origin: .zero, size: size)
            window.layoutIfNeeded()
            // The test may run on a phone that has a side area itself.
            host.additionalSafeAreaInsets.right = (size == CallWindowTests.folded ? CallWindowTests.side : 0) - window.safeAreaInsets.right
        }

        private func scrolls(_ v: UIView) -> [UIScrollView] { [v as? UIScrollView].compactMap(\.self) + v.subviews.flatMap(scrolls) }
        var zoom: ZoomableImage.ZoomView? { scrolls(window).lazy.compactMap { $0 as? ZoomableImage.ZoomView }.first }
        var pager: UIScrollView? { scrolls(window).first { $0.isPagingEnabled } }
        var card: UIScrollView? { scrolls(window).first { !$0.isPagingEnabled && !($0 is ZoomableImage.ZoomView) } }
        /// Points of pure white inside the safe area: a little text, and the yes button (over 4000) unless it is dimmed because it is locked.
        func white(in area: CGRect = .infinite) throws -> Int {
            let size = window.bounds.size, w = Int(size.width), h = Int(size.height), side = Int(host.view.safeAreaInsets.right)
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let image = try #require(UIGraphicsImageRenderer(size: size, format: format).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }.cgImage)
            let context = try #require(CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.draw(image, in: CGRect(origin: .zero, size: size))
            return (0..<w * h).count { i in i % w < w - side && area.contains(CGPoint(x: i % w, y: i / w)) && bytes[i * 4] > 250 && bytes[i * 4 + 1] > 250 && bytes[i * 4 + 2] > 250 }
        }
        func close() { window.isHidden = true; window.rootViewController = nil }
    }

    static let pictures = EraRequest(id: "r", sessionId: "s", sessionName: "Ana sayfa yenileme", kind: .call, risk: .low, title: "Taslak seç", summary: "", prompt: "Hangisi?",
        attachments: (1...3).map { Attachment(id: "00000000-0000-4000-8000-00000000001\($0)", number: $0, name: "\($0).png", mime: "image/png", size: 1, width: 1200, height: 900) },
        expiresAt: .now + 60_000)
    static let job = EraRequest(id: "r", sessionId: "s", sessionName: "Ana sayfa yenileme", kind: .permission, risk: .medium, title: "Komut çalıştırmak istiyor", summary: "", prompt: "İzin veriyor musun?",
        detail: "rm -r build", toolName: "Bash", expiresAt: .now + 60_000)

    /// Otherwise the first picture loses its left edge and the next one shows at the right.
    @Test func aPictureFitsItsPageAlsoAfterFolding() async throws {
        let s = try Screen(Self.pictures, needsScreen: false, size: Self.folded)
        defer { s.close() }
        let landscape = CGSize(width: Self.unfolded.height, height: Self.unfolded.width)
        for size in [Self.folded, Self.unfolded, landscape, Self.folded] {
            s.resize(size)
            try await Task.sleep(for: .seconds(1))
            let pager = try #require(s.pager)
            #expect(abs(pager.bounds.width - (size == landscape ? size.width - CallLayout.columnWidth : size.width)) < 1, "\(pager.bounds.size) in \(size)")
            #expect(abs(pager.contentSize.width - 3 * pager.bounds.width) < 1, "\(pager.contentSize) in \(size)")
            let page = pager.contentOffset.x / pager.bounds.width
            #expect(abs(page - page.rounded()) < 0.01, "\(pager.contentOffset) in \(pager.bounds.size)")
            #expect(s.model.calls.call != nil && s.model.callRequestId == "r")
        }
    }

    @Test func aTapOnAPictureHidesTheButtonsAndBringsThemBack() async throws {
        let s = try Screen(Self.pictures, needsScreen: false, size: Self.folded)
        defer { s.close() }
        try await Task.sleep(for: .seconds(1))
        let buttons = CGRect(x: 84, y: 540, width: 298, height: 138), shown = try s.white(in: buttons)
        let picture = try #require(s.zoom)
        picture.onTap()
        try await Task.sleep(for: .seconds(0.5))
        let hidden = try s.white(in: buttons)
        // Thin symbols: about 240 points.
        #expect(hidden == 0 && shown > 150, "\(shown), then \(hidden)")
        picture.onTap()
        try await Task.sleep(for: .seconds(0.5))
        #expect(try s.white(in: buttons) == shown)
    }

    /// Also the first question of a call appears where a tap has just meant "end my answer".
    @Test func theButtonsWaitWheneverTheCardAppears() async throws {
        let s = try Screen(Self.job, needsScreen: true, size: Self.folded)
        defer { s.close() }
        try await Task.sleep(for: .seconds(0.5))
        let early = try s.white()
        try await Task.sleep(for: .seconds(1.6))
        let late = try s.white()
        #expect(late - early > 3500, "\(early), then \(late)")
    }

    /// The buttons of a decision are in sight on both screens, also below pictures, and stay there when the phone is folded or unfolded.
    @Test(arguments: [false, true]) func theDecisionIsInSight(hasPictures: Bool) async throws {
        var r = Self.job
        if hasPictures { r.attachments = Self.pictures.attachments }
        let s = try Screen(r, needsScreen: true, size: Self.folded)
        defer { s.close() }
        for size in [Self.folded, Self.unfolded, Self.folded] {
            s.resize(size)
            try await Task.sleep(for: .seconds(2))
            let white = try s.white()
            #expect(white > 6000, "\(white) at \(size)")
        }
    }

    /// The gap between the name and the question gives way first.
    @Test func theQuestionOverPicturesGetsTheHeightItNeeds() async throws {
        var r = Self.job
        r.attachments = Self.pictures.attachments
        r.summary = String(repeating: "Eski derlemeler çok yer kaplıyor, silince yenisi baştan kurulacak. ", count: 5)
        let s = try Screen(r, needsScreen: true, size: CGSize(width: 402, height: 874))
        defer { s.close() }
        try await Task.sleep(for: .seconds(1))
        let card = try #require(s.card)
        #expect(card.contentSize.height > 250 && card.bounds.height >= card.contentSize.height - 1, "\(card.bounds.height) of \(card.contentSize.height)")
    }

    /// With the largest letters the text scrolls and the buttons stay.
    @Test func theButtonsAreInSightWithTheLargestLetters() async throws {
        let s = try Screen(Self.job, needsScreen: true, size: Self.folded, text: .accessibility5)
        defer { s.close() }
        try await Task.sleep(for: .seconds(2))
        let card = try #require(s.card)
        #expect(card.contentSize.height > card.bounds.height + 24)
        let below = card.convert(card.bounds, to: nil).maxY
        #expect(try s.white(in: CGRect(x: 0, y: below, width: 466, height: 678 - below)) > 5000, "the yes button")
    }

    @Test func thePartsKeepTheirPlaces() {
        let none = EdgeInsets(), pro = CGSize(width: 402, height: 874), landscape = CGSize(width: 951, height: 669)
        let phone = CallLayout(window: pro, insets: EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0), hasPictures: true)
        #expect(phone.aside == nil && phone.column == CGRect(x: 0, y: 62, width: 402, height: 778) && !phone.isLow && !phone.isFlat)
        // The status bar at the side must not move the column out of the middle.
        let folded = CallLayout(window: Self.folded, insets: EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: Self.side), hasPictures: false)
        #expect(folded.column.midX == 233 && folded.column.maxX == 466 - Self.side && folded.isLow && folded.margin == 0)
        #expect(CallLayout(window: landscape, insets: none, hasPictures: false).aside == nil)
        let beside = CallLayout(window: landscape, insets: none, hasPictures: true)
        #expect(beside.aside?.maxX == 591 && beside.column.minX == 591 && beside.column.width == 360)
        #expect(CallLayout(window: Self.unfolded, insets: none, hasPictures: true).aside == nil)
        // Half open: nothing lies on the hinge.
        for hasPictures in [false, true] {
            let hinge = CGRect(x: 463, y: 0, width: 25, height: 669), book = CallLayout(window: landscape, insets: none, fold: hinge, hasPictures: hasPictures)
            #expect(book.aside?.intersects(hinge) == false && !book.column.intersects(hinge))
            let line = CGRect(x: 0, y: 463, width: 669, height: 25), laptop = CallLayout(window: Self.unfolded, insets: none, fold: line, hasPictures: hasPictures)
            #expect(laptop.aside?.maxY == 463 && laptop.column.minY == 488 && laptop.isFlat)
        }
    }
}
