import CryptoKit
import EraCore
import Foundation

/// `era dev-phone`: a phone without a phone, for end-to-end tests. Software keys, own state folder, never touches ~/.era.
actor DevPhone {
    static let help = """
    era dev-phone --home <folder> [--pair-file <file>] [--name <text>] [--bundle-id <id>]
                  [--voip-token <hex>] [--alert-token <hex>] [--environment sandbox|production] [--voice <id>] [--language en|tr]

    Test tool. Pairs from a file that holds an era://pair URL (or from the stdin command), connects,
    and prints everything it receives as JSON lines. Commands are JSON lines on stdin; "id" is echoed back.

      {"cmd":"pair","url":"era://pair?d=…"}
      {"cmd":"answer"}  {"cmd":"decline"}  {"cmd":"hangup"}  {"cmd":"end","reason":"unanswered"}
      {"cmd":"say","wav":"/path.wav"}      any format afconvert reads; "turn" overrides the current turn
      {"cmd":"say","text":"yes"}           spoken with a macOS voice of the language of this phone
      {"cmd":"talk","wav":"/path.wav"}     the same in real time, piece by piece, as the app does; waits for the end of the last text ("over":true: speaks
                                           into it) and for the first sound of the answer. "live":false sends the recording as a whole
      {"cmd":"listen"}                     waits until the last text would have been heard and counts the gaps in its sound
      {"cmd":"await","turn":3,"seconds":20}   waits for a text of the Mac: this turn, or the next one
      {"cmd":"tap","requestId":"…","verdict":"allow","choiceId":"…","answers":{"q":["a"]},"text":"…","biometric":true}
                                           without requestId: the newest open request; "actionHash" and "decisionId" override
      {"cmd":"chat","sessionId":"…","text":"…","requestId":"…","quote":"<message id>","quoteText":"…","image":"/path.png"}
      {"cmd":"start","name":"<new project>","text":"…","messageId":"<data folder of the copy of Claude>","verdict":"ask|auto|bypass","model":"best","effort":"low","ultracode":true}   {"cmd":"openOnMac","sessionId":"…"}
      {"cmd":"tune","sessionId":"…","model":"opus","effort":"high","ultracode":false}   {"cmd":"models"}   {"cmd":"usage"}
      {"cmd":"voice","sessionId":"…","wav":"/path.wav"}   or "text": a voice message
      {"cmd":"call","sessionId":"…","requestId":"…"}      the user calls; without requestId just to talk
      {"cmd":"settings","sessionId":"…","name":"…","pinned":true}
      {"cmd":"download","attachmentId":"…"}   decrypts into <home>/files; takes the "poster" of a video too
      {"cmd":"hello","language":"en","name":"Ada","manner":"formal","live":true}  {"cmd":"show","live":true}  {"cmd":"sync"}  {"cmd":"disconnect"}  {"cmd":"connect"}  {"cmd":"sleep","seconds":1}  {"cmd":"quit"}

    The end of stdin does not end the program; send quit or a signal.
    """

    private struct Saved: Codable {
        var relay: RelayConfig?
        var tapKey: Data
        var biometricKey: Data
        var hello: PhoneHello
    }
    private struct Command: Decodable {
        var cmd: String
        var id: JSONValue?
        var url, reason, wav, text, requestId, verdict, choiceId, sessionId, attachmentId, actionHash, decisionId, callId, messageId, quote, quoteText, image, name, model, effort: String?
        var pinned, over, live, ultracode: Bool?
        var answers: [String: [String]]?
        var biometric: Bool?
        var language: Language?
        var manner: Manner.Style?
        var turn: Int?
        var seconds: Double?
    }

    private let folder: URL
    private var saved: Saved
    private(set) var client: RelayClient?
    private var listener: Task<Void, Never>?
    private var requests: [String: EraRequest] = [:]
    private(set) var callId: String?
    private var turn = 0
    // For `talk`.
    private(set) var lastSay: CallSay?
    private(set) var saidAt = Date()
    private(set) var playout: DevPlayout?
    var hints: [CallHint] = []
    var take = 0, takeTurn = 0
    var answered: (wait: Int, silence: Int)?
    /// The live picture: takes and confirms what comes, and counts it.
    private var watching: Task<Void, Never>?

    static func run(_ args: [String]) async throws -> Int32 {
        if args.isEmpty || args.contains("--help") { Terminal.out(help); return 0 }
        let o = try Options(args, values: ["home", "pair-file", "name", "bundle-id", "voip-token", "language", "alert-token", "environment", "voice"])
        guard let home = o["home"] else { throw EraFailure("--home is required") }
        let phone = try DevPhone(folder: URL(fileURLWithPath: (home as NSString).expandingTildeInPath), options: o)
        let (lines, yield) = AsyncStream.makeStream(of: String.self)
        Thread.detachNewThread { while let l = readLine() { yield.yield(l) } }
        for s in [SIGTERM, SIGINT] { signal(s) { _ in _exit(0) } }
        if let f = o["pair-file"] {
            try await phone.pair(String(contentsOfFile: f, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        await phone.connect()
        for await line in lines where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            if await phone.execute(line) { break }
        }
        await phone.disconnect()
        return 0
    }

    init(folder: URL, options o: Options) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("files"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let old = try? EraJSON.decode(Saved.self, from: Data(contentsOf: folder.appendingPathComponent("phone.json"))) { saved = old }
        else {
            let tap = P256.Signing.PrivateKey(), bio = P256.Signing.PrivateKey()
            saved = Saved(relay: nil, tapKey: tap.rawRepresentation, biometricKey: bio.rawRepresentation,
                          hello: PhoneHello(deviceName: "Test iPhone", appVersion: "dev", bundleId: "com.example.messengera", voipToken: nil,
                                            alertToken: nil, pushEnvironment: .sandbox, tapKey: tap.publicKey.x963Representation.base64EncodedString(),
                                            biometricKey: bio.publicKey.x963Representation.base64EncodedString()))
        }
        if let v = o["name"] { saved.hello.deviceName = v }
        if let v = o["bundle-id"] { saved.hello.bundleId = v }
        if let v = o["language"] { saved.hello.language = Language(rawValue: v) }
        if let v = o["voip-token"] { saved.hello.voipToken = v }
        if let v = o["alert-token"] { saved.hello.alertToken = v }
        if let v = o["voice"] { saved.hello.voice = v }
        if let v = o["environment"] {
            guard let e = PhoneHello.PushEnvironment(rawValue: v) else { throw EraFailure("--environment must be sandbox or production") }
            saved.hello.pushEnvironment = e
        }
        try SafeFile.write(EraJSON.encode(saved), to: folder.appendingPathComponent("phone.json"))
    }

    private func save() throws { try SafeFile.write(EraJSON.encode(saved), to: folder.appendingPathComponent("phone.json")) }

    private func emit(_ event: String, _ fields: [String: JSONValue] = [:]) {
        let o = JSONValue.object(fields.merging(["event": .string(event)]) { $1 })
        Terminal.out(String(decoding: (try? EraJSON.encode(o)) ?? Data(), as: UTF8.self))
    }

    // MARK: Connection

    private func pair(_ text: String) async throws {
        guard let url = URL(string: text) else { throw EraFailure("not a pairing URL") }
        let code = try PairingCode(url: url)
        let config = try await RelayClient.claim(code)
        await disconnect()
        saved.relay = config
        try save()
        requests = [:]
        emit("paired", ["room": .string(config.room), "macName": .string(code.macName)])
    }

    private func connect() async {
        guard client == nil, let config = saved.relay else { return }
        guard let c = try? RelayClient(config: config, role: .phone, stateURL: folder.appendingPathComponent("relay-\(config.room).json")) else { return }
        client = c
        listener = Task { for await e in c.events { await self.receive(e) } }
        await c.start()
    }

    private func disconnect() async {
        // Lets the last message leave.
        _ = await client?.waitUntilSent(timeoutSeconds: 1)
        await client?.stop()
        client = nil
        listener?.cancel(); listener = nil
    }

    private func receive(_ e: RelayEvent) async {
        switch e {
        case .connected:
            emit("connected")
            _ = try? await client?.send(.hello(saved.hello))
        case .disconnected: emit("disconnected")
        case .unauthorized: emit("unauthorized")
        case .peer(let online): emit("peer", ["online": .bool(online)])
        case .stored(let id): emit("stored", ["envelopeId": .string(id)])
        case .refused(let id, let reason): emit("refused", ["envelopeId": .string(id), "reason": .string(reason)])
        case .message(let m):
            switch m {
            case .snapshot(let s): requests = Dictionary(s.requests.map { ($0.id, $0) }) { $1 }
            case .request(let r): requests[r.id] = r
            case .callRing(let r): callId = r.callId; turn = 0; lastSay = nil; playout = nil
            case .callSay(let s):
                callId = s.callId; turn = s.turn
                lastSay = s; saidAt = Date()
                if s.resumes != true {
                    playout = DevPlayout(turn: s.turn)
                    if s.voice == nil { playout?.readAloud(s.text, Date()) }
                }
            case .callSpeech(let s): if s.turn == playout?.turn { playout?.add(s.audio, isLast: s.isLast, Date()) }
            case .callHint(let h): if h.turn == takeTurn, h.take == take { hints.append(h) }
            case .callEnd(let end): if end.callId == callId { callId = nil; watching?.cancel() }
            case .callLive(let l): watch(l)
            default: break
            }
            emit("message", ["message": (try? JSONValue(encoding: m)) ?? .null])
        }
    }

    private func watch(_ l: CallLive) {
        watching?.cancel()
        guard l.state == .on, let stream = l.stream, let relay = saved.relay, let socket = try? LiveSocket(LiveSocket.Address(relay, stream: stream), role: .phone) else { return }
        let began = Date()
        watching = Task {
            var frames = 0, bytes = 0, first: Int?
            await withTaskCancellationHandler {
                await socket.start()
                for await e in socket.events {
                    guard case .packet(.video(let units, _, _), let number) = e else { continue }
                    if first == nil { first = Int(Date().timeIntervalSince(began) * 1000); emit("live", ["firstMs": .int(Int64(first!))]) }
                    frames += 1; bytes += units.count
                    await socket.send(.seen(number, isBroken: false))
                }
            } onCancel: { Task { await socket.stop() } }
            emit("live", ["frames": .int(Int64(frames)), "bytes": .int(Int64(bytes)), "seconds": .int(Int64(Date().timeIntervalSince(began)))])
        }
    }

    // MARK: Commands

    /// True ends the program.
    private func execute(_ line: String) async -> Bool {
        var id: JSONValue?
        do {
            let c = try EraJSON.decode(Command.self, from: Data(line.utf8))
            id = c.id
            if c.cmd == "quit" { return true }
            var fields = try await perform(c)
            fields["cmd"] = .string(c.cmd)
            if let id { fields["id"] = id }
            emit("done", fields)
        } catch {
            emit("error", ["message": .string("\(error)"), "id": id ?? .null])
        }
        return false
    }

    func send(_ m: Message) async throws {
        guard let client else { throw EraFailure("not paired or not connected") }
        try await client.send(m)
    }

    private func currentCall(_ c: Command) throws -> String {
        guard let id = c.callId ?? callId else { throw EraFailure("no call") }
        return id
    }

    private func perform(_ c: Command) async throws -> [String: JSONValue] {
        switch c.cmd {
        case "pair":
            guard let url = c.url else { throw EraFailure("url is missing") }
            try await pair(url)
            await connect()
        case "answer":
            try await send(.callAnswer(CallRef(callId: currentCall(c))))
        case "decline", "hangup", "end":
            let reason = c.cmd == "decline" ? CallEnd.Reason.declined : c.cmd == "hangup" ? .hungUp : c.reason.flatMap(CallEnd.Reason.init)
            guard let reason else { throw EraFailure("unknown reason") }
            try await send(.callEnd(CallEnd(callId: currentCall(c), reason: reason)))
            callId = nil
            watching?.cancel()
        case "say":
            guard let client else { throw EraFailure("not paired or not connected") }
            let call = try currentCall(c), turn = c.turn ?? turn
            let audio = try await recording(c)
            let blob = try await client.upload(audio)
            try await send(.callUtterance(CallUtterance(callId: call, turn: turn, audioBlobId: blob, durationMs: audio.count / 32)))
            return ["turn": .int(Int64(turn)), "audioBlobId": .string(blob)]
        case "talk": return try await talk(recording(c), over: c.over ?? false, live: c.live ?? true)
        case "listen": return try await listenToTheEnd()
        case "tap":
            return try await tap(c)
        case "await":
            let wanted = c.turn ?? turn + 1, limit = Date() + (c.seconds ?? 30)
            while turn < wanted {
                guard Date() < limit else { throw EraFailure("turn \(wanted) did not come") }
                try await Task.sleep(for: .milliseconds(20))
            }
            return ["turn": .int(Int64(turn)), "text": .string(lastSay?.text ?? "")]
        case "chat":
            guard let s = c.sessionId, let t = c.text else { throw EraFailure("sessionId and text are required") }
            var m = ChatMessage(sessionId: s, author: .user, text: t, requestId: c.requestId, delivery: .sending)
            if let q = c.quote { m.quote = Quote(messageId: q, author: .agent, text: c.quoteText ?? "") }
            if let i = c.image, let client {
                let d = try Data(contentsOf: URL(fileURLWithPath: i))
                m.attachments = [Attachment(id: try await client.upload(d), number: 1, name: "foto.jpg", mime: "image/jpeg", size: d.count)]
            }
            try await send(.chat(m))
            return ["messageId": .string(m.id)]
        case "start":
            // "name" is the new project, "messageId" the copy of Claude.
            let r = StartRequest(projectId: nil, projectName: c.name, appId: c.messageId, text: c.text ?? "", permissions: c.verdict.flatMap(PermissionMode.init),
                                 tuning: c.model == nil && c.effort == nil && c.ultracode == nil ? nil : Tuning(model: c.model, effort: c.effort, ultracode: c.ultracode))
            try await send(.startQuery)
            try await send(.start(r))
            return ["sessionId": .string(r.id)]
        case "permissions":
            guard let s = c.sessionId, let mode = c.verdict.flatMap(PermissionMode.init) else { throw EraFailure("sessionId and verdict (ask, auto, bypass) are required") }
            try await send(.setPermissions(PermissionChange(sessionId: s, permissions: mode)))
            return [:]
        case "step":
            guard let s = c.sessionId, let t = c.messageId else { throw EraFailure("sessionId and messageId (the tool use) are required") }
            try await send(.stepQuery(StepQuery(sessionId: s, toolUse: t)))
            return [:]
        case "git":
            guard let s = c.sessionId else { throw EraFailure("sessionId is required") }
            try await send(.gitQuery(GitQuery(sessionId: s, path: c.name)))
            return [:]
        case "files":
            // "name" is a path, or nothing for all of them.
            guard let s = c.sessionId else { throw EraFailure("sessionId is required") }
            try await send(.fileQuery(FileQuery(sessionId: s, path: c.name)))
            return [:]
        case "usage":
            try await send(.usageQuery)
            return [:]
        case "models":
            try await send(.modelQuery)
            return [:]
        case "tune":
            guard let s = c.sessionId else { throw EraFailure("sessionId is required") }
            try await send(.setTuning(TuningChange(sessionId: s, tuning: Tuning(model: c.model, effort: c.effort, ultracode: c.ultracode))))
            return [:]
        case "openOnMac":
            guard let s = c.sessionId else { throw EraFailure("sessionId is required") }
            try await send(.openOnMac(SessionRef(sessionId: s)))
            return [:]
        case "voice":
            guard let client, let s = c.sessionId else { throw EraFailure("sessionId is required") }
            let wav = try await recording(c), base = folder.appendingPathComponent("files/voice-\(UUID().uuidString)")
            let raw = base.appendingPathExtension("wav"), m4a = base.appendingPathExtension("m4a")
            defer { try? FileManager.default.removeItem(at: raw); try? FileManager.default.removeItem(at: m4a) }
            try wav.write(to: raw)
            guard await Tools.run("/usr/bin/afconvert", ["-f", "m4af", "-d", "aac", raw.path, m4a.path], timeout: 30).status == 0 else { throw EraFailure("afconvert failed") }
            let d = try Data(contentsOf: m4a)
            var m = ChatMessage(sessionId: s, author: .user, text: "", delivery: .sending)
            m.attachments = [Attachment(id: try await client.upload(d), number: 1, name: "ses.m4a", mime: VoiceNote.mime, size: d.count)]
            m.voice = VoiceNote(durationMs: wav.count / 32, levels: [])
            try await send(.chat(m))
            return ["messageId": .string(m.id)]
        case "call":
            guard let s = c.sessionId else { throw EraFailure("sessionId is required") }
            let id = UUID().uuidString.lowercased()
            callId = id; turn = 0; lastSay = nil; playout = nil
            try await send(.callRequest(CallRequest(callId: id, sessionId: s, requestId: c.requestId)))
            return ["callId": .string(id)]
        case "settings":
            guard let s = c.sessionId else { throw EraFailure("sessionId is required") }
            try await send(.chatChange(ChatChange(sessionId: s, settings: ChatSettings(name: c.name, isPinned: c.pinned ?? false, changedAt: .now))))
        case "download":
            guard let client, let id = c.attachmentId else { throw EraFailure("attachmentId is missing") }
            let file = folder.appendingPathComponent("files/\((id as NSString).lastPathComponent)")
            let data = try await client.download(id)
            try data.write(to: file)
            return ["file": .string(file.path), "size": .int(Int64(data.count))]
        case "hello":
            if let l = c.language { saved.hello.language = l }
            if let l = c.live { saved.hello.showsLive = l }
            if c.name != nil || c.manner != nil { saved.hello.manner = Manner(name: c.name, style: c.manner ?? .warm) }
            try await send(.hello(saved.hello))
        case "show": try await send(.callShow(CallShow(callId: currentCall(c), isWanted: c.live ?? true)))
        case "sync": try await send(.syncRequest)
        case "urgent":
            guard let s = c.sessionId, let m = c.messageId else { throw EraFailure("sessionId and messageId are required") }
            try await send(.chatUrgent(ChatUrgent(sessionId: s, messageId: m)))
        case "connect": await connect()
        case "disconnect": await disconnect(); emit("disconnected")
        case "sleep": try await Task.sleep(for: .seconds(c.seconds ?? 1))
        default: throw EraFailure("unknown command \(c.cmd)")
        }
        return [:]
    }

    private func tap(_ c: Command) async throws -> [String: JSONValue] {
        let newest = requests.values.filter { $0.status.isOpen }.max { $0.createdAt < $1.createdAt }?.id
        guard let id = c.requestId ?? newest else { throw EraFailure("no open request") }
        guard let hash = c.actionHash ?? requests[id]?.actionHash else { throw EraFailure("unknown request \(id)") }
        let isAnswer = c.choiceId != nil || c.answers != nil
        guard let verdict = Decision.Verdict(rawValue: c.verdict ?? (isAnswer ? "answer" : "allow")) else { throw EraFailure("unknown verdict") }
        let bio = c.biometric ?? false
        var d = Decision(id: c.decisionId ?? UUID().uuidString.lowercased(), requestId: id, actionHash: hash, verdict: verdict, choiceId: c.choiceId,
                         answers: c.answers ?? [:], text: c.text, channel: bio ? .biometric : .tap)
        let key = try P256.Signing.PrivateKey(rawRepresentation: bio ? saved.biometricKey : saved.tapKey)
        d.signature = try key.signature(for: d.signingPayload).derRepresentation.base64EncodedString()
        try await send(.decision(d))
        return ["decisionId": .string(d.id), "requestId": .string(id)]
    }

    /// 16 kHz mono 16-bit WAV, from a file or from the system voice.
    private func recording(_ c: Command) async throws -> Data {
        let base = folder.appendingPathComponent("files/say-\(UUID().uuidString)")
        let spoken = base.appendingPathExtension("aiff"), wav = base.appendingPathExtension("wav")
        defer { try? FileManager.default.removeItem(at: spoken); try? FileManager.default.removeItem(at: wav) }
        var source = c.wav.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        if source == nil, let t = c.text {
            guard await Tools.run("/usr/bin/say", ["-v", saved.hello.language == .en ? "Samantha" : "Yelda", "-o", spoken.path, "--", t], timeout: 30).status == 0 else { throw EraFailure("say failed") }
            source = spoken
        }
        guard let source else { throw EraFailure("wav or text is required") }
        guard await Tools.run("/usr/bin/afconvert", ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", source.path, wav.path], timeout: 30).status == 0 else {
            throw EraFailure("cannot read \(source.path)")
        }
        return try Data(contentsOf: wav)
    }
}
