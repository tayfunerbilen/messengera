import CoreImage
import CoreVideo
import EraCore
import EraSim
import EraVoice
import Foundation

/// Reads and moves the screen of a simulator. On a queue of its own, so that nothing here holds up the pictures.
/// It does one act after another: whoever calls waits for the last one.
actor SimulatorHands: Hands {
    private static let queue = DispatchSerialQueue(label: "live.hands", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { Self.queue.asUnownedSerialExecutor() }

    /// Milliseconds. The screen after an act is told after this time, whether it stands still or not.
    static let patience: UInt64 = 2_500
    /// When nothing at all has moved for so long, nothing will.
    private static let silence: UInt64 = 1_200

    struct Look: Equatable {
        var reading: SimulatorReading
        var state: ScreenState
        var process: pid_t
        /// All that the screen reader found.
        var root: SimulatorNode
        var at = SimulatorEyes.now
        /// Two looks at the same screen are equal. The end of an animation creeps by less than a point.
        static func == (a: Look, b: Look) -> Bool {
            func isSame(_ x: ScreenElement, _ y: ScreenElement) -> Bool {
                var z = y
                z.frame = x.frame
                return x == z && abs(x.frame.x - y.frame.x) < 1.5 && abs(x.frame.y - y.frame.y) < 1.5 && abs(x.frame.width - y.frame.width) < 2 && abs(x.frame.height - y.frame.height) < 2
            }
            let c = a.state.elements, d = b.state.elements
            return a.process == b.process && a.state.width == b.state.width && a.state.alert == b.state.alert && c.count == d.count && zip(c, d).allSatisfy(isSame)
                && a.reading.items.firstIndex(where: \.isFocused) == b.reading.items.firstIndex(where: \.isFocused)
        }
    }

    let udid: String
    private let app: String?
    let sim: EraSimHands, eyes: SimulatorEyes
    /// The elements of the last look that can be written into, in the order of its fields.
    private(set) var fields: [(frame: CGRect, element: EraSimElement)] = []
    /// What the caller has been told of the screen, to find it again.
    private var known: [Look] = []
    /// When the last act was over. Its animation may still run then.
    var movedAt: UInt64 = 0
    let connectedAt = SimulatorEyes.now
    /// Where a session's own tool has touched last.
    var touched: CGPoint?
    /// Where the finger is while it is down.
    private var finger: CGPoint?
    private var isOver = false
    /// The keyboard on the screen is hidden until this is over, or until a finger goes into a field.
    private var hidesKeyboard = false

    private init(udid: String, app: String?, sim: EraSimHands, eyes: SimulatorEyes) { self.udid = udid; self.app = app; self.sim = sim; self.eyes = eyes }

    /// Nil when this Mac or this Xcode has no way to do it.
    static func connect(udid: String, app: String?, developerFolder: String, eyes: SimulatorEyes) async -> SimulatorHands? {
        let made: SimulatorHands? = await withCheckedContinuation { c in
            queue.async {
                do { c.resume(returning: SimulatorHands(udid: udid, app: app, sim: try EraSimHands(device: udid, developerFolder: developerFolder), eyes: eyes)) }
                catch { Terminal.error("live: no hands, \(error.localizedDescription)"); c.resume(returning: nil) }
            }
        }
        // The first question takes the longest.
        if let made { Task { _ = await made.readOnce(); await made.wake() } }
        return made
    }

    // MARK: Looking

    func look() async -> ScreenState? {
        let l = await read(within: Self.patience)
        if let l { keep(l) }
        return l?.state
    }

    /// Long enough for a question and its answer, during which the screen is read again and again.
    private func keep(_ l: Look) { known = known.filter { $0.state != l.state }.suffix(15) + [l] }

    /// Apps only learn to answer a screen reader when the simulator is told so. It is a setting inside the simulator, which stays.
    private func wake() async {
        _ = await simctl(["spawn", udid, "defaults", "write", "com.apple.Accessibility", "ApplicationAccessibilityEnabled", "-bool", "true"])
        _ = await simctl(["spawn", udid, "notifyutil", "-p", "com.apple.accessibility.cache.ax"])
    }

    func read(within limit: UInt64) async -> Look? {
        let from = SimulatorEyes.now
        var isWoken = false
        while true {
            if let l = readOnce() { return l }
            guard SimulatorEyes.now - from < limit, !Task.isCancelled else { return nil }
            if !isWoken { isWoken = true; await wake() }
            await rest(150)
        }
    }

    /// Nil when the app does not answer, or not yet.
    func readOnce() -> Look? {
        guard let root = sim.read(), root.frame.width > 0 else { return nil }
        let size = sim.size
        let process = sim.process
        fields = []
        let top = node(root)
        let reading = SimulatorReading(top, size: size) { [sim] p in sim.element(at: p).map { Self.plain($0) } }
        let program = Self.program(process)
        let name = Self.isSystem(process) ? reading.alert == nil ? tx("Home Screen", tr: "Ana ekran") : "iOS" : root.label.isEmpty ? program?.deletingPathExtension().lastPathComponent ?? "" : root.label
        return Look(reading: reading, state: ScreenState(name: name, width: size.width, height: size.height, elements: reading.elements, alert: reading.alert), process: process, root: top)
    }

    private func node(_ e: EraSimElement) -> SimulatorNode {
        var n = Self.plain(e)
        n.children = e.children.map(node)
        if n.role.hasPrefix("AXText") { fields.append((e.frame, e)) }
        return n
    }

    static func plain(_ e: EraSimElement) -> SimulatorNode {
        SimulatorNode(role: e.role, subrole: e.subrole, label: e.label, value: e.value, placeholder: e.placeholder, id: e.identifier, frame: e.frame, point: e.point,
                      isEnabled: e.isEnabled, isFocused: e.isFocused, canScroll: e.canScroll)
    }

    /// Programs in a simulator are processes of this Mac.
    static func program(_ process: pid_t) -> URL? {
        var path = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let count = process > 0 ? proc_pidpath(process, &path, UInt32(path.count)) : 0
        guard count > 0 else { return nil }
        let u = URL(fileURLWithPath: String(decoding: path.prefix(Int(count)), as: UTF8.self)).deletingLastPathComponent()
        return u.pathExtension == "app" ? u : nil
    }

    /// The home screen, and the questions that the system asks.
    static func isSystem(_ process: pid_t) -> Bool { program(process)?.lastPathComponent == "SpringBoard.app" }

    // MARK: Acting

    func act(_ act: ScreenAct) async throws(ScreenProblem) -> ScreenState {
        // An alert that is still flying in shows its buttons already, but does not take a touch.
        await calm(until: movedAt + 900)
        // A touch right after connecting was lost once.
        while SimulatorEyes.now < connectedAt + 1_000 { await rest(50) }
        guard let before = await read(within: Self.patience) ?? blind(act) else { throw .broken }
        defer { movedAt = SimulatorEyes.now }
        let after = try await perform(act, before)
        keep(after)
        return after.state
    }

    /// An app that hangs does not answer, and that is when one wants to leave it or start it anew.
    private func blind(_ act: ScreenAct) -> Look? {
        guard act == .home || act == .restart else { return nil }
        let size = sim.size
        let nothing = SimulatorNode(role: "", frame: .zero)
        return Look(reading: SimulatorReading(nothing, size: size) { _ in nil }, state: ScreenState(name: "", width: size.width, height: size.height, elements: []), process: 0, root: nothing)
    }

    private func perform(_ act: ScreenAct, _ before: Look) async throws(ScreenProblem) -> Look {
        switch act {
        case .tap(let e): return try await press(e, before, for: 60)
        case .hold(let e): return try await press(e, before, for: 900)
        case .type(let text, let e): return try await type(text, into: e, before)
        case .scroll(let direction, let isFar): return try await scroll(direction, isFar: isFar, before)
        case .back: return try await back(before)
        case .home:
            // The app is still told to be in front while it flies away.
            return try await change(before, isMeant: { Self.isSystem($0.process) }) { () async throws(ScreenProblem) in try await self.tool(["simctl", "launch", self.udid, "com.apple.springboard"]) }
        case .look(let isDark):
            return try await change(before) { () async throws(ScreenProblem) in try await self.tool(["simctl", "ui", self.udid, "appearance", isDark ? "dark" : "light"]) }
        case .turn(let isLandscape): return try await turn(isLandscape, before)
        case .restart: return try await restart(before)
        case .key(let name):
            guard let usage = Self.usage(of: name) else { throw .notPossible }
            return try await change(before) { () async throws(ScreenProblem) in
                guard self.sim.key(usage, isDown: true) else { throw .notPossible }
                // A game looks at its keys once for every picture.
                await self.rest(100)
                if !self.sim.key(usage, isDown: false) { _ = self.sim.key(usage, isDown: false) }
            }
        case .layout, .open: throw .notPossible
        }
    }

    /// Runs a move and waits until the screen shows what came of it.
    /// Never does it twice: a touch that seems to have done nothing may have paid.
    /// `isMeant`: what must have come of it, when more than one thing changes on the way.
    private func change(_ before: Look, isMeant: (Look) -> Bool = { _ in true }, _ move: () async throws(ScreenProblem) -> Void) async throws(ScreenProblem) -> Look {
        if Task.isCancelled { throw .broken }
        let sample = await sample(), since = SimulatorEyes.now
        try await move()
        if let after = await settle(before, sample, since, isMeant: isMeant) { return after }
        // Nobody knows what came of it, so it is not called nothing.
        guard let now = readOnce() else { throw .broken }
        if now != before { return now }
        throw .nothingHappened
    }

    /// Waits until the picture stands still for a moment.
    func calm(until end: UInt64) async {
        while SimulatorEyes.now < end, SimulatorEyes.now - min(eyes.changedAt, SimulatorEyes.now) < 120 { await rest(30) }
    }

    /// Nil when nothing has changed.
    func settle(_ before: Look, _ sample: [UInt8], _ since: UInt64, within limit: UInt64 = patience, isMeant: (Look) -> Bool = { _ in true }) async -> Look? {
        var last: Look?, first: UInt64 = 0
        while SimulatorEyes.now - since < limit, !Task.isCancelled {
            await rest(80)
            // An app that is just working on it does not answer.
            guard let l = readOnce() else { last = nil; continue }
            let now = SimulatorEyes.now
            if l != before {
                if l != last { first = now }
                // While a page flies in, the one before can still be read beside it, and between the two there may be nothing.
                else if now - min(now, eyes.changedAt) > 100 || now - first > 420, !l.state.elements.isEmpty, isMeant(l) { return l }
            } else if now - since > Self.silence, now - max(since, eyes.changedAt) > 300 { break }
            last = l
        }
        guard let l = last ?? readOnce() else { return nil }
        if l != before { return l }
        return Self.differ(sample, await self.sample()) ? l : nil
    }

    // MARK: A finger

    private func press(_ e: ScreenElement, _ before: Look, for time: UInt64) async throws(ScreenProblem) -> Look {
        let item = try find(e, before)
        if e.kind == .field { showKeyboard() }
        return try await change(before) { () async throws(ScreenProblem) in try await self.drag([item.point], holding: time) }
    }

    private func find(_ e: ScreenElement, _ l: Look) throws(ScreenProblem) -> SimulatorReading.Item {
        guard let k = known.last(where: { $0.state.elements.contains(e) }), let was = k.reading.items.first(where: { $0.element == e }), k.process == l.process,
              // "Tamam" under other words is another button.
              !e.isInAlert || k.state.alert == l.state.alert,
              let item = l.reading.find(e, row: was.row, age: l.at - k.at) else { throw .gone }
        return item
    }

    /// From point to point, one every 17 ms unless `pace` tells the time before each. It is always lifted again, even when nobody waits any more.
    func drag(_ points: [CGPoint], holding: UInt64 = 0, pace: [UInt64] = []) async throws(ScreenProblem) {
        guard let first = points.first, let last = points.last else { return }
        guard !Task.isCancelled, !isOver, sim.touch(.down, at: first) else { throw .broken }
        finger = first
        if holding > 0 { await rest(holding) }
        for (i, p) in points.enumerated().dropFirst() {
            await rest(pace.indices.contains(i) ? pace[i] : 17)
            // Nobody waits any more, and a long way would keep the finger down.
            if !pace.isEmpty, Task.isCancelled { break }
            if finger != nil { finger = p; _ = sim.touch(.move, at: p) }
        }
        if points.count > 1 { await rest(17) }
        guard finger != nil else { throw .broken }
        let end = finger ?? last
        finger = nil
        if !sim.touch(.up, at: end), !sim.touch(.up, at: end) { throw .broken }
    }

    /// Before this process ends. A finger that nobody lifts stays on the screen of the simulator.
    func letGo() {
        isOver = true
        if let f = finger { finger = nil; _ = sim.touch(.up, at: f) }
        showKeyboard()
    }

    /// `isGentle`: it comes to rest under the finger, so nothing goes on by itself.
    static func way(_ a: CGPoint, _ b: CGPoint, steps: Int, isGentle: Bool) -> [CGPoint] {
        (0...steps).map { i in
            let t = CGFloat(i) / CGFloat(steps), k = isGentle ? 1 - pow(1 - t, 3) : t
            return CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k)
        }
    }

    /// Goes on when nobody waits for it any more: a finger must not be left on the screen, nor rush.
    func rest(_ ms: UInt64) async { await withCheckedContinuation { c in Self.queue.asyncAfter(deadline: .now() + .milliseconds(Int(ms))) { c.resume() } } }

    private func scroll(_ direction: ScreenAct.Direction, isFar: Bool, _ before: Look) async throws(ScreenProblem) -> Look {
        guard let (a, b) = Self.path(direction, before.reading) else { throw .notPossible }
        let gentle = Self.way(a, b, steps: 22, isGentle: true)
        guard isFar else { return try await change(before) { () async throws(ScreenProblem) in try await self.drag(gentle) } }
        // As fast on a screen that lies on its side, where the way is short.
        let quick = Self.way(a, b, steps: min(5, max(2, Int(hypot(b.x - a.x, b.y - a.y) / 100))), isGentle: false), sample = await sample(), end = SimulatorEyes.now + 8_000
        var last = before
        repeat {
            // Each one adds to the way that is left of the one before.
            for _ in 0..<(last == before ? 3 : 2) { try await drag(quick); await rest(60) }
            await calm(until: SimulatorEyes.now + 1_200)
            guard let l = readOnce() else { continue }
            if l == last { break }
            last = l
        } while SimulatorEyes.now < end && !Task.isCancelled
        if last != before { return last }
        guard Self.differ(sample, await self.sample()) else { throw .nothingHappened }
        return last
    }

    /// Where the finger goes, inside what can be scrolled and away from the edges, which belong to the system.
    private static func path(_ direction: ScreenAct.Direction, _ r: SimulatorReading) -> (CGPoint, CGPoint)? {
        let screen = CGRect(origin: .zero, size: r.size)
        var area = r.scrollers.filter { $0.height > 80 && $0.width > 80 }.max { $0.width * $0.height < $1.width * $1.height } ?? screen
        let isBarBelow = r.elements.contains { $0.kind == .tab && $0.frame.y > screen.height * 0.7 }
        let top = max(area.minY, 110 * min(1, screen.height / 800)), bottom = min(area.maxY, r.keyboardTop ?? screen.maxY - (isBarBelow ? 100 : 50))
        area = CGRect(x: max(area.minX, 24), y: top, width: min(area.maxX, screen.maxX - 24) - max(area.minX, 24), height: bottom - top)
        guard area.width > 60, area.height > 60 else { return nil }
        let isUpright = direction == .up || direction == .down
        for inset in [0.12, 0.2, 0.28] as [CGFloat] {
            for part in [0.5, 0.12, 0.88, 0.3, 0.7] as [CGFloat] {
                let near = isUpright ? CGPoint(x: area.minX + area.width * part, y: area.maxY - area.height * inset) : CGPoint(x: area.maxX - area.width * inset, y: area.minY + area.height * part)
                let far = isUpright ? CGPoint(x: near.x, y: area.minY + area.height * inset) : CGPoint(x: area.minX + area.width * inset, y: near.y)
                let (a, b) = direction == .down || direction == .right ? (near, far) : (far, near)
                // A slider or a switch would move instead, and a button as large as the whole way would be pressed.
                let isBlocked = r.items.contains { i in
                    let e = i.element, f = CGRect(x: e.frame.x, y: e.frame.y, width: e.frame.width, height: e.frame.height).insetBy(dx: -6, dy: -6)
                    if e.kind == .toggle { return hypot(a.x - i.point.x, a.y - i.point.y) < 45 }
                    return f.contains(a) && (e.kind == .slider || e.kind != .text && e.kind != .image && f.contains(b))
                }
                if !isBlocked { return (a, b) }
            }
        }
        return nil
    }

    private func back(_ before: Look) async throws(ScreenProblem) -> Look {
        let r = before.reading
        // A menu goes away when one touches beside it. Leaving an alert is an answer, so it has to be said which.
        if let p = r.outside { return try await change(before) { () async throws(ScreenProblem) in try await self.drag([p], holding: 60) } }
        guard r.alert == nil, !Self.isSystem(before.process) else { throw .notPossible }
        if let b = r.items.first(where: \.isBack) { return try await change(before) { () async throws(ScreenProblem) in try await self.drag([b.point], holding: 60) } }
        if let top = r.sheetTop {
            let x = r.size.width / 2, way = Self.way(CGPoint(x: x, y: max(top + 4, 4)), CGPoint(x: x, y: r.size.height - 8), steps: 14, isGentle: false)
            return try await change(before) { () async throws(ScreenProblem) in try await self.drag(way) }
        }
        if r.keyboardTop != nil { return try await change(before) { () async throws(ScreenProblem) in guard self.hideKeyboard(before) else { throw .notPossible } } }
        let y = r.size.height / 2, way = Self.way(CGPoint(x: 1, y: y), CGPoint(x: r.size.width * 0.8, y: y), steps: 14, isGentle: false)
        return try await change(before) { () async throws(ScreenProblem) in try await self.drag(way) }
    }

    // MARK: Typing

    private func type(_ text: String, into e: ScreenElement?, _ before: Look) async throws(ScreenProblem) -> Look {
        let item: SimulatorReading.Item
        if let e { item = try find(e, before) } else {
            guard let focused = before.reading.items.first(where: { $0.isFocused && $0.element.kind == .field }) else { throw .gone }
            // Nobody has said that it is one for a password.
            guard !focused.element.isSecret else { throw .notPossible }
            item = focused
        }
        guard item.element.kind == .field else { throw .notPossible }
        var now = before
        if !item.isFocused {
            // So that the user sees where it goes. It works without, too.
            try await drag([item.point], holding: 60)
            let end = SimulatorEyes.now + 1_000
            while SimulatorEyes.now < end {
                await rest(120)
                guard let l = readOnce() else { continue }
                now = l
                if l.reading.items.contains(where: { $0.isFocused && $0.element.kind == .field }) { break }
            }
        }
        // The keyboard may have moved it.
        guard let there = now.reading.find(item.element, row: item.row) ?? now.reading.items.first(where: { $0.isFocused && $0.element.kind == .field && $0.element.isSecret == item.element.isSecret }),
              let field = fields.first(where: { abs(Double($0.frame.minX) - there.element.frame.x) < 0.02 && abs(Double($0.frame.minY) - there.element.frame.y) < 0.02 }) else { throw .gone }
        if Task.isCancelled { throw .broken }
        let sample = await sample(), since = SimulatorEyes.now
        guard sim.write(text, into: field.element) else { throw .notPossible }
        _ = hideKeyboard(now)
        if let after = await settle(now, sample, since) { return after }
        // It stood there already.
        if !there.element.isSecret, there.element.value ?? "" == text { return now }
        throw .nothingHappened
    }

    /// It lies over half of the page and over its tabs, which the next sentence may want.
    private func hideKeyboard(_ l: Look) -> Bool {
        guard l.reading.keyboardTop != nil, sim.setRealKeyboard(true) else { return false }
        hidesKeyboard = true
        return true
    }

    private func showKeyboard() { if hidesKeyboard { hidesKeyboard = false; _ = sim.setRealKeyboard(false) } }

    /// The number of a key on a keyboard, from the name that browsers give it.
    static func usage(of key: String) -> UInt32? {
        let named: [String: UInt32] = ["Enter": 0x28, "Escape": 0x29, "Backspace": 0x2a, "Tab": 0x2b, "Space": 0x2c, " ": 0x2c, "ArrowRight": 0x4f, "ArrowLeft": 0x50, "ArrowDown": 0x51, "ArrowUp": 0x52]
        if let n = named[key] { return n }
        guard key.utf8.count == 1, let c = key.lowercased().utf8.first else { return nil }
        switch c {
        case UInt8(ascii: "a")...UInt8(ascii: "z"): return UInt32(c - UInt8(ascii: "a")) + 0x04
        case UInt8(ascii: "1")...UInt8(ascii: "9"): return UInt32(c - UInt8(ascii: "1")) + 0x1e
        case UInt8(ascii: "0"): return 0x27
        default: return nil
        }
    }

    // MARK: Public tools

    private func turn(_ isLandscape: Bool, _ before: Look) async throws(ScreenProblem) -> Look {
        func isAcross(_ l: Look) -> Bool { l.state.width > l.state.height }
        guard isAcross(before) != isLandscape else { throw .nothingHappened }
        try await turnDevice(isLandscape)
        let after = await settle(before, await sample(), SimulatorEyes.now, isMeant: { isAcross($0) == isLandscape })
        if let after, isAcross(after) == isLandscape { return after }
        // An app that does not turn stays as it is, and so does the device.
        try await turnDevice(!isLandscape)
        throw .nothingHappened
    }

    private func turnDevice(_ isLandscape: Bool) async throws(ScreenProblem) {
        try await tool(["devicectl", "device", "orientation", "set", "--device", udid, isLandscape ? "landscapeLeft" : "portrait"])
    }

    /// The app that is being built, else the one in front.
    private func restart(_ before: Look) async throws(ScreenProblem) -> Look {
        let front = Self.program(before.process).flatMap { NSDictionary(contentsOf: $0.appendingPathComponent("Info.plist"))?["CFBundleIdentifier"] as? String }
        guard let id = app ?? front, id != "com.apple.springboard" else { throw .notPossible }
        try await tool(["simctl", "launch", "--terminate-running-process", udid, id])
        let end = SimulatorEyes.now + 6_000
        var last: Look?
        while SimulatorEyes.now < end, !Task.isCancelled {
            if let l = readOnce(), l.process != before.process, !l.state.elements.isEmpty {
                if l == last { return l }
                last = l
            }
            await rest(200)
        }
        guard let last else { throw .broken }
        return last
    }

    private func tool(_ args: [String]) async throws(ScreenProblem) {
        let r = await Tools.run("/usr/bin/xcrun", args, timeout: 10)
        guard r.status == 0 else { throw .notPossible }
    }
    private func simctl(_ args: [String]) async -> Bool { await Tools.run("/usr/bin/xcrun", ["simctl"] + args, timeout: 10).status == 0 }

    // MARK: The picture

    /// One point of brightness in every twelve of the picture, without the clock.
    func sample() async -> [UInt8] {
        guard let p = await eyes.picture(), CVPixelBufferGetPixelFormatType(p.pixels) == kCVPixelFormatType_32BGRA else { return [] }
        CVPixelBufferLockBaseAddress(p.pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(p.pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(p.pixels) else { return [] }
        let w = CVPixelBufferGetWidth(p.pixels), h = CVPixelBufferGetHeight(p.pixels), row = CVPixelBufferGetBytesPerRow(p.pixels)
        // Where the clock is, by the turns that make the picture upright. The bars that show how far one has scrolled come and go along the edges.
        let bar = Int(Double(max(w, h)) * 0.065), edge = 36
        let xs = (p.turns % 4 == 3 ? bar : edge)..<(w - (p.turns % 4 == 1 ? bar : edge)), ys = (p.turns % 4 == 0 ? bar : edge)..<(h - (p.turns % 4 == 2 ? bar : edge))
        guard w > 3 * bar, h > 3 * bar else { return [] }
        var all: [UInt8] = []
        all.reserveCapacity((w / 12 + 1) * (h / 12 + 1))
        for y in stride(from: ys.lowerBound, to: ys.upperBound, by: 12) {
            let line = base.advanced(by: y * row).assumingMemoryBound(to: UInt8.self)
            for x in stride(from: xs.lowerBound, to: xs.upperBound, by: 12) { all.append(UInt8((Int(line[x * 4]) + 2 * Int(line[x * 4 + 1]) + Int(line[x * 4 + 2])) / 4)) }
        }
        return all
    }

    /// A cursor that blinks is less than this.
    static func differ(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        a.count != b.count || zip(a, b).reduce(0) { $0 + (abs(Int($1.0) - Int($1.1)) > 20 ? 1 : 0) } >= 8
    }

    func photo() async -> URL? {
        guard let turned = await upright() else { return nil }
        let k = min(1, 1600 / max(turned.extent.width, turned.extent.height, 1))
        return Self.file(turned.transformed(by: CGAffineTransform(scaleX: k, y: k)))
    }

    func upright() async -> CIImage? { await eyes.picture().map { CIImage(cvPixelBuffer: $0.pixels).oriented([.up, .right, .down, .left][$0.turns % 4]) } }

    static func file(_ picture: CIImage) -> URL? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("era-screen-\(UUID().uuidString).jpg")
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let d = drawing.jpegRepresentation(of: picture, colorSpace: space,
                                                      options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.75]),
              FileManager.default.createFile(atPath: file.path, contents: d, attributes: [.posixPermissions: 0o600]) else { return nil }
        return file
    }
    private static let drawing = CIContext()
}
