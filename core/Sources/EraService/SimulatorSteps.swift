import CoreGraphics
import CoreImage
import EraCore
import EraSim
import EraVoice
import Foundation

/// What a session does with a simulator through its own tool. Unlike a voice it goes by points of the upright screen, from the top left.
struct SimulatorStep: Codable, Sendable, Hashable {
    struct Spot: Codable, Sendable, Hashable {
        var x, y: Double
        /// Milliseconds before a finger that is down gets here.
        var wait: Int?
        var point: CGPoint { CGPoint(x: x, y: y) }
    }
    enum Kind: Codable, Sendable, Hashable {
        case screenshot
        /// Of the first with these words, or of what lies at the point. Else of all.
        case inspect(marker: String?, at: Spot?)
        /// `marker`: the whole label of the one that is meant.
        case tap(marker: String?, at: Spot?, seconds: Double?)
        case path([Spot])
        /// Added to what stands in the field with the keyboard.
        case type(String)
        case key(String, count: Int)
        case home
        case turn(toLeft: Bool)
        case look(isDark: Bool)
        case open(url: String)
        /// Starts an app that is installed, or starts it anew.
        case start(app: String)
    }
    var kind: Kind
    /// The size of the picture by which the points were chosen.
    var width, height: Double?
    /// Tells the page as it is afterwards.
    var reads = false

    /// Seconds after which nobody waits for it any more. It has its own limits for everything, and they are shorter.
    var patience: TimeInterval {
        switch kind {
        case .path(let p): 14 + Double(p.reduce(0) { $0 + ($1.wait ?? 0) }) / 1000
        case .tap(_, _, let s): 14 + (s ?? 0)
        case .key(_, let n): 14 + Double(n) * 0.2
        case .start, .open: 40
        default: 16
        }
    }
}

/// Every word of it is for Claude, in English.
struct SimulatorOutcome: Codable, Sendable, Hashable {
    var width, height: Double?
    var text: String?
    var problem: String?
}

/// Says why, in words for Claude.
private struct StepProblem: Error { var words: String; init(_ w: String) { words = w } }

extension SimulatorHands {
    /// Milliseconds. A page that never stands still, such as a game, is not waited for longer.
    private static let stillness: UInt64 = 1_500
    private static let command: UInt32 = 0xe3, shift: UInt32 = 0xe1
    /// The keys of the app's own tool, by their numbers on a keyboard.
    static let keys: [String: [UInt32]] = [
        "return": [0x28], "delete": [0x2a], "forward_delete": [0x4c], "right": [0x4f], "left": [0x50], "down": [0x51], "up": [0x52], "home": [0x4a], "end": [0x4d], "page_up": [0x4b], "page_down": [0x4e],
        "select_all": [command, 0x04], "undo": [command, 0x1d], "redo": [command, shift, 0x1d],
    ]

    /// The file belongs to the caller.
    func take(_ step: SimulatorStep) async -> (outcome: SimulatorOutcome, photo: URL?) {
        // The end of the act before it, and a touch right after connecting was lost once.
        await calm(until: movedAt + 900)
        while SimulatorEyes.now < connectedAt + 1_000 { await rest(50) }
        var o = SimulatorOutcome(), photo: URL?
        do {
            if Task.isCancelled { throw StepProblem("Nobody waited for it any more, so nothing was done.") }
            switch step.kind {
            case .screenshot:
                await calm(until: SimulatorEyes.now + Self.stillness)
                photo = try await picture()
            case .inspect(let marker, let spot): o.text = try await inspect(marker, spot, step)
            default:
                defer { movedAt = SimulatorEyes.now }
                o.text = try await move(step)
            }
            if step.reads { o.text = (o.text ?? "") + "\n\n" + (await read(within: 1_000).map(told) ?? "The app in front does not answer the screen reader. Take a screenshot.") }
        } catch let p as StepProblem { o.problem = p.words } catch { o.problem = Self.words(error as? ScreenProblem) }
        let size = sim.measuredSize()
        if size.width > 0 { o.width = size.width; o.height = size.height }
        return (o, photo)
    }

    private static func words(_ p: ScreenProblem?) -> String {
        switch p {
        case .notPossible: "This simulator does not do that."
        default: "The simulator does not take it. It may be starting, or hang. Take a screenshot to see how it stands."
        }
    }

    // MARK: Looking

    /// Exactly as large as the space in which one touches, so that nobody has to convert anything.
    private func picture() async throws -> URL {
        for _ in 0..<15 {
            let size = sim.measuredSize()
            // For a moment while it turns, the picture and the screen stand differently.
            if size.width > 0, let p = await upright(), (p.extent.width > p.extent.height) == (size.width > size.height) {
                let scale = CGAffineTransform(scaleX: size.width / p.extent.width, y: size.height / p.extent.height)
                let small = p.transformed(by: scale, highQualityDownsample: true).cropped(to: CGRect(origin: .zero, size: CGSize(width: size.width.rounded(), height: size.height.rounded())))
                if let f = Self.file(small) { return f }
            }
            await rest(100)
        }
        throw StepProblem("The simulator is on, but there is no picture of its screen yet. It may still be starting: try again in a few seconds.")
    }

    private func inspect(_ marker: String?, _ spot: SimulatorStep.Spot?, _ step: SimulatorStep) async throws -> String {
        await calm(until: SimulatorEyes.now + Self.stillness)
        guard let l = await read(within: Self.patience) else { throw StepProblem("The app in front does not answer the screen reader, so its elements cannot be listed. Use a screenshot.") }
        let tree = SimulatorTree(l.root, l.reading)
        if let spot {
            try check([spot], step)
            guard let hit = sim.element(at: spot.point) else { return "Nothing that answers lies at \(Self.at(spot.point))." }
            return tree.text(of: Self.plain(hit))
        }
        if let marker {
            guard let t = tree.text(of: marker) else { throw StepProblem("No element on the screen has a label with these words. Call inspect without a marker to see them all.") }
            return t
        }
        return told(l)
    }

    private func told(_ l: Look) -> String {
        let tree = SimulatorTree(l.root, l.reading).text
        return "\(Self.front(l))\nEach line: type, x,y,width,height in points, state, \"label\", =\"value\".\n" + (tree.isEmpty ? "(The app tells of no elements. Use a screenshot.)" : tree)
    }

    private static func front(_ l: Look) -> String {
        (l.state.name.isEmpty ? "" : "In front: “\(l.state.name)”.") + (l.state.alert.map { " Over it lies a question: “\($0)”." } ?? "") + (l.reading.keyboardTop.map { " The keyboard is open, from about y=\(Int($0)) down." } ?? "")
    }
    private static func at(_ p: CGPoint) -> String { "\(Int(p.x.rounded())),\(Int(p.y.rounded()))" }

    // MARK: Moving

    /// Points go by the picture that Claude has seen. On another screen they would hit something else.
    private func check(_ spots: [SimulatorStep.Spot], _ step: SimulatorStep) throws {
        let size = sim.measuredSize()
        guard size.width > 0 else { throw StepProblem("The simulator has no screen right now. It may still be starting.") }
        guard let w = step.width, let h = step.height else { throw StepProblem("Nothing was touched. Take a screenshot with this tool first, or call inspect: x and y are points of its own picture, not of the picture of another tool.") }
        guard abs(w - size.width) < 1, abs(h - size.height) < 1 else {
            throw StepProblem("Nothing was touched. The screen is \(Int(size.width))x\(Int(size.height)) points now, but was \(Int(w))x\(Int(h)) when you looked at it last. Take a new screenshot first.")
        }
        guard spots.allSatisfy({ $0.x >= 0 && $0.y >= 0 && $0.x <= size.width && $0.y <= size.height }) else { throw StepProblem("Nothing was touched. A point lies outside of the screen, which is \(Int(size.width))x\(Int(size.height)) points.") }
    }

    private func move(_ step: SimulatorStep) async throws -> String {
        switch step.kind {
        case .screenshot, .inspect: return ""
        case .tap(let marker, let spot, let seconds):
            let hold = UInt64(min(max(seconds ?? 0, 0), 10) * 1000)
            if let marker, spot == nil { return try await tap(marker, holding: max(hold, 60)) }
            guard let spot else { throw StepProblem("A tap needs x and y, or a marker with the whole label.") }
            try check([spot], step)
            touched = spot.point
            return try await does("Touched \(Self.at(spot.point)).") { try await self.drag([spot.point], holding: max(hold, 60)) }
        case .path(let spots):
            try check(spots, step)
            return try await does("The finger went from \(Self.at(spots[0].point)) to \(Self.at(spots[spots.count - 1].point)).") {
                try await self.drag(spots.map(\.point), pace: spots.map { UInt64(max($0.wait ?? 17, 17)) })
            }
        case .type(let text): return try await enter(text)
        case .key(let name, let count):
            guard let chord = Self.keys[name] else { throw StepProblem("There is no key with this name. There are: \(Self.keys.keys.sorted().joined(separator: ", ")).") }
            return try await does("Pressed \(name)\(count > 1 ? " \(count) times" : "").") { for _ in 0..<count { if !Task.isCancelled { try await self.press(chord) } } }
        case .home:
            return try await does("Went to the home screen.", isMeant: { Self.isSystem($0.process) }) { try await self.xcrun("simctl", "launch", self.udid, "com.apple.springboard") }
        case .look(let isDark): return try await does("The appearance is \(isDark ? "dark" : "light") now.") { try await self.xcrun("simctl", "ui", self.udid, "appearance", isDark ? "dark" : "light") }
        case .turn(let toLeft): return try await turn(toLeft: toLeft)
        case .open(let url):
            let before = readOnce()?.process, late = SimulatorEyes.now + 3_000
            // Another app takes a while to come. The same one may have only turned a page.
            return try await does("The address was opened.", isMeant: { $0.process != before || SimulatorEyes.now > late }, patience: 6_000) { try await self.xcrun("simctl", "openurl", self.udid, url) }
        case .start(let app): return try await start(app)
        }
    }

    /// Does it once and tells whether the screen has changed. A second try could pay twice.
    /// `isMeant`: what must have come of it, when more than one thing changes on the way.
    private func does(_ words: String, isMeant: @escaping (Look) -> Bool = { _ in true }, patience: UInt64 = SimulatorHands.patience, _ act: () async throws -> Void) async throws -> String {
        // An app that does not answer can still be touched.
        let before = readOnce(), sample = await sample(), since = SimulatorEyes.now
        try await act()
        var after: Look?
        if let before { after = await settle(before, sample, since, within: patience, isMeant: isMeant) }
        else {
            let end = SimulatorEyes.now + Self.stillness
            await rest(400)
            await calm(until: end)
            after = readOnce()
        }
        let isNew = Self.differ(sample, await self.sample()), hasChanged = before != nil && after != nil || isNew, now = after ?? before
        return words + (hasChanged ? " The screen has changed." : " Nothing on the screen has changed.") + (now.map { " " + Self.front($0) } ?? "")
    }

    private func tap(_ marker: String, holding: UInt64) async throws -> String {
        guard let l = await read(within: Self.patience) else { throw StepProblem("Nothing was touched: the app in front does not answer the screen reader. Take a screenshot and tap at x and y.") }
        let same = SimulatorTree.named(marker, in: l.reading.items)
        guard let item = same.first else {
            let isThere = SimulatorTree(l.root, l.reading).entries.contains { SimulatorTree.plain($0.element?.label ?? $0.node.label) == SimulatorTree.plain(marker) }
            throw StepProblem(isThere ? "Nothing was touched: it is on the page, but something lies over it or it is out of reach. Scroll, or look at a screenshot."
                : "Nothing was touched: no element that can be reached has exactly this label. Call inspect to see the labels.")
        }
        guard same.count == 1 else {
            throw StepProblem("Nothing was touched: \(same.count) elements have this label. Tap one of them at x and y: " + same.prefix(12).map { "\($0.element.kind.rawValue) at \(Self.at($0.point))" }.joined(separator: "; ") + ".")
        }
        touched = item.point
        return try await does("Touched the \(item.element.kind.rawValue) at \(Self.at(item.point))\(item.element.isEnabled ? "" : ", which is disabled").") { try await self.drag([item.point], holding: holding) }
    }

    private func press(_ chord: [UInt32]) async throws {
        var down: [UInt32] = []
        // Whatever happens, no key stays down.
        defer { for k in down.reversed() where !sim.key(k, isDown: false) { _ = sim.key(k, isDown: false) } }
        for k in chord {
            guard sim.key(k, isDown: true) else { throw StepProblem("The simulator does not take keys.") }
            down.append(k)
            await rest(30)
        }
        await rest(40)
    }

    /// The field with the keyboard. A page of the web tells of its fields only to a finger, so there it is the one that was touched.
    private func field(_ l: Look) -> (node: SimulatorNode, isSecret: Bool, element: EraSimElement)? {
        if let e = SimulatorTree(l.root, l.reading).entries.first(where: { $0.element?.kind == .field && $0.node.isFocused }), let f = fields.first(where: { $0.frame == e.node.frame && $0.element.isFocused }) {
            return (e.node, e.isSecret, f.element)
        }
        guard l.reading.keyboardTop != nil, let touched, let e = sim.wholeElement(at: touched), e.role.hasPrefix("AXText") else { return nil }
        let node = Self.plain(e), known = SimulatorReading.element(node)
        // Without a name nobody knows what it is for.
        return (node, known?.isSecret != false || known?.label.isEmpty != false, e)
    }

    /// The words themselves are never told again when the field may be for a password.
    private func enter(_ given: String) async throws -> String {
        guard let l = await read(within: Self.patience) else { throw StepProblem("Nothing was typed: the app in front does not answer the screen reader.") }
        guard let (node, isSecret, field) = field(l) else { throw StepProblem("Nothing was typed: no field that can be written into has the keyboard. Tap a field first.") }
        let isLong = field.role == "AXTextArea"
        var text = given, isSent = false
        if !isLong, text.last?.isNewline == true { text.removeLast(); isSent = true }
        guard isLong || !text.contains(where: \.isNewline) else { throw StepProblem("Nothing was typed: this field has a single line. Only a line break at the end is possible, it presses return.") }
        // A field for a password never tells what is in it.
        let isHidden = node.subrole == "AXSecureTextField", old = isHidden || node.value == node.placeholder ? "" : node.value, whole = old + text
        var words = "", now: Look? = l
        if !text.isEmpty {
            let sample = await sample(), since = SimulatorEyes.now
            guard sim.write(whole, into: field) else { throw StepProblem("Nothing was typed: this field cannot be written into.") }
            now = await settle(l, sample, since) ?? readOnce()
            let after = now.flatMap { self.field($0) }
            if isHidden { words = "Typed. It is a field for a password: what stood there before was replaced." }
            else if after == nil { words = "Typed. The field no longer has the keyboard." }
            else if after?.node.value == whole { words = "Typed. The field holds it now." }
            else { words = isSecret || after?.isSecret == true ? "Typed, but the field holds something else now. Look at a screenshot." : "Typed. The field holds “\(after?.node.value ?? "")” now." }
        }
        if isSent { return try await does(words + (words.isEmpty ? "" : " ") + "Pressed return.") { try await self.press([0x28]) } }
        return words + (now.map { " " + Self.front($0) } ?? "")
    }

    private func turn(toLeft: Bool) async throws -> String {
        let before = sim.measuredSize()
        try await xcrun("devicectl", "device", "orientation", "rotate", "--device", udid, toLeft ? "left" : "right")
        let end = SimulatorEyes.now + 2_000
        var size = before
        while SimulatorEyes.now < end, !Task.isCancelled {
            await rest(100)
            size = sim.measuredSize()
            if size != before { break }
        }
        await rest(300)
        await calm(until: SimulatorEyes.now + Self.stillness)
        return "The device was turned to the \(toLeft ? "left" : "right"). " + (size == before ? "The app in front stays as it was: it does not turn that way." : "The screen is \(Int(size.width))x\(Int(size.height)) points now. Take a new screenshot before you use x and y.")
    }

    private func start(_ app: String) async throws -> String {
        let before = readOnce()?.process
        try await xcrun("simctl", "launch", "--terminate-running-process", udid, app)
        let end = SimulatorEyes.now + 10_000
        var last: Look?, isThere = false
        while SimulatorEyes.now < end, !Task.isCancelled {
            await rest(200)
            guard let l = readOnce() else { continue }
            isThere = Self.bundle(l.process) == app && l.process != before
            // Its first question to the user comes from the system.
            if isThere || l.state.alert != nil && Self.isSystem(l.process), !l.state.elements.isEmpty, l == last { break }
            last = l
        }
        await calm(until: SimulatorEyes.now + Self.stillness)
        guard let last else { return "The app was started. It does not answer the screen reader yet. Take a screenshot." }
        return (isThere || last.state.alert != nil ? "The app was started." : "The app was started, but it is not in front now. It may have crashed. Take a screenshot.") + " " + Self.front(last)
    }

    private static func bundle(_ process: pid_t) -> String? { program(process).flatMap { NSDictionary(contentsOf: $0.appendingPathComponent("Info.plist"))?["CFBundleIdentifier"] as? String } }

    private func xcrun(_ args: String...) async throws {
        let r = await Tools.run("/usr/bin/xcrun", args, timeout: 20)
        guard r.status == 0 else { throw StepProblem(SimulatorTool.refusal(r)) }
    }
}
