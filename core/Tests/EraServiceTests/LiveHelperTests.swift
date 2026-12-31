import CoreVideo
import EraCore
import EraVoice
import Foundation
import Testing
@testable import EraService

/// The real `era live-helper`, which stands beside the test bundle. Nobody answers at the address of the relay.
@Suite struct LiveHelperTests {
    private final class Marker {}
    private let era = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appendingPathComponent("era")

    private func show(_ target: LiveTarget, program: URL? = nil) throws -> any LiveShow {
        let key = SecureChannel.newRootKey().base64url
        return LiveHelper(program: program ?? era).show(target, to: try LiveSocket.Address(RelayConfig(relay: "http://127.0.0.1:9", room: "r", token: "t", rootKey: key), stream: "s"))
    }

    private func all(_ s: any LiveShow) async -> [LiveNews] { await s.news.reduce(into: []) { $0.append($1) } }

    @Test func aSimulatorThatIsNotThereIsNamedAsSuch() async throws {
        let news = await all(try show(.simulator(udid: UUID().uuidString, name: "X", app: nil)))
        // Without Xcode there are no simulators to look through.
        #expect(news == [.failed(.notRunning)] || news == [.failed(.noPicture)])
    }

    @Test func aHelperThatDiesEndsTheShow() async throws {
        #expect(await all(try show(.test, program: URL(fileURLWithPath: "/usr/bin/false"))) == [.failed(.broken)])
        #expect(await all(try show(.test, program: URL(fileURLWithPath: "/nowhere/era"))) == [.failed(.broken)])
    }

    @Test func itIsReadyAndStopsQuietly() async throws {
        let s = try show(.test)
        var news: [LiveNews] = []
        for await n in s.news { news.append(n); await s.stop() }
        #expect(news == [.ready])
    }

    @Test func picturesKeepTheirShape() {
        #expect(LiveEncoder.size(1206, 2622) == (588, 1280))
        #expect(LiveEncoder.size(2752, 2064) == (1280, 960))
        #expect(LiveEncoder.size(401, 300) == (402, 300))
    }

    /// Something like a page of text, another one for every `page`.
    private func page(_ page: UInt64) throws -> LivePicture {
        let width = 588, height = 1280
        var b: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, LiveEncoder.pixels(kCVPixelFormatType_32BGRA, width, height), &b)
        let made = try #require(b)
        CVPixelBufferLockBaseAddress(made, [])
        defer { CVPixelBufferUnlockBaseAddress(made, []) }
        let base = try #require(CVPixelBufferGetBaseAddress(made)), row = CVPixelBufferGetBytesPerRow(made)
        memset(base, 255, row * height)
        var random = page
        for line in stride(from: 40, to: height - 40, by: 40) {
            for x in stride(from: 30, to: width - 40, by: 12) {
                random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                for y in 0..<Int(4 + random >> 60) { memset(base + (line + y) * row + x * 4, Int32(random >> 56), 4 * 8) }
            }
        }
        return LivePicture(pixels: made)
    }

    @Test func aNewScreenAfterAPauseDoesNotFillAWeakLine() async throws {
        #expect(LiveEncoder.finest(for: 250_000) == 44 && LiveEncoder.finest(for: 1_500_000) == 28)
        let encoder = LiveEncoder(), pages = try [page(1), page(2)]
        var at: UInt64 = 0
        func bytes(_ page: Int, isKey: Bool = false, finest: Int?) async throws -> Int {
            at += 1_000
            let r = await withCheckedContinuation { c in encoder.encode(pages[page], isKey: isKey, finest: finest, bitrate: 600_000, fps: 30, at: at) { c.resume(returning: $0) } }
            if case .frame(let f) = r { return f.units.count }
            return 0
        }
        _ = try await bytes(0, isKey: true, finest: 44)
        for _ in 0..<8 { _ = try await bytes(0, finest: nil) }
        let coarse = try await bytes(1, finest: 44)
        for _ in 0..<8 { _ = try await bytes(1, finest: nil) }
        let free = try await bytes(0, finest: nil)
        #expect(coarse > 0 && coarse * 4 < free * 3, "\(coarse) \(free)")
    }

    // MARK: Hands

    /// A helper that tells what a script says.
    private func helper(_ script: String) throws -> any LiveShow {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("era-helper-\(UUID().uuidString).sh")
        #expect(FileManager.default.createFile(atPath: file.path, contents: Data("#!/bin/sh\nrm \"$0\"\nread order\n\(script)\n".utf8), attributes: [.posixPermissions: 0o700]))
        return try show(.test, program: file)
    }
    private func ready(_ s: any LiveShow) async { for await n in s.news where n == .ready { return } }

    @Test func theHandsOfTheHelperAnswerAndEndWithIt() async throws {
        let s = try helper("""
        echo '{"isReady":true,"canMove":true}'
        read look; echo '{"answer":{"id":1,"state":{"name":"Vitrin","width":402,"height":874,"elements":[]}}}'
        read act; echo '{"answer":{"id":2,"problem":{"gone":{}}}}'
        read act; exit 1
        """)
        #expect(s.hands == nil)
        await ready(s)
        let hands = try #require(s.hands)
        #expect(await hands.look()?.name == "Vitrin")
        await #expect(throws: ScreenProblem.gone) { try await hands.act(.back) }
        let start = ContinuousClock.now
        await #expect(throws: ScreenProblem.broken) { try await hands.act(.back) }
        #expect(ContinuousClock.now - start < .seconds(3))
        #expect(await hands.look() == nil && s.hands == nil)
        await s.stop()
    }

    @Test func nobodyWaitsForAnActThatIsCancelled() async throws {
        let s = try helper("echo '{\"isReady\":true,\"canMove\":true}'\nwhile read l; do :; done")
        await ready(s)
        let hands = try #require(s.hands), act = Task { try await hands.act(.back) }
        try await Task.sleep(for: .milliseconds(100))
        let start = ContinuousClock.now
        act.cancel()
        await #expect(throws: ScreenProblem.broken) { try await act.value }
        #expect(ContinuousClock.now - start < .seconds(2))
        await s.stop()
    }

    @Test func aTestPictureHasNoHands() async throws {
        let s = try show(.test)
        await ready(s)
        #expect(s.hands == nil)
        await s.stop()
    }

    /// Hands that take a moment, and tell how many moved at once.
    private actor SlowHands: Hands {
        var now = 0, most = 0, acts: [ScreenAct] = []
        func look() async -> ScreenState? { nil }
        func act(_ act: ScreenAct) async throws(ScreenProblem) -> ScreenState {
            now += 1; most = max(most, now); acts.append(act)
            try? await Task.sleep(for: .milliseconds(80))
            now -= 1
            return ScreenState(name: "", width: 1, height: 1, elements: [])
        }
        func photo() async -> URL? { nil }
    }

    @Test func actsAreDoneOneAfterAnotherAndNotWhenForgotten() async {
        let hands = SlowHands(), (answers, answer) = AsyncStream.makeStream(of: HandsAnswer.self)
        let desk = HandsDesk(hands: { hands }, answer: { answer.yield($0) })
        await desk.take(HandsRequest(id: 1, wish: .act(.back)))
        await desk.take(HandsRequest(id: 2, wish: .act(.home)))
        await desk.take(HandsRequest(id: 3, wish: .act(.restart)))
        await desk.take(HandsRequest(id: 2, wish: .forget))
        var got: [HandsAnswer] = []
        for await a in answers { got.append(a); if got.count == 3 { break } }
        #expect(got.map(\.id) == [1, 2, 3] && got.map(\.problem) == [nil, .broken, nil])
        #expect(await hands.acts == [.back, .restart])
        #expect(await hands.most == 1)
    }
}

/// What the screen reader of a simulator says, and what is made of it.
@Suite struct SimulatorReadingTests {
    private let size = CGSize(width: 402, height: 874)
    private func node(_ role: String, _ label: String = "", _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, value: String = "", id: String = "", subrole: String = "") -> SimulatorNode {
        SimulatorNode(role: role, subrole: subrole, label: label, value: value, id: id, frame: CGRect(x: x, y: y, width: w, height: h))
    }
    /// `above`: what lies over the page. `behind`: whether the page answers beside it.
    private func read(_ all: [SimulatorNode], above: [SimulatorNode] = [], behind: Bool = true) -> SimulatorReading {
        let root = SimulatorNode(role: "AXApplication", frame: CGRect(origin: .zero, size: size), children: all)
        return SimulatorReading(root, size: size) { p in (above + all).first { $0.frame.contains(p) } ?? (behind ? node("AXGroup", "", 0, 0, 402, 874) : nil) }
    }

    @Test func aPasswordIsNeverTold() {
        let r = read([node("AXTextField", "Parola", 20, 300, 300, 40, value: "gizli", subrole: "AXSecureTextField"), node("AXTextField", "Ad", 20, 360, 300, 40, value: "Ali")])
        #expect(r.elements.map(\.isSecret) == [true, false] && r.elements.map(\.value) == [nil, "Ali"])
        // Shown with the eye beside it.
        let open = read([node("AXTextField", "Şifreniz", 20, 300, 300, 40, value: "gizli")])
        #expect(open.elements.map(\.isSecret) == [true] && open.elements.map(\.value) == [nil])
        // Only the text above it says what it is, and only once for all the boxes.
        let boxes = read([node("AXStaticText", "Doğrulama kodu", 20, 300, 300, 20)] + (0..<4).map { node("AXTextField", "", CGFloat(20 + $0 * 60), 340, 50, 40, value: "7") }
            + [node("AXStaticText", "Şehir", 20, 400, 300, 20), node("AXTextField", "", 20, 430, 300, 40, value: "Van")])
        #expect(boxes.elements.filter { $0.kind == .field }.map(\.value) == [nil, nil, nil, nil, "Van"])
        #expect(read([node("AXTextField", "Ödeme", 20, 300, 300, 40, value: "4111 1111 1111 1111")]).elements.first?.value == nil)
        #expect(read([node("AXTextField", "", 20, 300, 300, 40, value: "123", id: "cvvField")]).elements.first?.isSecret == true)
    }

    @Test func whatIsCoveredIsNotThere() {
        let bar = node("AXRadioButton", "Ayarlar", 0, 790, 402, 84, subrole: "AXTabButton")
        let r = read([node("AXButton", "Üstte", 16, 300, 370, 52), node("AXButton", "Altta", 16, 800, 370, 52), bar], above: [bar])
        #expect(r.elements.map(\.label) == ["Üstte", "Ayarlar"])
    }

    @Test func whatLiesOnARowIsNotTheRow() throws {
        func row(_ inside: SimulatorNode) throws -> CGPoint? {
            let cell = SimulatorNode(role: "AXCell", label: "Ahmet", frame: CGRect(x: 0, y: 200, width: 402, height: 60), children: [inside])
            return read([cell], above: [inside]).items.first { $0.element.label == "Ahmet" }?.point
        }
        for role in ["AXButton", "AXSwitch", "AXMenuButton"] {
            let p = try #require(try row(node(role, "Sil", 100, 210, 200, 40)))
            #expect(!CGRect(x: 100, y: 210, width: 200, height: 40).contains(p))
            #expect(try row(node(role, "Sil", 0, 200, 402, 60)) == nil)
        }
        #expect(try row(node("AXStaticText", "Sil", 100, 210, 200, 40)).map { !CGRect(x: 100, y: 210, width: 200, height: 40).contains($0) } == true)
        #expect(try row(node("AXStaticText", "Ahmet Bey", 100, 210, 200, 40)) == CGPoint(x: 201, y: 230))
    }

    @Test func keysAndWhatSlidUnderTheBarAreLeftOut() {
        let page = SimulatorNode(role: "AXGroup", frame: CGRect(x: 0, y: 0, width: 402, height: 874), canScroll: true, children: [node("AXButton", "Öde", 16, 25, 370, 52), node("AXButton", "Gönder", 16, 129, 370, 52)])
        let bar = node("AXHeading", "İşlemler", 169, 73, 63, 20)
        // The first one can still be seen, but its middle lies under the bar.
        #expect(read([page, bar]).elements.map(\.label) == ["Gönder", "İşlemler"])
        let keys = (0..<10).map { node("AXButton", "q\($0)", CGFloat(4 + $0 * 39), 597, 39, 54) }
        let typing = read([page, node("AXUnknown", "", 0, 540, 402, 334)] + keys)
        #expect(typing.keyboardTop == 540 && !typing.elements.contains { $0.label.hasPrefix("q") })
    }

    @Test func aQuestionIsToldWithItsWords() {
        let all = [node("AXStaticText", "Silinsin mi?", 80, 380, 240, 20), node("AXStaticText", "Geri alınamaz.", 80, 405, 240, 20), node("AXButton", "Sil", 80, 450, 110, 48), node("AXButton", "Vazgeç", 210, 450, 110, 48)]
        let asked = read(all, behind: false)
        #expect(asked.alert == "Silinsin mi? Geri alınamaz." && asked.elements.allSatisfy(\.isInAlert))
        // The same words on a page that answers beside them.
        #expect(read(all).alert == nil)
        // A menu lies over a page, and a finger beside it closes it.
        let menu = read(all, above: [node("AXGroup", "", 0, 0, 70, 874, id: "PopoverDismissRegion")])
        #expect(menu.alert != nil && menu.outside != nil)
    }

    @Test func anElementIsFoundAgainOrNotAtAll() throws {
        let r = read([node("AXButton", "Ekle", 330, 570, 32, 20), node("AXButton", "Ekle", 330, 622, 32, 20), node("AXButton", "Öde", 16, 200, 370, 52), node("AXButton", "", 16, 700, 370, 52)])
        func button(_ label: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double) -> ScreenElement { ScreenElement(.button, label, frame: .init(x: x, y: y, width: w, height: h)) }
        // Read just now, and the words around it have changed since: then its place counts.
        func find(_ e: ScreenElement) -> ScreenElement? { r.find(e, row: ["<00:12"])?.element }
        #expect(find(button("Ekle", 330, 620, 32, 20))?.frame.y == 622)
        // In the middle between two: either could be meant.
        #expect(find(button("Ekle", 330, 596, 32, 20)) == nil)
        #expect(find(button("Öde", 16, 260, 370, 52)) != nil && find(button("Sil", 16, 200, 370, 52)) == nil)
        #expect(find(button("", 16, 700, 370, 52)) != nil && find(button("", 16, 640, 370, 52)) == nil)
    }

    @Test func aYesToOneNeverPressesAnother() throws {
        func list(_ names: [String], from top: CGFloat = 200) -> SimulatorReading {
            read([node("AXHeading", "Kişiler", 20, 120, 200, 30)] + names.enumerated().flatMap { [node("AXStaticText", $1, 20, top + CGFloat($0) * 50, 100, 40), node("AXButton", "Sil", 300, top + CGFloat($0) * 50, 60, 40)] })
        }
        func button(_ r: SimulatorReading, _ n: Int) -> SimulatorReading.Item { r.items.filter { $0.element.label == "Sil" }[n] }
        let before = list(["Ayşe", "Mehmet", "Can"]), mehmet = button(before, 1)
        func y(_ now: SimulatorReading, age: UInt64 = 4_000) -> Double? { now.find(mehmet.element, row: mehmet.row, age: age)?.element.frame.y }
        #expect(y(before) == 250)
        // Scrolled a little, and moved down by a new row above: it is found where it is now, not where it was.
        #expect(y(list(["Ayşe", "Mehmet", "Can"], from: 170)) == 220 && y(list(["Zeynep", "Ayşe", "Mehmet", "Can"])) == 300 && y(list(["Zeynep", "Ayşe", "Mehmet", "Can"]), age: 0) == 300)
        // Another one stands in its place.
        #expect(y(list(["Ayşe", "Zeynep", "Can"])) == nil && y(list(["Ayşe", "Can"])) == nil)
        #expect(!list(["Ayşe", "Zeynep", "Can"]).elements.contains(mehmet.element) && list(["Ayşe", "Mehmet", "Can"]).elements.contains(mehmet.element))
        // The only one, on the next page.
        let one = button(list(["Ayşe"]), 0)
        #expect(list(["Zeynep"]).find(one.element, row: one.row, age: 4_000) == nil && list(["Ayşe"], from: 280).find(one.element, row: one.row, age: 4_000) != nil)
    }
}
