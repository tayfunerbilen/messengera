import CoreGraphics
import EraCore
import EraVoice
import Foundation
import Testing
@testable import EraService

/// A helper that writes down what it is asked.
private final class FakeLine: SimulatorLine, @unchecked Sendable {
    let steps = Shared<[SimulatorStep]>([]), over = Shared(false), most = Shared(0), now = Shared(0), answer = Shared(HandsAnswer(id: 1, outcome: SimulatorOutcome(width: 402, height: 874, text: "Done.")))
    let problem = Shared<LiveProblem?>(nil), pause = Shared(Duration.zero)
    var isOver: Bool { over.value }
    func opened() async -> LiveProblem? { problem.value }
    func take(_ step: SimulatorStep) async -> HandsAnswer? {
        steps.value.append(step)
        now.value += 1; most.value = max(most.value, now.value)
        try? await Task.sleep(for: pause.value)
        now.value -= 1
        return answer.value
    }
    func stop() async { over.value = true }
}

/// `era plugin simulator`.
struct SimulatorToolTests {
    private static let devices = [Simulator(udid: "AAAA", name: "iPhone 17", isBooted: true), Simulator(udid: "BBBB", name: "iPhone 17 Pro", isBooted: false),
                                  Simulator(udid: "CCCC", name: "Era", isBooted: true), Simulator(udid: "DDDD", name: "Era", isBooted: false)]
    private let line = FakeLine(), opened = Shared<[String]>([]), tools = Shared<[[String]]>([])

    private func adjust(_ d: inout Dependencies, _ devices: [Simulator] = devices) {
        let line = line, opened = opened, tools = tools
        d.simulators = { devices }
        d.moveSimulator = { opened.value.append($0); line.over.value = false; return line }
        d.xcrun = { args, _ in tools.value.append(args); return Tools.Output(status: 0, out: Data("light\n".utf8), err: Data()) }
    }
    private func tool(_ devices: [Simulator] = devices, rest: TimeInterval = 60) -> SimulatorTool {
        var d = Dependencies(makeConversation: { _, _, _, _ in FakeConversation() }, assessRisk: { _ in .low }, needsAnswer: { _ in false })
        adjust(&d, devices)
        return SimulatorTool(d, rest: rest)
    }
    private func call(_ json: String, session: String = "s1") throws -> SimulatorCall {
        try EraJSON.decode(SimulatorCall.self, from: Data((#"{"sessionId":"\#(session)","cwd":"/tmp","# + json.dropFirst()).utf8))
    }

    @Test func theSimulatorIsNeverGuessed() async throws {
        let t = tool()
        func device(_ json: String, usual: String? = nil) async throws -> String? { try await t.perform(call(json), usual: usual).device?.udid }
        #expect(try await device(#"{"action":"screenshot","device":"iphone 17"}"#) == "AAAA")
        #expect(try await device(#"{"action":"screenshot"}"#, usual: "CCCC") == "CCCC")
        // Two are on, two have the same name, and one is switched off.
        opened.value = []
        let two = try await t.perform(call(#"{"action":"tap","marker":"Sil"}"#), usual: nil), same = try await t.perform(call(#"{"action":"tap","marker":"Sil","device":"Era"}"#), usual: "AAAA")
        #expect(two.device == nil && two.problem?.contains("AAAA") == true && two.problem?.contains("CCCC") == true)
        #expect(same.device == nil && same.problem?.contains("DDDD") == true)
        let off = try await t.perform(call(#"{"action":"screenshot","device":"BBBB"}"#), usual: nil)
        #expect(off.device?.udid == "BBBB" && off.problem?.contains("boot") == true)
        #expect(try await t.perform(call(#"{"action":"screenshot","device":"Nowhere"}"#), usual: "AAAA").problem != nil)
        #expect(opened.value.isEmpty)
        // The only one that is on.
        #expect(try await tool([Self.devices[0], Self.devices[1]]).perform(call(#"{"action":"screenshot"}"#), usual: nil).device?.udid == "AAAA")
        #expect(try await t.perform(call(#"{"action":"list"}"#), usual: "CCCC").device?.udid == "CCCC")
        #expect(try await t.perform(call(#"{"action":"list"}"#), usual: nil).device == nil)
    }

    /// Points of the picture that this session has seen, never of another one's.
    @Test func pointsGoByTheOwnPicture() async throws {
        let t = tool()
        func tap(_ session: String) async throws -> Double? {
            _ = try await t.perform(call(#"{"action":"tap","x":10,"y":20,"device":"AAAA"}"#, session: session), usual: nil)
            return line.steps.value.last?.width
        }
        #expect(try await tap("s1") == nil)
        _ = try await t.perform(call(#"{"action":"inspect","device":"AAAA"}"#), usual: nil)
        #expect(try await tap("s1") == 402)
        #expect(try await tap("s2") == nil)
        // What a tap tells of the new size is no look at it.
        line.answer.value.outcome?.width = 874
        #expect(try await tap("s1") == 402)
        #expect(try await tap("s1") == 402)
    }

    @Test func oneHelperForEachThatGoesWhenItIsNotUsed() async throws {
        let t = tool(rest: 0.15)
        line.pause.value = .milliseconds(30)
        await withTaskGroup(of: Void.self) { g in for i in 0..<4 { g.addTask { _ = try? await t.perform(self.call(#"{"action":"inspect","device":"AAAA"}"#, session: "s\(i)"), usual: nil) } } }
        #expect(opened.value == ["AAAA"] && line.most.value == 1 && !line.isOver)
        _ = try await eventually("it goes") { line.isOver ? true : nil }
        _ = try await t.perform(call(#"{"action":"inspect","device":"AAAA"}"#), usual: nil)
        #expect(opened.value == ["AAAA", "AAAA"])
        await t.stop()
        #expect(line.isOver)
        #expect(try await t.perform(call(#"{"action":"inspect","device":"AAAA"}"#), usual: nil).problem != nil && opened.value.count == 2)
    }

    @Test func whoeverGoesAwayBeforeItsTurnTouchesNothing() async throws {
        let t = tool()
        line.pause.value = .milliseconds(150)
        let first = Task { try await t.perform(call(#"{"action":"inspect","device":"AAAA"}"#), usual: nil) }
        _ = try await eventually("the first runs") { line.steps.value.count == 1 ? true : nil }
        let second = Task { try await t.perform(call(#"{"action":"tap","marker":"Öde","device":"AAAA"}"#), usual: nil) }
        try await Task.sleep(for: .milliseconds(30))
        second.cancel()
        #expect(try await second.value.problem != nil)
        #expect(try await first.value.problem == nil && line.steps.value.count == 1)
    }

    @Test func whatIsWrongIsSaidBeforeAnythingIsDone() async throws {
        let t = tool()
        for json in [#"{"action":"tap"}"#, #"{"action":"tap","x":5}"#, #"{"action":"swipe","x":1,"y":1}"#, #"{"action":"touch_path","points":[{"x":1,"y":1}]}"#, #"{"action":"touch_path","points":[{"x":1,"y":1},{"x":1,"y":1,"dt_ms":5000}]}"#,
                     #"{"action":"text"}"#, #"{"action":"press_key","key":"f1"}"#, #"{"action":"button","name":"LOCK"}"#, #"{"action":"rotate"}"#, #"{"action":"set_appearance","state":"open"}"#, #"{"action":"open_url","url":"example"}"#,
                     #"{"action":"launch"}"#, #"{"action":"launch","app_path":"Era.app"}"#, #"{"action":"launch","app_path":"/tmp/none.app"}"#, #"{"action":"launch","bundle_id":"--console"}"#, #"{"action":"touch2_path"}"#, #"{"action":"set_posture"}"#, #"{"action":"?"}"#] {
            let r = try await t.perform(call(json.dropLast() + #","device":"AAAA"}"#), usual: nil)
            #expect(r.problem != nil && r.text == nil, "\(json)")
        }
        #expect(opened.value.isEmpty && tools.value.isEmpty)
    }

    @Test func anAppBuiltForAPhoneIsNotInstalled() async throws {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("era-\(UUID().uuidString).app"), t = tool()
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: app) }
        func launch(_ platform: String) async throws -> SimulatorReply {
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.x.y", "CFBundleSupportedPlatforms": [platform]], format: .xml, options: 0).write(to: app.appendingPathComponent("Info.plist"))
            return try await t.perform(call(#"{"action":"launch","app_path":"\#(app.path)","device":"AAAA"}"#), usual: nil)
        }
        #expect(try await launch("iPhoneOS").problem?.contains("iPhoneOS") == true && tools.value.isEmpty)
        #expect(try await launch("iPhoneSimulator").problem == nil)
        #expect(tools.value == [["simctl", "install", "AAAA", app.path]] && line.steps.value.last?.kind == .start(app: "com.x.y"))
    }

    /// Through the socket command. What is typed, opened and read stays out of the log, and what was started is what the phone can show.
    @Test func nothingOfItIsLogged() async throws {
        let b = try await Bench { self.adjust(&$0) }
        try await b.online()
        line.answer.value.outcome?.text = "gizli-okunan"
        for json in [#"{"action":"text","text":"gizli-yazi"}"#, #"{"action":"open_url","url":"https://gizli.example"}"#, #"{"action":"launch","bundle_id":"com.gizli.app"}"#, #"{"action":"gizli-is"}"#] {
            let args = try EraJSON.decode(JSONValue.self, from: Data((#"{"sessionId":"s1","cwd":"/tmp/proje","device":"AAAA","# + json.dropFirst()).utf8))
            _ = try await b.service.handle(SocketCommand(cmd: "plugin.simulator", args: args))
        }
        let log = try String(contentsOf: b.home.log, encoding: .utf8)
        #expect(log.contains("simulator: text done") && !log.contains("gizli"))
        #expect(await b.service.session("s1")?.live?.target == .simulator(udid: "AAAA", name: "iPhone 17", app: "com.gizli.app"))
    }

    // MARK: The page as text

    private func node(_ role: String, _ label: String, _ y: CGFloat, value: String = "", subrole: String = "", children: [SimulatorNode] = []) -> SimulatorNode {
        SimulatorNode(role: role, subrole: subrole, label: label, value: value, frame: CGRect(x: 20, y: y, width: 300, height: 40), children: children)
    }
    private func tree(_ all: [SimulatorNode]) -> SimulatorTree {
        let size = CGSize(width: 402, height: 874), root = SimulatorNode(role: "AXApplication", frame: CGRect(origin: .zero, size: size), children: all)
        return SimulatorTree(root, SimulatorReading(root, size: size) { p in all.first { $0.frame.contains(p) } })
    }

    @Test func aPasswordIsNotInTheText() {
        let t = tree([node("AXTextField", "Parola", 100, value: "gizli", subrole: "AXSecureTextField", children: [node("AXStaticText", "gizli", 100)]),
                      // With the eye beside it switched on, and one that only the text above it names.
                      node("AXTextField", "Yeni şifre", 160, value: "gizli", children: [node("AXStaticText", "gizli", 160)]), node("AXStaticText", "Doğrulama kodu", 220), node("AXTextField", "", 260, value: "gizli"),
                      node("AXTextField", "Kart", 320, value: "4111 1111 1111 1111"), node("AXTextField", "Ad", 380, value: "Ayşe")])
        #expect(!t.text.contains("gizli") && !t.text.contains("4111") && t.text.contains(#""Ad" ="Ayşe""#))
        #expect(t.text(of: "şifre") == #"TextField 20,160,300,40 secret "Yeni şifre""#)
    }

    @Test func aPartIsFoundByItsWords() {
        let t = tree([node("AXGroup", "Liste", 100, children: [node("AXButton", "Sil", 100), node("AXButton", "Öde", 140)]), node("AXButton", "Öde Şimdi", 200)])
        #expect(t.text(of: "liste") == "Group 20,100,300,40 \"Liste\"\n  Button 20,100,300,40 \"Sil\"\n  Button 20,140,300,40 \"Öde\"")
        #expect(t.text(of: "Vazgeç") == nil)
        // The whole label, and the button rather than the heading of the same name.
        let items = [ScreenElement.Kind.text, .button].map { SimulatorReading.Item(element: ScreenElement($0, "Sil", frame: .init(x: 0, y: 0, width: 9, height: 9)), point: .zero) }
        #expect(SimulatorTree.named("Sil", in: items).map(\.element.kind) == [.button] && SimulatorTree.named("Si", in: items).isEmpty)
    }

    /// The real helper, without an address to send pictures to.
    @Test func theHelperSaysThatASimulatorIsNotThere() async {
        final class Marker {}
        let l = LiveHelper(program: Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appendingPathComponent("era")).move(UUID().uuidString), why = await l.opened()
        // Without Xcode there are no simulators to look through.
        #expect(why == .notRunning || why == .noPicture)
        #expect(l.isOver)
        await l.stop()
    }
}
