import EraCore
import EraVoice
import Foundation

/// A helper that moves one simulator.
protocol SimulatorLine: Sendable {
    /// Nil: it can begin.
    func opened() async -> LiveProblem?
    /// It has ended, or is about to.
    var isOver: Bool { get }
    /// Nil: no answer in time, or no helper any more.
    func take(_ step: SimulatorStep) async -> HandsAnswer?
    func stop() async
}

/// `era plugin simulator`: what a session wants. Actions and names as in the simulator tool of the Claude app.
struct SimulatorCall: Decodable, Sendable {
    struct Point: Decodable, Sendable { var x, y: Double; var dt_ms: Double? }
    var sessionId, cwd: String
    var device: String?
    var action: String
    var x, y, x2, y2, duration: Double?
    var points: [Point]?
    var marker, text, key, name, app_path, bundle_id, url, state, direction: String?
    var count: Int?
    var read_screen: Bool?
}

/// All words are for Claude, in English.
struct SimulatorReply: Codable, Sendable, Equatable {
    struct Device: Codable, Sendable, Equatable { var udid, name: String }
    var device: Device?
    /// The space in which one touches. A picture is exactly as large.
    var width, height: Double?
    var text: String?
    /// A JPEG that is deleted a minute later.
    var image: String?
    var problem: String?
}

/// Moves simulators for the sessions. Whether a session may is asked by its plugin, before this is called.
/// One helper for each simulator in use, and one act at a time on each.
actor SimulatorTool {
    private struct Line { var simulator: Simulator, line: any SimulatorLine, names: Set<String>, uses = 0 }
    private struct Refusal: Error { var words: String; init(_ w: String) { words = w } }

    /// Without a call for so long, the helper goes.
    private let rest: TimeInterval
    private static let pictureLife: TimeInterval = 60
    private let deps: Dependencies
    private var lines: [String: Line] = [:]
    private var turns: [String: Task<Void, Never>] = [:]
    /// How large the screen was when a session looked at it last, by session and simulator.
    private var seen: [String: CGSize] = [:]
    private var pictures: Set<String> = []
    private var isOver = false

    init(_ d: Dependencies, rest: TimeInterval = 120) { deps = d; self.rest = rest }

    /// `usual`: the simulator that the session works with.
    func perform(_ c: SimulatorCall, usual: String?) async -> SimulatorReply {
        var found: Simulator?
        do {
            if let why = Self.unsupported[c.action] { throw Refusal(why) }
            guard Self.actions.contains(c.action) else { throw Refusal("There is no action “\(c.action)”. There are: \(Self.actions.joined(separator: ", ")).") }
            if c.action == "list" { return try await list(c.device, usual) }
            let s = try await find(c.device, usual)
            found = s
            guard s.isBooted || c.action == "boot" else { throw Refusal(Self.off(s)) }
            // Whatever is wrong with the call is said before anything is done.
            let step = try Self.step(c)
            return try await inTurn(s.udid) { try await self.run(c, step, s) }
        } catch {
            return SimulatorReply(device: found.map(Self.device), problem: (error as? Refusal)?.words ?? "It did not work. Take a screenshot to see how the simulator stands.")
        }
    }

    func stop() async {
        isOver = true
        let all = lines.values.map(\.line)
        lines = [:]
        await withTaskGroup(of: Void.self) { g in for l in all { g.addTask { await l.stop() } } }
        pictures.forEach { try? FileManager.default.removeItem(atPath: $0) }
        pictures = []
    }

    // MARK: Which one

    private static func device(_ s: Simulator) -> SimulatorReply.Device { .init(udid: s.udid, name: s.name) }
    private static func off(_ s: Simulator) -> String { "The simulator “\(s.name)” is switched off. Switch it on with the action boot." }
    private static func told(_ all: [Simulator]) -> String {
        all.sorted { ($0.isBooted ? 0 : 1, $0.name, $0.udid) < ($1.isBooted ? 0 : 1, $1.name, $1.udid) }.map { "\($0.name), \($0.udid), \($0.isBooted ? "booted" : "off")" }.joined(separator: "\n")
    }

    /// `device`: the one that is taken when a call names none, or the one that the given name means.
    private func list(_ wanted: String?, _ usual: String?) async throws -> SimulatorReply {
        let all = try await known()
        let one = wanted?.isEmpty == false ? try Self.choose(wanted, usual, all) : try? Self.choose(nil, usual, all)
        return SimulatorReply(device: one.map(Self.device), text: "The simulators of this Mac: name, udid, state.\n" + Self.told(all))
    }

    private func known() async throws -> [Simulator] {
        guard let all = await deps.simulators() else { throw Refusal("The simulators of this Mac cannot be listed. Xcode may be missing.") }
        return all
    }

    private func find(_ wanted: String?, _ usual: String?) async throws -> Simulator {
        // Asking for the list takes longer than a touch.
        let name = (wanted?.isEmpty == false ? wanted : usual)?.lowercased()
        if let name, let l = lines.values.first(where: { $0.names.contains(name) }), !l.line.isOver { return l.simulator }
        return try Self.choose(wanted, usual, try await known())
    }

    /// Never a guess: the wrong one belongs to somebody else.
    private static func choose(_ wanted: String?, _ usual: String?, _ all: [Simulator]) throws -> Simulator {
        if let wanted, !wanted.isEmpty {
            if let s = all.first(where: { $0.udid.caseInsensitiveCompare(wanted) == .orderedSame }) { return s }
            let same = all.filter { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }
            if same.count == 1 { return same[0] }
            throw Refusal(same.isEmpty ? "There is no simulator with this name or udid. There are:\n\(told(all))" : "Several simulators have this name. Give the udid of the one you mean:\n\(told(same))")
        }
        if let s = all.first(where: { $0.udid == usual }) { return s }
        let on = all.filter(\.isBooted)
        if on.count == 1 { return on[0] }
        throw Refusal(on.isEmpty ? "No simulator is switched on. Name one as device and switch it on with the action boot:\n\(told(all))" : "Several simulators are switched on. Name the one you mean as device:\n\(told(on))")
    }

    // MARK: Doing it

    /// One after another on each simulator, whoever asks.
    private func inTurn(_ udid: String, _ work: @escaping @Sendable () async throws -> SimulatorReply) async throws -> SimulatorReply {
        let before = turns[udid]
        let t = Task { () async throws -> SimulatorReply in
            await before?.value
            guard !Task.isCancelled else { throw Refusal("Nobody waited for it any more, so nothing was done.") }
            return try await work()
        }
        turns[udid] = Task { _ = try? await t.value }
        return try await withTaskCancellationHandler { try await t.value } onCancel: { t.cancel() }
    }

    private func run(_ c: SimulatorCall, _ step: SimulatorStep?, _ s: Simulator) async throws -> SimulatorReply {
        var reply = SimulatorReply(device: Self.device(s))
        switch c.action {
        case "boot":
            reply.text = s.isBooted ? "“\(s.name)” is on already." : try await boot(s)
            return reply
        case "appearance":
            reply.text = "The appearance is \(try await tool(["simctl", "ui", s.udid, "appearance"], 10))."
            return reply
        default: break
        }
        guard var step else { return reply }
        if c.action == "launch", let path = c.app_path { try await install(path, on: s) }
        let key = c.sessionId + " " + s.udid
        if let size = seen[key] { step.width = size.width; step.height = size.height }
        let line = try await line(to: s, as: c.device)
        defer { release(s.udid) }
        guard let a = await line.take(step), let o = a.outcome else {
            throw Refusal(Task.isCancelled ? "Nobody waited for it any more." : "The simulator gave no answer in time. Nobody knows whether it was done: look at a screenshot before you do it again.")
        }
        reply.width = o.width; reply.height = o.height; reply.text = o.text; reply.problem = o.problem
        if let p = a.photo { reply.image = p; keep(p) }
        // Only what shows positions counts as having looked.
        if o.problem == nil, reply.image != nil || c.action == "inspect" || step.reads, let w = o.width, let h = o.height {
            if seen.count > 200 { seen = [:] }
            seen[key] = CGSize(width: w, height: h)
        }
        return reply
    }

    private func line(to s: Simulator, as name: String?) async throws -> any SimulatorLine {
        if isOver { throw Refusal("The service is stopping.") }
        if let l = lines[s.udid], l.line.isOver { lines[s.udid] = nil; await l.line.stop() }
        if lines[s.udid] == nil {
            let made = deps.moveSimulator(s.udid)
            lines[s.udid] = Line(simulator: Simulator(udid: s.udid, name: s.name, isBooted: true), line: made, names: [s.udid.lowercased()])
            if let why = await made.opened() {
                lines[s.udid] = nil
                await made.stop()
                throw Refusal(why == .notRunning ? Self.off(s) : "“\(s.name)” is on, but it can be neither read nor touched. It may still be starting: try again in a few seconds. If it stays so, this version of Xcode is not supported.")
            }
        }
        guard lines[s.udid] != nil else { throw Refusal("The service is stopping.") }
        lines[s.udid]?.uses += 1
        if let name, !name.isEmpty { lines[s.udid]?.names.insert(name.lowercased()) }
        return lines[s.udid]!.line
    }

    private func release(_ udid: String) {
        guard let uses = lines[udid]?.uses else { return }
        Task { try? await Task.sleep(for: .seconds(rest)); await self.leave(udid, unless: uses) }
    }

    private func leave(_ udid: String, unless uses: Int) async {
        guard let l = lines[udid], l.uses == uses else { return }
        lines[udid] = nil
        await l.line.stop()
    }

    private func keep(_ picture: String) {
        pictures.insert(picture)
        Task { try? await Task.sleep(for: .seconds(Self.pictureLife)); self.drop(picture) }
    }
    private func drop(_ picture: String) { if pictures.remove(picture) != nil { try? FileManager.default.removeItem(atPath: picture) } }

    // MARK: Xcode's own tools. With the helper's limits none of this comes near the 180 s that a plugin waits.

    private func tool(_ args: [String], _ limit: TimeInterval) async throws -> String {
        let r = await deps.xcrun(args, limit)
        guard r.status == 0 else { throw Refusal(Self.refusal(r)) }
        return String(decoding: r.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What the tool said, for Claude.
    static func refusal(_ r: Tools.Output) -> String {
        if r.timedOut { return "It took too long and was stopped." }
        let words = String(decoding: r.err, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return "It did not work." + (words.isEmpty ? "" : " Xcode says: " + (words.count > 600 ? words.prefix(600) + "…" : words))
    }

    private func boot(_ s: Simulator) async throws -> String {
        _ = try await tool(["simctl", "boot", s.udid], 40)
        _ = try await tool(["simctl", "bootstatus", s.udid], 100)
        return "“\(s.name)” is on now."
    }

    private func install(_ path: String, on s: Simulator) async throws { _ = try await tool(["simctl", "install", s.udid, path], 90) }

    /// The id of an app that was built for a simulator.
    private static func bundle(at path: String) throws -> String {
        guard path.hasPrefix("/") else { throw Refusal("app_path has to be an absolute path.") }
        guard path.hasSuffix(".app") || path.hasSuffix(".app/"), let info = NSDictionary(contentsOfFile: path + "/Info.plist"), let id = info["CFBundleIdentifier"] as? String else {
            throw Refusal("There is no built iOS app at app_path. Build it for a simulator first, then give the path of the .app.")
        }
        if let platforms = info["CFBundleSupportedPlatforms"] as? [String], !platforms.contains(where: { $0.hasSuffix("Simulator") }) {
            throw Refusal("This app was built for \(platforms.joined(separator: ", ")), not for a simulator. Build it for the simulator.")
        }
        return id
    }

    // MARK: The call

    static let actions = ["list", "screenshot", "inspect", "tap", "swipe", "touch_path", "text", "press_key", "button", "rotate", "set_appearance", "appearance", "open_url", "launch", "boot"]
    private static let unsupported = [
        "attach": "There is nothing to attach to here. Take a screenshot, or switch the simulator on with boot.",
        "detach": "There is nothing to detach here: the simulator is let go by itself.",
        "touch2_path": "Two fingers are not possible with this tool.",
        "set_posture": "A folding device cannot be folded with this tool.", "posture": "The hinge of a folding device cannot be read with this tool.",
        "set_keyboard": "The keyboard cannot be switched with this tool. It appears when a field is tapped.",
    ]

    /// Nil for what needs no helper.
    static func step(_ c: SimulatorCall) throws -> SimulatorStep? {
        func spot(_ x: Double?, _ y: Double?) throws -> SimulatorStep.Spot? {
            if x == nil, y == nil { return nil }
            guard let x, let y, x.isFinite, y.isFinite else { throw Refusal("x and y belong together.") }
            return .init(x: x, y: y)
        }
        let marker = c.marker?.isEmpty == false ? c.marker : nil
        let kind: SimulatorStep.Kind
        switch c.action {
        case "screenshot": kind = .screenshot
        case "inspect": kind = .inspect(marker: marker, at: try spot(c.x, c.y))
        case "tap":
            let at = try spot(c.x, c.y)
            guard at != nil || marker != nil else { throw Refusal("A tap needs x and y, or a marker with the whole label.") }
            kind = .tap(marker: marker, at: at, seconds: c.duration.map { min(max($0, 0), 10) })
        case "swipe":
            guard let a = try spot(c.x, c.y), let b = try spot(c.x2, c.y2) else { throw Refusal("A swipe needs x, y, x2 and y2.") }
            let n = Int(min(max(c.duration ?? 0.3, 0.05), 10) * 1000 / 17)
            kind = .path((0...n).map { .init(x: a.x + (b.x - a.x) * Double($0) / Double(n), y: a.y + (b.y - a.y) * Double($0) / Double(n), wait: 17) })
        case "touch_path":
            guard let p = c.points, 2...2_000 ~= p.count, p.allSatisfy({ $0.x.isFinite && $0.y.isFinite && 0...1_000 ~= $0.dt_ms ?? 17 }), p.reduce(0, { $0 + ($1.dt_ms ?? 17) }) <= 30_000 else {
                throw Refusal("touch_path needs 2 to 2000 points, each with a dt_ms from 0 to 1000, and 30 seconds in all at most.")
            }
            kind = .path(p.map { .init(x: $0.x, y: $0.y, wait: Int($0.dt_ms ?? 17)) })
        case "text":
            guard let t = c.text, !t.isEmpty else { throw Refusal("There is no text to type.") }
            kind = .type(t)
        case "press_key":
            guard let k = c.key, SimulatorHands.keys[k] != nil else { throw Refusal("press_key needs one of these keys: \(SimulatorHands.keys.keys.sorted().joined(separator: ", ")).") }
            kind = .key(k, count: min(max(c.count ?? 1, 1), 20))
        case "button":
            guard c.name?.uppercased() == "HOME" else { throw Refusal("Only the button HOME can be pressed with this tool.") }
            kind = .home
        case "rotate":
            guard let d = c.direction, ["left", "right"].contains(d) else { throw Refusal("rotate needs the direction left or right.") }
            kind = .turn(toLeft: d == "left")
        case "set_appearance":
            guard let s = c.state, ["light", "dark"].contains(s) else { throw Refusal("set_appearance needs the state light or dark.") }
            kind = .look(isDark: s == "dark")
        case "open_url":
            guard let u = c.url, URL(string: u)?.scheme?.isEmpty == false else { throw Refusal("open_url needs a whole address with its scheme.") }
            kind = .open(url: u)
        case "launch":
            let built = try c.app_path.map(bundle)
            guard let id = c.bundle_id ?? built, !id.isEmpty, !id.hasPrefix("-") else { throw Refusal("launch needs app_path, or the bundle_id of an app that is installed.") }
            if let built, built != id { throw Refusal("The app at app_path is \(built), not \(id).") }
            kind = .start(app: id)
        default: return nil
        }
        return SimulatorStep(kind: kind, reads: c.read_screen == true && !["screenshot", "inspect"].contains(c.action))
    }
}

extension Service {
    func simulate(_ c: SimulatorCall) async -> SimulatorReply {
        let began = ContinuousClock.now
        let r = await simulatorTool.perform(c, usual: session(c.sessionId)?.live?.target.udid)
        log.write("simulator: \(SimulatorTool.actions.contains(c.action) ? c.action : "unknown action") \(r.problem == nil ? "done" : "refused") after \(Int((ContinuousClock.now - began) / .milliseconds(1))) ms")
        // Something was started there, so that is what the user will want to see.
        if c.action == "launch", r.problem == nil, let d = r.device, session(c.sessionId) != nil, let app = c.bundle_id ?? c.app_path.flatMap({ Bundle(path: $0)?.bundleIdentifier }) {
            _ = await nameLive([d.udid], app: app, isSure: true, session: c.sessionId)
        }
        return r
    }
}
