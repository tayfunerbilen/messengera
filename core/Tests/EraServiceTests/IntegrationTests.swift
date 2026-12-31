import EraCore
import Foundation
import Testing
@testable import EraService

private final class Marker {}

/// The products folder holds the test bundle and the `era` program side by side.
private let era = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appendingPathComponent("era")
private let relayFolder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../relay").standardizedFileURL
private let bun = Tools.find("bun", configured: nil)
private let canRun = bun != nil && FileManager.default.fileExists(atPath: relayFolder.appendingPathComponent("src/main.ts").path)
    && FileManager.default.isExecutableFile(atPath: era.path)

/// A child process whose output lines are collected as they come.
private final class Child: @unchecked Sendable {
    let process = Process()
    /// `waitUntilExit` sometimes never returns on a busy thread pool.
    private let ended = DispatchSemaphore(value: 0)
    private let input = Pipe(), lock = NSLock()
    private var buffer = Data(), all: [String] = []
    var lines: [String] { lock.lock(); defer { lock.unlock() }; return all }

    init(_ program: String, _ args: [String], env: [String: String], cwd: URL? = nil) throws {
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = args
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory(), "ERA_LANGUAGE": Language.current.rawValue].merging(env) { $1 }
        process.currentDirectoryURL = cwd
        process.standardInput = input
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil } else { self?.add(d) }
        }
        process.terminationHandler = { [ended] _ in ended.signal() }
        try process.run()
    }
    func wait() { ended.wait(); ended.signal() }
    private func add(_ d: Data) {
        lock.lock(); defer { lock.unlock() }
        buffer.append(d)
        while let i = buffer.firstIndex(of: 10) {
            all.append(String(decoding: buffer[buffer.startIndex..<i], as: UTF8.self))
            buffer = Data(buffer[(i + 1)...])
        }
    }
    func write(_ s: String) { input.fileHandleForWriting.write(Data((s + "\n").utf8)) }
    func closeInput() { try? input.fileHandleForWriting.close() }
    func stop() { if process.isRunning { process.terminate() }; wait() }
    func kill() { Darwin.kill(process.processIdentifier, SIGKILL); wait() }

    var json: [JSONValue] { lines.compactMap { try? EraJSON.decode(JSONValue.self, from: Data($0.utf8)) } }
    /// Bodies of the messages of one type that the fake phone received.
    func messages(_ type: String) -> [JSONValue] {
        json.compactMap { $0["message"] }.filter { $0["type"]?.string == type }.compactMap { $0["body"] }
    }
}

private func soon<T>(_ what: String, seconds: Double = 20, _ check: () throws -> T?) async throws -> T {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if let v = try check() { return v }
        try await Task.sleep(for: .milliseconds(50))
    }
    throw EraFailure("timed out: \(what)")
}

/// The real relay, the real `era` program and the fake phone, in a folder of their own.
private final class World {
    let home: EraHome
    let root: URL
    private(set) var relay: Child
    private(set) var daemon: Child
    private(set) var phone: Child
    let port = Int.random(in: 20_000...50_000)
    private let env: [String: String]

    /// With `language` the phone says it, and nothing else does.
    init(model: String? = nil, language: Language? = nil) async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("era-it-\(UUID().uuidString.prefix(6))")
        home = EraHome(root: root.appendingPathComponent("home"))
        try home.prepare()
        env = ["ERA_HOME": home.root.path].merging(language == nil ? [:] : ["ERA_LANGUAGE": ""]) { $1 }
        let secret = SecureChannel.newRootKey().base64url
        relay = try Child(bun!, ["src/main.ts"], env: ["ERA_RELAY_SECRET": secret, "PORT": "\(port)", "ERA_DATA_DIR": root.appendingPathComponent("relay").path], cwd: relayFolder)
        let r = relay
        _ = try await soon("relay") { r.lines.contains { $0.contains("listening") } ? true : nil }

        let secretFile = root.appendingPathComponent("parola")
        try SafeFile.write(Data((secret + "\n").utf8), to: secretFile)
        let setup = try Child(era.path, ["setup", "--relay", "http://127.0.0.1:\(port)", "--relay-secret-file", secretFile.path, "--mac-name", "Test Mac"], env: ["ERA_HOME": home.root.path])
        setup.wait()
        #expect(setup.process.terminationStatus == 0, "\(setup.lines)")

        // A stand-in for claude: knows one session name and never logs in.
        let claude = root.appendingPathComponent("claude")
        try SafeFile.write(Data("#!/bin/sh\n[ \"$1\" = agents ] && echo '[{\"sessionId\":\"it-1\",\"name\":\"Entegrasyon oturumu\"}]' && exit 0\nexit 1\n".utf8), to: claude, mode: 0o755)
        var (config, _) = try SettingsStore(home: home).load()
        config.claudePath = claude.path
        config.modelPath = model
        try SettingsStore(home: home).save(config)

        daemon = try Child(era.path, ["daemon"], env: env)
        phone = try Child(era.path, ["dev-phone", "--home", root.appendingPathComponent("phone").path] + (language.map { ["--language", $0.rawValue] } ?? []), env: [:])
        try await waitForDaemon()
    }
    deinit { [phone, daemon, relay].forEach { $0.stop() }; try? FileManager.default.removeItem(at: root) }

    func waitForDaemon() async throws {
        let c = SocketClient(path: home.socket.path)
        _ = try await soon("daemon") { c.isRunning ? true : nil }
    }
    func restartDaemon() async throws {
        daemon.kill()
        daemon = try Child(era.path, ["daemon"], env: env)
        try await waitForDaemon()
    }
    func stopDaemon() { daemon.stop() }

    func start(_ args: [String], stdin: JSONValue? = nil) throws -> Child {
        let c = try Child(era.path, args, env: env, cwd: root)
        if let stdin { c.write(String(decoding: try EraJSON.encode(stdin), as: UTF8.self)) }
        c.closeInput()
        return c
    }
    func run(_ args: [String], stdin: JSONValue? = nil) async throws -> (code: Int32, lines: [String], json: JSONValue?) {
        let c = try start(args, stdin: stdin)
        _ = try await soon("era \(args.first ?? "")") { c.process.isRunning ? nil : true }
        try await Task.sleep(for: .milliseconds(50))
        return (c.process.terminationStatus, c.lines, c.json.last)
    }
    func plugin(_ name: String, _ input: [String: JSONValue]) async throws -> JSONValue {
        let r = try await run(["plugin", name], stdin: .object(input))
        guard r.code == 0, let j = r.json else { throw EraFailure("plugin \(name): \(r.code) \(r.lines)") }
        return j
    }
    func pair() async throws {
        let url = try await run(["pair", "--url"]).lines.last ?? ""
        phone.write(#"{"cmd":"pair","url":"\#(url)"}"#)
        let p = phone
        let snapshot = try await soon("snapshot") { p.messages("snapshot").last }
        #expect(snapshot["macName"] == .string("Test Mac"))
    }
}

@Suite(.serialized, .enabled(if: canRun, "needs bun, the relay and the era program")) struct IntegrationTests {
    @Test(.timeLimit(.minutes(2))) func fromRequestToAnswer() async throws {
        let w = try await World()
        #expect(try await w.run(["status"]).lines.contains { $0.contains("eşleşmemiş") })
        try await w.pair()
        let phone = w.phone

        // The plugin's life.
        #expect(try await w.plugin("session", ["sessionId": .string("it-1"), "cwd": .string("/tmp/proje"), "enabled": .bool(true), "online": .bool(true)])
            == .object(["enabled": .bool(true), "phonePaired": .bool(true), "language": .string("tr")]))
        let image = w.root.appendingPathComponent("ekran.png")
        let modules = try #require(QRCode.modules("deneme"))
        try #require(QRCode.png(modules)).write(to: image)
        let id = try #require(try await w.plugin("request", [
            "sessionId": .string("it-1"), "cwd": .string("/tmp/proje"), "kind": .string("call"), "summary": .string("Tasarımı bitirdim."),
            "prompt": .string("Tasarımı beğendin mi?"), "images": .array([.string(image.path)]), "somethingNew": .int(1),
        ])["requestId"]?.string)
        #expect(try await w.plugin("wait", ["requestId": .string(id), "timeoutMs": .int(50)]) == .object(["status": .string("waiting")]))
        let request = try await soon("request") { phone.messages("request").last { $0["id"]?.string == id } }
        #expect(request["sessionName"]?.string == "Entegrasyon oturumu")
        guard case .array(let files)? = request["attachments"], let blob = files.first?["id"]?.string else { throw EraFailure("no attachment") }
        phone.write(#"{"cmd":"download","attachmentId":"\#(blob)"}"#)
        let file = try await soon("download") { phone.json.last { $0["cmd"]?.string == "download" }?["file"]?.string }
        #expect(try Data(contentsOf: URL(fileURLWithPath: file)).starts(with: [0x89, 0x50, 0x4E, 0x47]))

        // It rings under the session's name, is answered, speaks, and a tap ends it.
        let ring = try await soon("ring") { phone.messages("callRing").last }
        #expect(ring["callerName"]?.string == "Entegrasyon oturumu" && ring["hasImages"] == .bool(true))
        phone.write(#"{"cmd":"answer"}"#)
        let first = try await soon("first sentence") { phone.messages("callSay").first }
        #expect(first["text"]?.string?.contains("Tasarımı beğendin mi?") == true)
        let waiting = try w.start(["plugin", "wait"], stdin: .object(["requestId": .string(id), "timeoutMs": .int(60_000)]))
        try await Task.sleep(for: .milliseconds(300))
        phone.write(#"{"cmd":"tap","requestId":"\#(id)","verdict":"instruct","text":"Düğmeyi büyüt"}"#)
        _ = try await soon("answer") { waiting.process.isRunning ? nil : true }
        try await Task.sleep(for: .milliseconds(50))
        #expect(waiting.json.last == .object(["status": .string("decided"),
                                              "outcome": .object(["verdict": .string("instruct"), "text": .string("Düğmeyi büyüt"), "spoken": .bool(false)])]))
        _ = try await soon("applied") { phone.messages("request").last { $0["id"]?.string == id && $0["status"]?.string == "applied" } }
        #expect(try await soon("receipt") { phone.messages("receipt").last }["result"]?.string == "accepted")
        #expect(try await soon("goodbye") { phone.messages("callSay").last { $0["expects"]?.string == "nothing" } }["text"]?.string?.contains("Notunu aldım") == true)
        phone.write(#"{"cmd":"hangup"}"#)

        // Chat in both directions.
        let inbox = try w.start(["plugin", "inbox"], stdin: .object(["sessionId": .string("it-1"), "timeoutMs": .int(20_000)]))
        phone.write(#"{"cmd":"chat","sessionId":"it-1","text":"Şimdi testleri çalıştır"}"#)
        _ = try await soon("inbox") { inbox.process.isRunning ? nil : true }
        try await Task.sleep(for: .milliseconds(50))
        guard case .array(let messages)? = inbox.json.last?["messages"], let m = messages.first, let mid = m["id"]?.string else { throw EraFailure("no message") }
        #expect(m["text"]?.string == "Şimdi testleri çalıştır")
        #expect(try await w.plugin("ack", ["messageId": .string(mid), "delivered": .bool(true)]) == .object([:]))
        _ = try await soon("delivered") { phone.messages("chat").last { $0["id"]?.string == mid && $0["delivery"]?.string == "delivered" } }
        #expect(try await w.run(["message", "Testler geçti"]).code == 0)
        _ = try await soon("message") { phone.messages("chat").last { $0["text"]?.string == "Testler geçti" } }

        // Claude's own answer, as long as calls are on.
        _ = try await w.plugin("message", ["sessionId": .string("it-1"), "cwd": .string("/tmp/proje"), "text": .string("Hepsi **hazır**.")])
        let reply = try await soon("reply") { phone.messages("chat").last { $0["text"]?.string == "Hepsi **hazır**." } }
        #expect(reply["author"]?.string == "agent" && reply["sessionId"]?.string == "it-1" && reply["requestId"] == nil)
        let off: JSONValue = .object(["sessionId": .string("kapali"), "cwd": .string("/tmp/proje"), "text": .string("Gizli")])
        #expect(try await w.run(["plugin", "message"], stdin: off).code == 1, "calls are off there")

        // Nothing private in the log.
        let log = try String(contentsOf: w.home.log, encoding: .utf8)
        for secret in ["Düğmeyi", "testleri", "Tasarımı"] { #expect(!log.contains(secret)) }
        #expect(try await w.run(["plugin", "wait"], stdin: .object(["requestId": .string("yok")])).code == 1)
        #expect(try await w.run(["plugin", "wait"], stdin: .string("x")).code == 1)
    }

    @Test(.timeLimit(.minutes(2))) func killedServiceRemembersAndWaitersReconnect() async throws {
        let w = try await World()
        try await w.pair()
        let phone = w.phone
        _ = try await w.plugin("session", ["sessionId": .string("it-2"), "cwd": .string("/tmp/baska"), "enabled": .bool(true), "online": .bool(true)])
        let id = try #require(try await w.plugin("request", [
            "sessionId": .string("it-2"), "cwd": .string("/tmp/baska"), "kind": .string("permission"), "toolName": .string("Bash"),
            "toolInput": .object(["command": .string("git push --force origin main")]),
        ])["requestId"]?.string)
        let shown = try await soon("request") { phone.messages("request").last { $0["id"]?.string == id } }
        #expect(shown["risk"]?.string == "high" && shown["detail"]?.string == "git push --force origin main" && shown["sessionName"]?.string == "baska")

        let waiting = try w.start(["plugin", "wait"], stdin: .object(["requestId": .string(id), "timeoutMs": .int(60_000)]))
        let inbox = try w.start(["plugin", "inbox"], stdin: .object(["sessionId": .string("it-2"), "timeoutMs": .int(60_000)]))
        try await Task.sleep(for: .milliseconds(300))
        try await w.restartDaemon()
        _ = try await soon("inbox ended") { inbox.process.isRunning ? nil : true }
        #expect(inbox.process.terminationStatus == 3, "a lost connection is not a refusal")
        #expect(waiting.process.isRunning)
        // A tap without Face ID is refused, one with it goes through.
        phone.write(#"{"cmd":"tap","requestId":"\#(id)","verdict":"allow"}"#)
        #expect(try await soon("refusal") { phone.messages("receipt").first }["result"]?.string == "rejected")
        phone.write(#"{"cmd":"tap","requestId":"\#(id)","verdict":"allow","biometric":true}"#)
        _ = try await soon("answer") { waiting.process.isRunning ? nil : true }
        try await Task.sleep(for: .milliseconds(50))
        #expect(waiting.json.last?["outcome"]?["verdict"]?.string == "allow", "\(waiting.lines)")

        // A second service refuses to start, and a stopped one is reported as such.
        #expect(try await w.run(["daemon"]).lines == ["Servis zaten çalışıyor."])
        w.stopDaemon()
        #expect(!FileManager.default.fileExists(atPath: w.home.socket.path))
        #expect(try await w.run(["plugin", "session"], stdin: .object(["sessionId": .string("x"), "cwd": .string("/")])).code == 3)
        #expect(try await w.run(["status"]).code == 3)
    }

    @Test(.timeLimit(.minutes(2)), .enabled(if: Tools.ffmpeg() != nil)) func filesFromTheSessionToThePhone() async throws {
        let w = try await World()
        try await w.pair()
        let phone = w.phone
        func make(_ name: String, seconds: Int) async throws {
            let made = await Tools.run(Tools.ffmpeg()!, ["-nostdin", "-v", "error", "-f", "lavfi", "-i", "testsrc2=s=640x360:r=30", "-f", "lavfi", "-i", "sine", "-t", "\(seconds)", "-c:v", "libvpx",
                                                         "-deadline", "realtime", "-cpu-used", "8", "-c:a", "libopus", w.root.appendingPathComponent(name).path], timeout: 60)
            #expect(made.status == 0)
        }
        func bytes(_ blob: String) async throws -> Data {
            phone.write(#"{"cmd":"download","id":"\#(blob)","attachmentId":"\#(blob)"}"#)
            let file = try await soon("download") { phone.json.last { $0["cmd"]?.string == "download" && $0["id"]?.string == blob }?["file"]?.string }
            return try Data(contentsOf: URL(fileURLWithPath: file))
        }
        let session: [String: JSONValue] = ["sessionId": .string("it-3"), "cwd": .string(w.root.path)]
        _ = try await w.plugin("session", session.merging(["enabled": .bool(true), "online": .bool(true)]) { $1 })
        try await make("ekran.webm", seconds: 2)
        try Data("not".utf8).write(to: w.root.appendingPathComponent("not.txt"))

        let sent = try await w.plugin("files", session.merging(["files": .array(["ekran.webm", "yok.pdf", "not.txt"].map { .string($0) }), "text": .string("Kayıt hazır."), "isHere": .bool(true)]) { $1 })
        #expect(sent["refused"] == .array([.object(["file": .string("yok.pdf"), "reason": .string("Dosya bulunamadı.")])]))
        guard case .array(let ids)? = sent["messageIds"], let id = ids.first?.string else { throw EraFailure("no message: \(sent)") }
        let chat = try await soon("chat") { phone.messages("chat").last { $0["id"]?.string == id } }
        guard case .array(let files)? = chat["attachments"], files.count == 2, let film = files[0]["id"]?.string, let poster = files[0]["poster"]?.string else { throw EraFailure("no files: \(chat)") }
        #expect(chat["text"]?.string == "Kayıt hazır." && files[0]["mime"]?.string == "video/mp4" && files[0]["name"]?.string == "ekran.mp4")
        #expect(try await bytes(film).dropFirst(4).starts(with: Data("ftyp".utf8)))
        #expect(try await bytes(poster).starts(with: [0xFF, 0xD8]))

        #expect(try await w.run(["message", "--file", "not.txt", "--image", "ekran.webm"]).code == 0)
        _ = try await soon("message") { phone.messages("chat").last { if case .array(let a)? = $0["attachments"] { a.count == 2 && $0["id"]?.string != id } else { false } } }
        #expect(try await w.run(["message", "--file", "yok.txt"]).lines == ["yok.txt: Dosya bulunamadı."])
        #expect(try await w.run(["plugin", "files"], stdin: .object(["sessionId": .string("kapali"), "cwd": .string("/"), "files": .array([.string("/x")])])).code == 1)


        // When the plugin stops waiting for a call, the phone hears nothing of it.
        try await make("uzun.webm", seconds: 60)
        let asked = phone.messages("request").count
        let call = try w.start(["plugin", "request"], stdin: .object(session.merging(["kind": .string("call"), "summary": .string("Video hazır."), "prompt": .string("Beğendin mi?"),
                                                                                     "images": .array([.string("uzun.webm")])]) { $1 }))
        func isConverting() async -> Bool {
            String(decoding: await Tools.run("/bin/ps", ["-axwwo", "args="], timeout: 5).out, as: UTF8.self).split(separator: "\n").contains { $0.contains(w.root.lastPathComponent) && $0.contains("uzun.webm") }
        }
        while call.process.isRunning, await !isConverting() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(call.process.isRunning, "\(call.lines)")
        call.kill()
        for _ in 0..<100 where await isConverting() { try await Task.sleep(for: .milliseconds(20)) }
        #expect(await !isConverting(), "ffmpeg is still at work")
        try await Task.sleep(for: .seconds(1))
        #expect(phone.messages("request").count == asked)

        // A restart ends the conversion as well, and the plugin learns that it has to ask again.
        let waiting = try w.start(["plugin", "files"], stdin: .object(session.merging(["files": .array([.string("uzun.webm")])]) { $1 }))
        while waiting.process.isRunning, await !isConverting() { try await Task.sleep(for: .milliseconds(5)) }
        w.stopDaemon()
        _ = try await soon("the end") { waiting.process.isRunning ? nil : true }
        #expect(waiting.process.terminationStatus == 3, "\(waiting.lines)")
        try await Task.sleep(for: .milliseconds(200))
        #expect(await !isConverting(), "ffmpeg is still at work")
    }

    @Test(.timeLimit(.minutes(2))) func callCommandAndPairingAgain() async throws {
        let w = try await World()
        try await w.pair()
        let phone = w.phone
        func tap(_ command: [String], _ body: String) async throws -> Child {
            let known = Set(phone.messages("request").compactMap { $0["id"]?.string })
            let c = try w.start(command)
            let id = try await soon("request") { phone.messages("request").last { !known.contains($0["id"]?.string ?? "") }?["id"]?.string }
            phone.write(#"{"cmd":"tap","requestId":"\#(id)",\#(body)}"#)
            _ = try await soon("exit") { c.process.isRunning ? nil : true }
            try await Task.sleep(for: .milliseconds(50))
            return c
        }
        let yes = try await tap(["call", "Rengi beğendin mi?", "--option", "Mavi", "--option", "Yeşil", "--json"], #""choiceId":"2""#)
        #expect(yes.process.terminationStatus == 0 && yes.json.last?["outcome"]?["choiceLabel"]?.string == "Yeşil")
        let no = try await tap(["call", "Devam edeyim mi?"], #""verdict":"deny""#)
        #expect(no.process.terminationStatus == 2 && no.lines == ["Reddedildi"])
        let other = try await tap(["call", "Devam edeyim mi?"], #""verdict":"instruct","text":"Önce test et""#)
        #expect(other.process.terminationStatus == 5 && other.lines == ["Yeni talimat: Önce test et"])
        #expect(try await w.run(["call", "Devam edeyim mi?", "--wait", "1"]).code == 4)
        _ = try await soon("withdrawn") { phone.messages("request").last { $0["status"]?.string == "cancelled" } }

        #expect(try await w.run(["pair"]).lines.first?.contains("--force") == true)
        let url = try await w.run(["pair", "--force", "--url"]).lines.last ?? ""
        #expect(url.hasPrefix("era://pair?d="))
        // The old phone is shut out.
        _ = try await soon("unauthorized") { phone.json.contains { $0["event"]?.string == "unauthorized" } ? true : nil }
        #expect(try await w.run(["status"]).lines.contains { $0.contains("eşleşmemiş") })
        #expect(!((try? String(contentsOf: w.home.log, encoding: .utf8)) ?? "").contains(url))
    }

    /// Messages sent while the outbox is still going out must not overtake older ones: the receiver would drop those as replays.
    @Test(.timeLimit(.minutes(1))) func nothingIsLostAcrossRelayRestarts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("era-order-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let secret = SecureChannel.newRootKey().base64url, port = Int.random(in: 20_000...50_000), url = "http://127.0.0.1:\(port)"
        func startRelay() async throws -> Child {
            let r = try Child(bun!, ["src/main.ts"], env: ["ERA_RELAY_SECRET": secret, "PORT": "\(port)", "ERA_DATA_DIR": root.appendingPathComponent("relay").path], cwd: relayFolder)
            _ = try await soon("relay") { r.lines.contains { $0.contains("listening") } ? true : nil }
            return r
        }
        var relay = try await startRelay()
        defer { relay.stop() }
        let room = try await RelayClient.createRoom(relay: url, secret: secret), key = SecureChannel.newRootKey().base64url
        let mac = try RelayClient(config: RelayConfig(relay: url, room: room.room, token: room.macToken, rootKey: key), role: .mac, stateURL: root.appendingPathComponent("mac.json"))
        let phoneConfig = try await RelayClient.claim(PairingCode(relay: url, room: room.room, code: room.code, key: key, macName: ""))
        let phone = try RelayClient(config: phoneConfig, role: .phone, stateURL: root.appendingPathComponent("phone.json"))
        let got = Shared<[String]>([])
        let reader = Task { for await e in phone.events { if case .message(.callAnswer(let r)) = e { got.value.append(r.callId) } } }
        defer { reader.cancel() }
        await phone.start()
        // Too large for the relay: refused at once, and it does not block the rest.
        await #expect(throws: RelayError.http(413)) { try await mac.send(.callAnswer(CallRef(callId: String(repeating: "x", count: 300_000)))) }
        for i in 0..<150 { try await mac.send(.callAnswer(CallRef(callId: "\(i)"))) }
        await mac.start()
        for i in 150..<400 {
            try await mac.send(.callAnswer(CallRef(callId: "\(i)")))
            if i == 250 { relay.kill(); relay = try await startRelay() }
            if i % 10 == 0 { try await Task.sleep(for: .milliseconds(2)) }
        }
        _ = try await soon("all messages", seconds: 30) { got.value.last == "399" ? true : nil }
        #expect(got.value == (0..<400).map(String.init))
        #expect(await mac.waitUntilSent(timeoutSeconds: 5))
        // Deleting the room shuts both out.
        try await RelayClient.deleteRoom(RelayConfig(relay: url, room: room.room, token: room.macToken, rootKey: key))
        await #expect(throws: RelayError.http(401)) { try await phone.download(UUID().uuidString.lowercased()) }
        await mac.stop(); await phone.stop()
    }

    /// A relay with a small queue, and both ends of one room.
    private struct Pair {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("era-pair-\(UUID().uuidString.prefix(6))")
        let relay: Child
        let macConfig, phoneConfig: RelayConfig

        init(queue: Int = 2000) async throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let secret = SecureChannel.newRootKey().base64url, port = Int.random(in: 20_000...50_000), url = "http://127.0.0.1:\(port)"
            let script = """
            import { startRelay } from "./src/relay";
            startRelay({ secret: process.env.SECRET, port: \(port), dataDir: process.env.DATA, limits: { queuedEnvelopes: \(queue) } });
            console.log("listening");
            """
            let r = try Child(bun!, ["-e", script], env: ["SECRET": secret, "DATA": root.appendingPathComponent("relay").path], cwd: relayFolder)
            relay = r
            _ = try await soon("relay") { r.lines.contains { $0.contains("listening") } ? true : nil }
            let room = try await RelayClient.createRoom(relay: url, secret: secret), key = SecureChannel.newRootKey().base64url
            macConfig = RelayConfig(relay: url, room: room.room, token: room.macToken, rootKey: key)
            phoneConfig = try await RelayClient.claim(PairingCode(relay: url, room: room.room, code: room.code, key: key, macName: ""))
        }
        var macFile: URL { root.appendingPathComponent("mac.json") }
        func mac() throws -> RelayClient { try RelayClient(config: macConfig, role: .mac, stateURL: macFile) }
        func phone() throws -> RelayClient { try RelayClient(config: phoneConfig, role: .phone, stateURL: root.appendingPathComponent("phone.json")) }
        func end() { relay.stop(); try? FileManager.default.removeItem(at: root) }
    }

    private func answers(of c: RelayClient, into got: Shared<[String]>) -> Task<Void, Never> {
        Task { for await e in c.events { if case .message(.callAnswer(let r)) = e { got.value.append(r.callId) } } }
    }

    @Test(.timeLimit(.minutes(1))) func aLostOrOldStateFileDoesNotSilenceTheOtherSide() async throws {
        let p = try await Pair()
        defer { p.end() }
        let phone = try p.phone(), got = Shared<[String]>([])
        let reader = answers(of: phone, into: got)
        defer { reader.cancel() }
        await phone.start()
        var expected: [String] = []
        func send(_ name: String) async throws {
            let mac = try p.mac()
            await mac.start()
            for i in 0..<5 { try await mac.send(.callAnswer(CallRef(callId: "\(name)\(i)"))); expected.append("\(name)\(i)") }
            #expect(await mac.waitUntilSent(timeoutSeconds: 10))
            await mac.stop()
        }
        try await send("a")
        let old = try Data(contentsOf: p.macFile)
        try await send("b")
        try old.write(to: p.macFile)
        try await send("c")
        try FileManager.default.removeItem(at: p.macFile)
        try await send("d")
        let all = expected
        _ = try await soon("all messages") { got.value.count >= all.count ? true : nil }
        #expect(got.value == all)
        await phone.stop()
    }

    @Test(.timeLimit(.minutes(1))) func theSenderLearnsWhatTheRelayDidWithEachMessage() async throws {
        let p = try await Pair()
        defer { p.end() }
        func told(_ c: RelayClient, _ all: Shared<[String]>) -> Task<Void, Never> {
            Task { for await e in c.events {
                if case .stored(let id) = e { all.value.append("stored \(id)") }
                if case .refused(let id, let why) = e { all.value.append("\(why) \(id)") }
            } }
        }
        let first = try p.mac(), before = Shared<[String]>([]), one = told(first, before)
        defer { one.cancel() }
        // Written without a connection, and then the program ends.
        let early = try await first.send(.callAnswer(CallRef(callId: "a")), id: "early")
        try await first.send(.callAnswer(CallRef(callId: "b")), ttl: 0.01, id: "late")
        await first.stop()
        try await Task.sleep(for: .milliseconds(50))
        #expect(early == "early" && before.value.isEmpty)
        let second = try p.mac(), after = Shared<[String]>([]), two = told(second, after)
        defer { two.cancel() }
        await second.start()
        _ = try await soon("stored") { after.value.contains("stored early") ? true : nil }
        let last = try await second.send(.callAnswer(CallRef(callId: "c")))
        _ = try await soon("stored") { after.value.contains("stored \(last)") ? true : nil }
        #expect(after.value == ["expired late", "stored early", "stored \(last)"])
        // The relay does not take this one, and what comes behind it still leaves.
        try await second.send(.callAnswer(CallRef(callId: "d")), id: "not an id!")
        try await second.send(.callAnswer(CallRef(callId: "e")), id: "good")
        _ = try await soon("refused") { after.value.contains("stored good") ? true : nil }
        #expect(after.value.contains("bad_request not an id!"))
        await second.stop()
    }

    /// The queue fills up while the phone is away and frees one place at a time when it returns.
    @Test(.timeLimit(.minutes(1))) func aFullQueueLosesNothing() async throws {
        let p = try await Pair(queue: 4)
        defer { p.end() }
        let mac = try p.mac(), phone = try p.phone(), got = Shared<[String]>([])
        await mac.start()
        for i in 0..<60 { try await mac.send(.callAnswer(CallRef(callId: "\(i)"))) }
        #expect(await !mac.waitUntilSent(timeoutSeconds: 1))
        let reader = answers(of: phone, into: got)
        defer { reader.cancel() }
        await phone.start()
        _ = try await soon("all messages", seconds: 40) { got.value.last == "59" ? true : nil }
        #expect(got.value == (0..<60).map(String.init))
        #expect(await mac.waitUntilSent(timeoutSeconds: 5))
        await mac.stop(); await phone.stop()
    }

    /// The whole way: activity, a message that is wanted now, and a Claude Code that ends without a goodbye.
    @Test(.timeLimit(.minutes(1))) func thePhoneKnowsWhatTheSessionDoesUntilItEnds() async throws {
        let w = try await World()
        try await w.pair()
        let phone = w.phone, stay = w.root.appendingPathComponent("era.sh")
        // The shell stands in for Claude Code: it starts `era` itself, as the plugin does.
        try SafeFile.write(Data("""
        tell() { echo "$2" | \(era.path) plugin $1; }
        tell session '{"sessionId":"it-4","cwd":"/tmp/x","enabled":true,"online":true}'
        tell activity '{"sessionId":"it-4","cwd":"/tmp/x","phase":"working","text":"Şu an: Testleri çalıştırıyor","tool":"Bash","since":1}'
        while true; do tell inbox '{"sessionId":"it-4","timeoutMs":20000}'; done
        """.utf8), to: stay)
        let claude = try Child("/bin/sh", [stay.path], env: ["ERA_HOME": w.home.root.path])
        defer { claude.stop() }
        let doing = try await soon("activity") { phone.messages("activity").last }
        #expect(doing["phase"]?.string == "working" && doing["text"]?.string == "Şu an: Testleri çalıştırıyor")

        phone.write(#"{"cmd":"chat","sessionId":"it-4","text":"Dur"}"#)
        let id = try await soon("message") { claude.json.compactMap { if case .array(let m)? = $0["messages"] { m.first?["id"]?.string } else { nil } }.last }
        phone.write(#"{"cmd":"urgent","sessionId":"it-4","messageId":"\#(id)"}"#)
        _ = try await soon("urgent") { claude.json.contains { $0["urgent"] == .array([.string(id)]) } ? true : nil }

        claude.kill()
        let gone = try await soon("absence", seconds: 13) { phone.messages("session").last { $0["absence"] != nil } }
        #expect(gone["absence"]?["reason"]?.string == "closed" && gone["isOnline"] == .bool(false))
        #expect(phone.messages("activity").last?["phase"]?.string == "idle")
    }

    /// With the real keychain, so only on request. It signs a copy; nothing is installed.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ERA_TEST_SIGNING"] != nil), .timeLimit(.minutes(1))) func aCopyIsSignedWithAStableIdentity() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home.root) }
        let agent = LaunchAgent(home: home), began = Date()
        #expect(Signing.signer(of: era) == nil)
        try await agent.copyBinary(from: era)
        #expect(Date().timeIntervalSince(began) < 30)
        let first = try #require(Signing.signer(of: home.binary))
        #expect(Signing.kinds.contains { first.hasPrefix($0) })
        func requirement() async -> String { String(decoding: await Tools.run("/usr/bin/codesign", ["-d", "-r-", home.binary.path], timeout: 10).out, as: UTF8.self) }
        let before = await requirement()
        #expect(before.contains("identifier \"com.tayfunerbilen.era\"") && !before.contains("cdhash"), "the same for every build")
        // An update keeps it.
        try await agent.copyBinary(from: era)
        #expect(Signing.signer(of: home.binary) == first)
        #expect(await requirement() == before)
        #expect(await Tools.run(home.binary.path, ["version"], timeout: 10).status == 0)
    }

    /// `era plugin wait` must not outlive Claude Code, or the service takes the session for a live one.
    @Test(.timeLimit(.minutes(1))) func waitingCommandsEndWithTheirParent() async throws {
        let w = try await World()
        try await w.pair()
        let id = try #require(try await w.plugin("request", ["sessionId": .string("it-3"), "cwd": .string("/tmp/x"), "kind": .string("call"), "prompt": .string("Devam?")])["requestId"]?.string)
        let pidFile = w.root.appendingPathComponent("pid")
        // The shell stands in for Claude Code.
        let shell = try Child("/bin/sh", ["-c", "echo '{\"requestId\":\"\(id)\"}' | \(era.path) plugin wait & echo $! > '\(pidFile.path)'; wait"], env: ["ERA_HOME": w.home.root.path])
        let pid = try await soon("pid") { (try? String(contentsOf: pidFile, encoding: .utf8)).flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) } }
        try await Task.sleep(for: .milliseconds(500))
        #expect(Darwin.kill(pid, 0) == 0)
        shell.kill()
        _ = try await soon("end of the orphan", seconds: 5) { Darwin.kill(pid, 0) == 0 ? nil : true }
    }

    /// Whatever this Mac speaks, the service, the plugin and the commands follow the phone.
    @Test(.timeLimit(.minutes(1))) func thePhoneChoosesTheLanguage() async throws {
        let other: Language = Language.best(of: Locale.preferredLanguages) == .en ? .tr : .en, words = [Language.en: "Service    running", .tr: "Servis     çalışıyor"]
        let w = try await World(language: other)
        #expect(try await w.run(["status"]).lines.first == words[other == .en ? .tr : .en])
        try await w.pair()
        #expect(try await w.plugin("session", ["sessionId": .string("s"), "cwd": .string("/tmp"), "enabled": .bool(true), "online": .bool(true)])["language"] == .string(other.rawValue))
        #expect(try await w.run(["status"]).lines.first == words[other])
        w.stopDaemon()
        #expect(try await w.run(["status"]).lines == [Language.$override.withValue(other) { tx("The Messengera service isn't running. Start it: era install", tr: "Messengera servisi çalışmıyor. Başlatmak için: era install") }])
        // As after an update: the service that is to write it down has not run yet.
        try FileManager.default.removeItem(at: w.home.languageFile)
        #expect(try await w.run(["status"]).lines == [Language.$override.withValue(other) { tx("The Messengera service isn't running. Start it: era install", tr: "Messengera servisi çalışmıyor. Başlatmak için: era install") }])
        try await w.restartDaemon()
        #expect(try String(contentsOf: w.home.languageFile, encoding: .utf8) == other.rawValue)
        _ = try await w.run(["unpair", "--force"])
        #expect(try await w.run(["status"]).lines.first == words[other == .en ? .tr : .en])
        #expect(!FileManager.default.fileExists(atPath: w.home.languageFile.path))
    }

    /// Question, answer and what counts as a yes stay in one language.
    @Test(.timeLimit(.minutes(1))) func aCallEndsInItsLanguage() async throws {
        let w = try await World(language: .tr)
        try await w.pair()
        let phone = w.phone, session: [String: JSONValue] = ["sessionId": .string("s"), "cwd": .string("/tmp"), "enabled": .bool(true), "online": .bool(true)]
        func language() async throws -> String? { try await w.plugin("session", session)["language"]?.string }
        #expect(try await language() == "tr")
        _ = try await w.plugin("request", ["sessionId": .string("s"), "cwd": .string("/tmp"), "kind": .string("call"), "summary": .string("Tasarım bitti."), "prompt": .string("Beğendin mi?")])
        _ = try await soon("ring") { phone.messages("callRing").last }
        phone.write(#"{"cmd":"answer"}"#)
        _ = try await soon("first sentence") { phone.messages("callSay").first }
        let known = phone.messages("snapshot").count
        phone.write(#"{"cmd":"hello","language":"en"}"#)
        _ = try await soon("snapshot") { phone.messages("snapshot").count > known ? true : nil }
        #expect(try await language() == "tr")
        phone.write(#"{"cmd":"hangup"}"#)
        let end = Date().addingTimeInterval(10)
        while try await language() != "en", Date() < end { try await Task.sleep(for: .milliseconds(100)) }
        #expect(try await language() == "en")
    }

    @Test(.timeLimit(.minutes(1))) func aPairingThatNobodyUsedCanBeWithdrawn() async throws {
        let w = try await World()
        #expect(try await w.run(["unpair"]).lines == ["Eşleşmiş telefon yok."])
        #expect(try await w.run(["pair", "--url"]).code == 0)
        let r = try await w.run(["unpair"])
        #expect(r.code == 0 && r.lines == ["Bekleyen eşleştirme iptal edildi."])
        // Ctrl+C while the code is on the screen.
        let c = try w.start(["pair"])
        _ = try await soon("code") { c.lines.contains { $0.contains("Bekleniyor") } ? true : nil }
        Darwin.kill(c.process.processIdentifier, SIGINT)
        c.wait()
        #expect(c.process.terminationStatus == 130)
        #expect(try await w.run(["unpair"]).lines == ["Eşleşmiş telefon yok."])
        #expect(try await w.plugin("session", ["sessionId": .string("s"), "cwd": .string("/tmp"), "enabled": .bool(true), "online": .bool(true)])["phonePaired"] == .bool(false))
        let refused = try await w.run(["plugin", "request"], stdin: .object(["sessionId": .string("s"), "cwd": .string("/tmp"), "kind": .string("call")]))
        #expect(refused.code == 1 && refused.lines.contains("Eşleşmiş telefon yok. Önce: era pair"))
    }

    @Test(.timeLimit(.minutes(1))) func aServiceThatCannotStartSaysWhyInTheLog() async throws {
        let home = try tempHome()
        try Data("{".utf8).write(to: home.config)
        let c = try Child(era.path, ["daemon"], env: ["ERA_HOME": home.root.path])
        c.wait()
        #expect(c.process.terminationStatus == 1)
        #expect(try String(contentsOf: home.log, encoding: .utf8).contains("config.json"))
    }

    /// Whisper for real, without Claude: a clear "evet" needs no interpreter. Set ERA_TEST_MODEL to the model file.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ERA_TEST_MODEL"] != nil && Tools.whisper() != nil), .timeLimit(.minutes(3)))
    func spokenAnswer() async throws {
        let w = try await World(model: ProcessInfo.processInfo.environment["ERA_TEST_MODEL"])
        try await w.pair()
        let phone = w.phone
        let call = try w.start(["call", "Değişiklikleri kaydedeyim mi?", "--risk", "medium"])
        _ = try await soon("ring") { phone.messages("callRing").last }
        phone.write(#"{"cmd":"answer"}"#)
        _ = try await soon("first sentence") { phone.messages("callSay").first }
        phone.write(#"{"cmd":"say","text":"Evet, onaylıyorum."}"#)
        let back = try await soon("read-back", seconds: 60) { phone.messages("callSay").last { $0["turn"] == .int(2) } }
        #expect(back["expects"]?.string == "confirmation", "\(back.pretty)")
        #expect(call.process.isRunning)
        phone.write(#"{"cmd":"say","text":"Evet, onaylıyorum."}"#)
        _ = try await soon("answer", seconds: 60) { call.process.isRunning ? nil : true }
        try await Task.sleep(for: .milliseconds(50))
        #expect(call.process.terminationStatus == 0, "\(call.lines) \(phone.messages("callSay").map(\.pretty))")
        #expect(try await soon("goodbye") { phone.messages("callSay").last }["expects"]?.string == "nothing")
    }
}
