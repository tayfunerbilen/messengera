import EraCore
import EraVoice
import Foundation

/// `era dev-hands`: what a voice can do with the shown thing, from the shell. Over the same helper and the same line as in a call, but without a relay.
enum DevHands {
    static let help = """
    era dev-hands <simulator name or udid | http address> [--app <bundle id>] [act ...]

    Test tool. Shows what is on the screen, or does one act after another and shows what is there then. Without an act it looks once. `-` takes them from stdin, one a line.
    It asks nothing: whatever is named here is done.

      look                        type:<field>=<text>, type:=<text> into the one with the keyboard
      tap:<label>, hold:<label>   scroll:<up|down|left|right>, far:<the same> to the end
      tap:<label>#2               the second one with this label. tap:#1 is the first one without a name
      back, home, restart         dark, light, wide, tall, desktop, mobile
      key:<name>, open:<path>     photo, wait:<seconds>
    """

    static func run(_ args: [String]) async throws -> Int32 {
        if args.isEmpty || args.contains("--help") { Terminal.out(help); return 0 }
        let o = try Options(args, values: ["app"])
        guard let name = o.words.first else { throw EraFailure(help) }
        var target = try await target(name)
        if case .simulator(let udid, let n, _) = target { target = .simulator(udid: udid, name: n, app: o["app"]) }
        // Nobody listens there. The pictures wait for a phone that never comes.
        let address = try LiveSocket.Address(RelayConfig(relay: "http://127.0.0.1:9", room: "r", token: "t", rootKey: SecureChannel.newRootKey().base64url), stream: "s")
        let began = ContinuousClock.now, show = LiveHelper().show(target, to: address)
        for await n in show.news {
            if case .failed(let p) = n { throw EraFailure("it cannot be shown: \(p.rawValue)") }
            break
        }
        Terminal.out("ready after \(ms(since: began))")
        guard let hands = show.hands else { await show.stop(); throw EraFailure("it can only be looked at") }
        var acts = Array(o.words.dropFirst()), isFine = true
        if acts.isEmpty { acts = ["look"] }
        if acts == ["-"] { while let l = readLine() { if !l.isEmpty { isFine = await perform(l, hands) && isFine } } }
        else { for a in acts { isFine = await perform(a, hands) && isFine } }
        await show.stop()
        return isFine ? 0 : 1
    }

    static func target(_ name: String) async throws -> LiveTarget {
        if name.hasPrefix("http"), let u = URL(string: name) { return .browser(url: u, name: name) }
        return try await DevLive.target(name)
    }

    private static func ms(since t: ContinuousClock.Instant) -> String { String(format: "%.0f ms", (ContinuousClock.now - t) / .milliseconds(1)) }

    /// False when it did not work.
    static func perform(_ word: String, _ hands: any Hands, isQuiet: Bool = false) async -> Bool {
        let parts = word.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init), what = parts.count > 1 ? parts[1] : ""
        switch parts[0] {
        case "wait": try? await Task.sleep(for: .seconds(Double(what) ?? 1)); return true
        case "look":
            let t = ContinuousClock.now
            guard let s = await hands.look() else { Terminal.out("> look: it cannot be read, \(ms(since: t))"); return false }
            Terminal.out("> look: \(ms(since: t))")
            show(s)
            return true
        case "photo":
            let t = ContinuousClock.now, u = await hands.photo()
            Terminal.out("> photo: \(u?.path ?? "none"), \(ms(since: t))")
            return u != nil
        default: break
        }
        // It may be typed into a field for a password.
        let word = parts[0] == "type" ? "type:\(what.prefix { $0 != "=" })" : word
        let act: ScreenAct
        do { act = try await self.act(parts[0], what, hands) } catch { Terminal.out("> \(word): \((error as? EraFailure)?.message ?? "\(error)")"); return false }
        let t = ContinuousClock.now
        do {
            let s = try await hands.act(act)
            Terminal.out("> \(word): done after \(ms(since: t))")
            if !isQuiet { show(s) }
            return true
        } catch {
            Terminal.out("> \(word): \(error) after \(ms(since: t))")
            return false
        }
    }

    private static func act(_ name: String, _ what: String, _ hands: any Hands) async throws -> ScreenAct {
        func element(_ label: String, isField: Bool = false) async throws -> ScreenElement {
            let words = label.split(separator: "#", omittingEmptySubsequences: false).map(String.init), n = words.count > 1 ? Int(words[1]) ?? 1 : 1
            let all = await hands.look()?.elements.filter { $0.label == words[0] && ($0.kind == .field || !isField) } ?? []
            // A heading often has the name of what is touched.
            let same = all.filter { $0.kind != .text }.isEmpty ? all : all.filter { $0.kind != .text }
            guard same.indices.contains(n - 1) else { throw EraFailure("not on the screen") }
            return same[n - 1]
        }
        switch name {
        case "tap": return .tap(try await element(what))
        case "hold": return .hold(try await element(what))
        case "type":
            let p = what.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard p.count == 2 else { throw EraFailure("type:<field>=<text>") }
            return .type(p[1], into: p[0].isEmpty ? nil : try await element(p[0], isField: true))
        case "scroll", "far":
            guard let d = ScreenAct.Direction(rawValue: what) else { throw EraFailure("up, down, left or right") }
            return .scroll(d, isFar: name == "far")
        case "back": return .back
        case "home": return .home
        case "restart": return .restart
        case "dark", "light": return .look(isDark: name == "dark")
        case "wide", "tall": return .turn(isLandscape: name == "wide")
        case "desktop", "mobile": return .layout(isDesktop: name == "desktop")
        case "key": return .key(what)
        case "open": return .open(what)
        default: throw EraFailure("there is no such act")
        }
    }

    private static func show(_ s: ScreenState) {
        Terminal.out("  \(s.name)\(s.path.map { " \($0)" } ?? ""), \(Int(s.width))x\(Int(s.height)), \(s.elements.count) elements\(s.alert.map { ", asks: \($0)" } ?? "")")
        for e in s.elements {
            let marks = [e.isEnabled ? "" : "off", e.isSecret ? "secret" : "", e.isInAlert ? "alert" : ""].filter { !$0.isEmpty }
            Terminal.out("    \(e.kind.rawValue) “\(e.label)”\(e.value.map { " = \($0)" } ?? "") \(Int(e.frame.x)),\(Int(e.frame.y)) \(Int(e.frame.width))x\(Int(e.frame.height))\(marks.isEmpty ? "" : " (\(marks.joined(separator: ", ")))")")
        }
    }
}
