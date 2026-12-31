import CoreGraphics
import EraCore
import EraVoice
import Foundation

/// `era dev-screen`: a whole service for `era dev-phone` in which a screen can be moved and changed by voice, without a simulator, a model or a session.
enum DevScreen {
    static let help = """
    era dev-screen <step> … [--work <seconds>] [--act <seconds>] [--relay-folder <folder>] [--real]

    Test tool. Starts a relay (bun) and a service of its own in a new folder, with a screen that is only played. Prints one JSON line for everything
    that happens, first of all the file for: era dev-phone --home <folder> --pair-file <file>. Ctrl-C ends it.
    The phone needs {"cmd":"hello","live":true}, then {"cmd":"call","sessionId":"s1"} and {"cmd":"show","live":true}.

    Every answer of the phone, whatever is in it, leads to the next step:
      move            moves the screen and says so          silent           the same without a word before it
      touch           asks before it touches                yes              touches it after all
      order:<words>   work for the session                  move-order:<words>   first the screen, then the work
      say:<words>     only talks

      --work   so long the played session works on an order (3). It answers in two sentences, asks something back when the words hold "?",
               and fails when they hold "!"
      --act    so long the screen moves (1)
      --real   the real conversation instead of the steps
    """

    private static func tell(_ event: String, _ fields: [String: JSONValue] = [:]) {
        let o = JSONValue.object(fields.merging(["event": .string(event), "at": .int(Int64(Date().timeIntervalSince1970 * 1000))]) { $1 })
        Terminal.out(String(decoding: (try? EraJSON.encode(o)) ?? Data(), as: UTF8.self))
    }

    private struct Screen: Hands {
        func look() async -> ScreenState? {
            func e(_ k: ScreenElement.Kind, _ l: String, _ y: Double) -> ScreenElement { ScreenElement(k, l, frame: .init(x: 20, y: y, width: 200, height: 44)) }
            return ScreenState(name: tx("Sample", tr: "Örnek"), width: 390, height: 844, elements: [e(.text, tx("Welcome", tr: "Hoş geldin"), 80), e(.button, tx("Settings", tr: "Ayarlar"), 160), e(.button, tx("Delete account", tr: "Hesabı sil"), 220)])
        }
        func act(_ act: ScreenAct) async throws(ScreenProblem) -> ScreenState {
            tell("touch", ["act": .string("\(act)")])
            guard let s = await look() else { throw .broken }
            return s
        }
        func photo() async -> URL? {
            guard let c = CGContext(data: nil, width: 390, height: 844, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            c.setFillColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)
            c.fill(CGRect(x: 0, y: 0, width: 390, height: 844))
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("era-screen-\(UUID().uuidString).jpg")
            guard let d = c.makeImage().flatMap(Pictures.jpeg), (try? d.write(to: file)) != nil else { return nil }
            return file
        }
    }

    private struct Show: LiveShow {
        let news: AsyncStream<LiveNews>, yield: AsyncStream<LiveNews>.Continuation
        var hands: (any Hands)? { Screen() }
        init() { (news, yield) = AsyncStream.makeStream(of: LiveNews.self); yield.yield(.ready) }
        func stop() async { yield.finish(); tell("picture is off") }
    }
    private struct Stage: LiveStage {
        func show(_ target: LiveTarget, to address: LiveSocket.Address) -> any LiveShow { Show() }
    }

    /// Goes on in the next conversation of the same call.
    private actor Steps {
        var left: [String]
        init(_ all: [String]) { left = all }
        func next() -> String { left.isEmpty ? "say:" + tx("That was the last step.", tr: "Senaryo bitti.") : left.removeFirst() }
    }

    private actor Played: Conversation {
        private let steps: Steps, kind: RequestKind, prompt: String, time: Double
        private var hands: (any Hands)?
        private var plan = ""
        init(_ s: Steps, _ r: EraRequest, time: Double) { steps = s; kind = r.kind; prompt = r.prompt; self.time = time }
        func open(greets: Bool) -> Step { tell("conversation", ["kind": .string(kind.rawValue)]); return Step(text: prompt, expects: .reply) }
        func gets(_ hands: (any Hands)?) { self.hands = hands; tell("hands", ["there": .bool(hands != nil)]) }
        func hear(wav: URL) async -> Step {
            plan = await steps.next()
            tell("heard", ["step": .string(plan)])
            let words = plan.firstIndex(of: ":").map { String(plan[plan.index(after: $0)...]) } ?? plan
            var s = Step(text: "", expects: .reply, heard: words)
            switch plan.prefix(while: { $0 != ":" }) {
            case "order": s.text = tx("On it.", tr: "Hemen yaptırıyorum."); s.order = words
            case "say": s.text = words
            case "silent": s.acts = true
            default: s.text = tx("Let me see.", tr: "Bakıyorum."); s.acts = true
            }
            return s
        }
        func act() async -> Step {
            guard let hands else { return Step(text: tx("There is no screen.", tr: "Ekran yok."), expects: .reply) }
            let end = Date() + time
            while Date() < end { do { try await Task.sleep(for: .milliseconds(50)) } catch { tell("stopped"); return Step(text: "", expects: .reply) } }
            let button = await hands.look()?.elements[plan == "yes" ? 2 : 1]
            guard let button else { return Step(text: tx("I couldn't read the screen.", tr: "Ekranı okuyamadım."), expects: .reply) }
            if plan == "touch" { return Step(text: tx("Should I press “Delete account”?", tr: "“Hesabı sil” düğmesine basayım mı?"), expects: .confirmation) }
            _ = try? await hands.act(.tap(button))
            var s = Step(text: tx("\(button.label) is open.", tr: "\(button.label) açıldı."), expects: .reply)
            s.done = [tx("Tapped “\(button.label)”.", tr: "“\(button.label)” düğmesine dokundum.")]
            if plan.hasPrefix("move-order:") { s.order = String(plan.dropFirst(11)); s.text = tx("It's open, the rest is on its way.", tr: "Açtım, gerisini yaptırıyorum.") }
            return s
        }
        func close() {}
    }

    static func run(_ args: [String]) async throws -> Int32 {
        if args.isEmpty || args.contains("--help") { Terminal.out(help); return 0 }
        let isReal = args.contains("--real"), o = try Options(args.filter { $0 != "--real" }, values: ["work", "act", "relay-folder"])
        guard let bun = Tools.find("bun", configured: nil) else { throw EraFailure("bun is missing") }
        signal(SIGPIPE, SIG_IGN)
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("era-screen-\(UUID().uuidString.prefix(8))"), home = EraHome(root: place.appendingPathComponent("home"))
        defer { try? FileManager.default.removeItem(at: place) }
        try home.prepare()

        let relay = Process(), out = Pipe(), secret = SecureChannel.newRootKey().base64url
        relay.executableURL = URL(fileURLWithPath: bun)
        relay.arguments = ["src/main.ts"]
        relay.currentDirectoryURL = o["relay-folder"].map { URL(fileURLWithPath: $0) } ?? URL(fileURLWithPath: #filePath).appendingPathComponent("../../../../relay").standardizedFileURL
        relay.environment = ["ERA_RELAY_SECRET": secret, "PORT": "0", "ERA_DATA_DIR": place.appendingPathComponent("relay").path, "PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory()]
        relay.standardOutput = out
        try relay.run()
        defer { relay.terminate(); relay.waitUntilExit() }
        var port: String?
        for try await l in out.fileHandleForReading.bytes.lines { if let r = l.range(of: "listening port=") { port = String(l[r.upperBound...]); break } }
        guard let port else { throw EraFailure("the relay did not start") }

        var (config, secrets) = try SettingsStore(home: home).load()
        config.relay = "http://127.0.0.1:\(port)"
        config.macName = "Test"
        secrets.relaySecret = secret
        try SettingsStore(home: home).save(config)
        try SettingsStore(home: home).save(secrets)
        let steps = Steps(o.words), time = Double(o["act"] ?? "") ?? 1, real = Dependencies.live
        var d = isReal ? real : Dependencies(makeConversation: { r, _, _, _ in Played(steps, r, time: time) }, assessRisk: real.assessRisk, needsAnswer: real.needsAnswer)
        d.liveStage = Stage()
        d.simulators = { [Simulator(udid: "TEST", name: "Test iPhone", isBooted: true)] }
        d.sessionName = { _, _ in "Test" }
        d.keepAwake = { _ in }
        let service = try Service(home: home, dependencies: d, log: EraLog(url: home.log, echo: true))
        await service.start()
        let file = place.appendingPathComponent("pair")
        try SafeFile.write(Data(try await service.pair().url.utf8), to: file)
        _ = try await service.updateSession(id: "s1", cwd: place.path, name: nil, enabled: true, online: true)
        _ = await service.nameLive(["TEST"], app: nil, isSure: true, session: "s1")
        tell("ready", ["pairFile": .string(file.path)])

        let (signals, yield) = AsyncStream.makeStream(of: Int32.self)
        let sources = [SIGTERM, SIGINT].map { s in
            signal(s, SIG_IGN)
            let d = DispatchSource.makeSignalSource(signal: s)
            d.setEventHandler { yield.yield(s) }
            d.resume()
            return d
        }
        let session = Task { try await playSession(service, place.path, seconds: Double(o["work"] ?? "") ?? 3) }
        for await _ in signals { break }
        sources.forEach { $0.cancel() }
        session.cancel()
        await service.stop()
        return 0
    }

    /// Reads and answers as Claude with the plugin does.
    private static func playSession(_ service: Service, _ cwd: String, seconds: Double) async throws {
        func does(_ phase: SessionActivity.Phase) async throws {
            try await service.updateActivity(try EraJSON.decode(ActivityInput.self, from: Data(#"{"sessionId":"s1","phase":"\#(phase.rawValue)"}"#.utf8)))
        }
        while !Task.isCancelled {
            let got = await service.inbox("s1", timeoutMs: 60_000)
            guard !got.isEmpty else { continue }
            for m in got { tell("session reads", ["text": .string(m.text)]) }
            try await does(.working)
            for m in got { await service.acknowledge(messageId: m.id, delivered: true) }
            try await Task.sleep(for: .seconds(seconds))
            let words = got.map { $0.text.components(separatedBy: " [")[0] }.joined(separator: " ")
            if words.contains("!") {
                try await does(.idle)
                try await Task.sleep(for: .seconds(1.5))
                _ = try await service.note(sessionId: "s1", cwd: cwd, text: tx("You've reached Claude's usage limit.", tr: "Claude'un kullanım sınırına ulaştın."))
                continue
            }
            if words.contains("?") {
                var i = RequestInput(sessionId: "s1", cwd: cwd, kind: .question)
                i.prompt = tx("How big should it be?", tr: "Ne kadar büyük olsun?")
                let id = try await service.createRequest(i, fromPlugin: true)
                let r = try await service.wait(id, timeoutMs: 300_000)
                tell("session is answered", ["status": .string(r.status), "text": .string(r.outcome?.text ?? "")])
                try await Task.sleep(for: .seconds(seconds))
            }
            _ = try await service.reply(sessionId: "s1", cwd: cwd, text: tx("I changed `Main.swift`. It runs in the simulator again.\n\nOne more detail.", tr: "`Ana.swift` içindeki işi bitirdim. Simülatörde yeniden açtım.\n\nBaşka bir ayrıntı."), isLast: true)
            try await does(.idle)
        }
    }
}
