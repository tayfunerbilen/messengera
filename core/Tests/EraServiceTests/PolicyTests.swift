import CoreGraphics
import CoreImage
import CryptoKit
import EraCore
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import EraService

@Suite struct RingPolicyTests {
    let p = RingPolicy()

    @Test func graceDependsOnTheKind() {
        #expect(p.firstRing(kind: .call, createdAt: 1000, asksSomething: true) == 6000)
        #expect(p.firstRing(kind: .permission, createdAt: 1000, asksSomething: true) == 16_000)
        #expect(p.firstRing(kind: .stopped, createdAt: 1000, asksSomething: true) == 16_000)
        #expect(p.firstRing(kind: .stopped, createdAt: 1000, asksSomething: false) == nil)
    }
    @Test func twoRetriesThenChatOnly() {
        #expect(p.afterMissed(attempts: 1, now: 0) == 120_000)
        #expect(p.afterMissed(attempts: 2, now: 0) == 600_000)
        #expect(p.afterMissed(attempts: 3, now: 0) == nil)
    }
    @Test func queueIsByRiskThenAge() {
        let c = [("new high", Risk.high, 30), ("old low", .low, 10), ("old high", .high, 20), ("later high", .high, 5)]
            .map { RingPolicy.Candidate(id: $0.0, risk: $0.1, createdAt: Millis($0.2), ringAt: $0.0 == "later high" ? 500 : 0) }
        #expect(p.next(c, now: 100)?.id == "old high")
        #expect(p.next(c, now: 500)?.id == "later high")
        #expect(p.next([], now: 100) == nil)
    }
}

@Suite struct DecisionCheckTests {
    let phone = Phone()
    func request(_ kind: RequestKind = .call, risk: Risk = .low, status: RequestStatus = .open, choices: [Choice] = [], questions: [Question] = []) -> EraRequest {
        EraRequest(sessionId: "s", sessionName: "n", kind: kind, status: status, risk: risk, title: "t", summary: "s", prompt: "p", choices: choices,
                   questions: questions, createdAt: 0, expiresAt: 1000)
    }
    func check(_ d: Decision, _ r: EraRequest?, now: Millis = 10) -> DecisionCheck.Verdict {
        DecisionCheck.check(d, for: r, tapKey: phone.hello.tapKey, biometricKey: phone.hello.biometricKey, now: now)
    }
    func result(_ v: DecisionCheck.Verdict) -> DecisionReceipt.Result { if case .refused(let r, _) = v { r } else { .accepted } }

    @Test func acceptsAProperTap() {
        let r = request()
        #expect(check(phone.decide(r, .allow), r) == .accepted(Outcome(verdict: .allow, spoken: false)))
    }
    /// "Evet" to "Hangisini sileyim?" says nothing.
    @Test func aRequestWithChoicesNeedsOne() {
        let r = request(choices: [Choice(id: "a", label: "Sil"), Choice(id: "b", label: "Kalsın")])
        #expect(result(check(phone.decide(r, .allow), r)) == .rejected)
        #expect(result(check(phone.decide(r, .answer, choice: "b"), r)) == .accepted)
    }
    @Test func highRiskApprovalNeedsBiometricKey() {
        let r = request(risk: .high)
        #expect(result(check(phone.decide(r, .allow), r)) == .rejected)
        #expect(result(check(phone.decide(r, .answer, text: "evet"), r)) == .rejected)
        #expect(result(check(phone.decide(r, .allow, channel: .biometric), r)) == .accepted)
        #expect(result(check(phone.decide(r, .deny), r)) == .accepted)
        #expect(result(check(phone.decide(r, .instruct, text: "önce yedekle"), r)) == .accepted)
        // The tap key must not pass as the biometric one.
        var forged = phone.decide(r, .allow)
        forged.channel = .biometric
        forged.signature = try! phone.tap.signature(for: forged.signingPayload).derRepresentation.base64EncodedString()
        #expect(result(check(forged, r)) == .rejected)
    }
    @Test func refusesWrongHashOtherKeyChangedRequestAndUnknownRequest() {
        let r = request()
        #expect(result(check(phone.decide(r, .allow) { $0.actionHash = "x" }, r)) == .rejected)
        #expect(result(check(Phone().decide(r, .allow), r)) == .rejected)
        var changed = r
        changed.detail = "rm -rf ~"
        #expect(result(check(phone.decide(r, .allow), changed)) == .rejected)
        #expect(result(check(phone.decide(r, .allow), nil)) == .rejected)
        var t = phone.decide(r, .deny)
        t.verdict = .allow
        #expect(result(check(t, r)) == .rejected)
    }
    @Test func refusesClosedAndExpired() {
        let d = request(status: .decided)
        #expect(result(check(phone.decide(d, .allow), d)) == .alreadyDecided)
        let e = request(status: .expired)
        #expect(result(check(phone.decide(e, .allow), e)) == .expired)
        let r = request()
        #expect(result(check(phone.decide(r, .allow), r, now: 1000)) == .expired)
    }
    @Test func answersMustFitTheRequest() {
        let r = request(choices: [Choice(id: "a", label: "Mavi")])
        #expect(check(phone.decide(r, .answer, choice: "a"), r) == .accepted(Outcome(verdict: .answer, choiceId: "a", choiceLabel: "Mavi", spoken: false)))
        #expect(result(check(phone.decide(r, .answer, choice: "z"), r)) == .rejected)
        #expect(result(check(phone.decide(r, .answer), r)) == .rejected)
        #expect(result(check(phone.decide(r, .instruct, text: "  "), r)) == .rejected)
        let q = request(.question, questions: [Question(id: "Renk?", choices: [Choice(id: "1", label: "Mavi")]), Question(id: "Boy?", choices: [], allowsMultiple: true)])
        #expect(result(check(phone.decide(q, .allow), q)) == .rejected)
        #expect(result(check(phone.decide(q, .answer, answers: ["Renk?": ["Mavi"]]), q)) == .rejected)
        #expect(result(check(phone.decide(q, .answer, answers: ["Renk?": ["Mavi", "Kırmızı"], "Boy?": ["S"]]), q)) == .rejected)
        #expect(result(check(phone.decide(q, .answer, answers: ["Renk?": ["Mavi"], "Boy?": ["S", "M"]]), q)) == .accepted)
        #expect(result(check(phone.decide(q, .answer, answers: ["Renk?": ["Mavi"], "Boy?": ["S"], "Başka?": ["x"]]), q)) == .rejected)
    }
}

@Suite struct TextTests {
    @Test(arguments: [
        ("curl -H 'Authorization: Bearer abcdef123456' https://x.dev", "abcdef123456"),
        ("export API_KEY=s3cr3tvalue && npm run", "s3cr3tvalue"),
        ("mysql --password hunter2 db", "hunter2"),
        ("psql postgres://era:gizli99@db/era", "gizli99"),
        ("git push https://ghp_abcdefghijklmnop1234@github.com/a/b", "ghp_abcdefghijklmnop1234"),
        ("echo sk-ant-api03-AbCdEf0123456789xyz", "AbCdEf0123456789xyz"),
        ("aws AKIAIOSFODNN7EXAMPLE", "AKIAIOSFODNN7EXAMPLE"),
        ("{\"client_secret\": \"deneme-gizli\"}", "deneme-gizli"),
        ("curl -u admin:sifrem123 https://x", "sifrem123"),
        ("tool x-api-key hunter2 db", "hunter2"),
        ("MY_TOKEN_FOR_TESTS: hunter2", "hunter2"),
        ("PAROLA='uzun parola' ./run", "uzun parola"),
        ("-----BEGIN PRIVATE KEY-----\nMIGHabc\n-----END PRIVATE KEY-----", "MIGHabc"),
    ]) func hidesSecrets(text: String, secret: String) {
        let r = Redactor.redact(text)
        #expect(!r.contains(secret), "\(r)")
        #expect(r.contains(Redactor.mask))
    }
    @Test(arguments: ["git push --force origin main", "rm -rf build/", "Formu Ahmet Bey'e göndereyim mi?", "npm run deploy -- --env production", "https://era.ornek.com:8443/a?b=c"])
    func leavesOrdinaryTextAlone(text: String) { #expect(Redactor.redact(text) == text) }

    /// Notification text and log lines pass through here on the service's own thread.
    @Test(arguments: ["a", "Ab3x9", "token", "token-", "-", "eyJ-", "a: "]) func longTextIsRedactedQuickly(part: String) {
        let text = String(String(repeating: part, count: 30_000 / part.count + 1).prefix(30_000))
        #expect(ContinuousClock().measure { _ = Redactor.redact(text) } < .seconds(3))
    }

    @Test func fillsInMissingTexts() {
        var i = RequestInput(sessionId: "s", cwd: "/tmp/x", kind: .permission)
        i.toolName = "Bash"; i.toolInput = .object(["command": .string("git push"), "description": .string("Değişiklikleri gönderir")])
        let t = RequestTexts(i, sessionName: "n")
        #expect(t.detail == "git push")
        #expect(t.prompt == "İzin veriyor musun?")
        #expect(t.summary == "Amacı: Değişiklikleri gönderir.")
        #expect(t.title == "Push etmek istiyor")
        var s = RequestInput(sessionId: "s", cwd: "/tmp/x", kind: .stopped)
        s.detail = "Testler geçti.\nŞimdi yayına alayım mı? Haber ver."
        #expect(RequestTexts(s, sessionName: "n").prompt == "Şimdi yayına alayım mı?")
    }
    @Test(arguments: [RequestKind.call, .question, .plan, .stopped]) func aMissingSummaryStaysEmpty(kind: RequestKind) {
        #expect(RequestTexts(RequestInput(sessionId: "s", cwd: "/tmp/x", kind: kind), sessionName: "n").summary.isEmpty)
    }
    /// The bubble shows the questions and nothing around them.
    @Test func theChatMessageHoldsOnlyWhatIsAsked() async throws {
        let b = try await Bench()
        var i = b.input(.question)
        i.summary = nil; i.prompt = "Renk?\nBoy?"
        i.questions = [.init(id: "Renk?", choices: [.init(label: "Mavi")]), .init(id: "Boy?", choices: [.init(label: "S")])]
        let id = try await b.service.createRequest(i, fromPlugin: true)
        #expect(try await eventually { await b.link.chats.last { $0.requestId == id } }.text == "Renk?\nBoy?")
    }
    @Test func relayAddressIsCleaned() {
        #expect(SetupChange.relayOrigin(" era.ornek.com/ ") == "https://era.ornek.com")
        #expect(SetupChange.relayOrigin("http://localhost:8787/healthz") == "http://localhost:8787")
        #expect(SetupChange.relayOrigin("ftp://x") == nil)
        #expect(SetupChange.relayOrigin("https://a:b@x") == nil)
    }
    @Test func sessionNamesComeFromClaude() {
        let json = Data(#"[{"cwd":"/a","kind":"interactive","startedAt":1,"sessionId":"u1","name":"Era planı"},{"cwd":"/b","kind":"background","startedAt":2,"sessionId":"u2"}]"#.utf8)
        #expect(ClaudeSessions.names(from: json) == ["u1": "Era planı"])
        #expect(ClaudeSessions.names(from: Data("x".utf8)).isEmpty)
    }
    @Test func pluginListIsUnderstood() {
        #expect(Doctor.hasPlugin(Data(#"[{"id":"callme@era","enabled":true}]"#.utf8)))
        #expect(!Doctor.hasPlugin(Data(#"[{"id":"callme@era","enabled":false}]"#.utf8)))
        #expect(!Doctor.hasPlugin(Data(#"[{"id":"other@era","enabled":true}]"#.utf8)))
    }
    @Test func optionsRejectWhatTheyDoNotKnow() throws {
        let o = try Options(["soru", "--option", "A", "--option=B", "--json"], values: ["option"], flags: ["json"])
        #expect(o.words == ["soru"] && o.all("option") == ["A", "B"] && o.has("json"))
        #expect(throws: EraFailure.self) { try Options(["--relay-secret", "x"], values: ["relay"]) }
        #expect(throws: EraFailure.self) { try Options(["--option"], values: ["option"]) }
    }
}

@Suite struct AttachmentTests {
    func image(_ w: Int, _ h: Int, _ type: UTType, _ url: URL) {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(red: 0.2, green: 0.4, blue: 0.9, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: h / 2))
        let d = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(d, c.makeImage()!, [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 41.0, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 29.0, kCGImagePropertyGPSLongitudeRef: "E"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "gizli not"],
            kCGImagePropertyOrientation: type == .jpeg ? 6 : 1,
        ] as CFDictionary)
        #expect(CGImageDestinationFinalize(d))
    }

    @Test func largeImagesShrinkAndLoseMetadata() async throws {
        let home = try tempHome(), dir = try tempHome().root
        let photo = dir.appendingPathComponent("foto.jpg"), shot = dir.appendingPathComponent("ekran.png")
        image(4000, 1000, .jpeg, photo)
        image(1200, 800, .png, shot)
        let before = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(photo as CFURL, nil)!, 0, nil) as! [CFString: Any]
        #expect(before[kCGImagePropertyGPSDictionary] != nil)

        let made = try await Attachments.prepare(paths: [photo.path, "ekran.png"], cwd: dir.path, home: home)
        #expect(made.map(\.number) == [1, 2])
        // Orientation 6 turns the picture, so the long side is now the height.
        #expect(made[0].width == 512 && made[0].height == 2048 && made[0].mime == "image/jpeg")
        #expect(made[1].width == 1200 && made[1].height == 800 && made[1].mime == "image/png")
        let data = try Data(contentsOf: home.files.appendingPathComponent(made[0].file))
        let after = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(data as CFData, nil)!, 0, nil) as! [CFString: Any]
        #expect(after[kCGImagePropertyGPSDictionary] == nil)
        #expect((after[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifUserComment] == nil)
        #expect(data.count == made[0].size)
    }

    @Test func refusesWhatIsNotAnAttachment() async throws {
        let home = try tempHome(), dir = try tempHome().root
        try Data("x".utf8).write(to: dir.appendingPathComponent(".env"))
        try Data("bozuk".utf8).write(to: dir.appendingPathComponent("bozuk.png"))
        try Data().write(to: dir.appendingPathComponent("bos.txt"))
        try Data("not".utf8).write(to: dir.appendingPathComponent("not.txt"))
        try Data("{}".utf8).write(to: home.secrets)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("link.json"), withDestinationURL: home.secrets)
        for bad in [".env", "bozuk.png", "bos.txt", "yok.png", ".", "link.json"] {
            await #expect(throws: EraFailure.self, "\(bad)") { try await Attachments.prepare(paths: ["not.txt", bad], cwd: dir.path, home: home) }
        }
        // Nothing is left behind after a failure.
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.files.path).isEmpty)
        #expect(try await Attachments.prepare(paths: ["not.txt"], cwd: dir.path, home: home).first?.mime == "text/plain")
    }

    @Test func credentialFilesAreRefusedButHiddenScreenshotsAndProjectsAreNot() async throws {
        let home = try tempHome(), user = try tempHome().root
        func file(_ path: String, _ text: String = "{}") throws -> String {
            let f = user.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: f)
            return f.path
        }
        func isAllowed(_ path: String, cwd: String? = nil) -> Bool { (try? Attachments.check(path, cwd: cwd, home: home, user: user)) != nil }
        #expect(try !isAllowed(file(".docker/config.json")))
        #expect(try !isAllowed(file(".config/gcloud/legacy/adc.json")))
        #expect(try !isAllowed(file("proje/auth.json")))
        #expect(try isAllowed(file("proje/tokens.json")))
        // The session works inside a hidden folder.
        let note = try file(".worktrees/proje/not.md")
        #expect(!isAllowed(note))
        #expect(isAllowed(note, cwd: user.appendingPathComponent(".worktrees/proje").path))
        #expect(try !isAllowed(file("proje/.gizli/not.md"), cwd: user.appendingPathComponent("proje").path))
        #expect(try isAllowed(file(".cache/ekran.png")))
        for name in ["sunucu.pem", "AuthKey.p8", "dist.p12", "app.mobileprovision", "prod.env", "login.keychain-db", "id_ed25519", "Login Data", "logins.json", "Şifreler.kdbx"] {
            #expect(try !isAllowed(file("proje/\(name)")), "\(name)")
        }
        #expect(try !isAllowed(file(".config/app/yedek.zip")))
        #expect(try isAllowed(file("proje/yedek.zip")))
        for text in [#"{"type":"service_account","private_key":"x"}"#, "-----BEGIN RSA PRIVATE KEY-----\nabc"] {
            let f = try file("proje/hesap.json", text)
            await #expect(throws: EraFailure.self) { try await Attachments.prepare(paths: [f], cwd: nil, home: home) }
        }
    }
}

@Suite struct ToolTests {
    @Test func qrCodeCanBeReadBack() throws {
        let p = PairingCode(relay: "https://relay.example.com", room: UUID().uuidString.lowercased(), code: SecureChannel.newRootKey().base64url,
                            key: SecureChannel.newRootKey().base64url, macName: "Deniz'in MacBook Pro'su")
        let url = try p.url.absoluteString
        let m = try #require(QRCode.modules(url))
        #expect(m.count == m[0].count && m[0].prefix(7).allSatisfy { $0 })

        // What a camera would see: draw the terminal text itself and let CoreImage decode it.
        let lines = QRCode.terminal(m).split(separator: "\n").map {
            $0.replacingOccurrences(of: "\u{1B}[38;5;16;48;5;231m", with: "").replacingOccurrences(of: "\u{1B}[0m", with: "")
        }
        let rows = lines.flatMap { l in [l.map { "█▀".contains($0) }, l.map { "█▄".contains($0) }] }
        #expect(lines[0].count == m.count + 4)
        let png = try #require(QRCode.png(rows, scale: 6, margin: 0))
        let image = try #require(CIImage(data: png))
        let found = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil)!.features(in: image).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        #expect(found == [url])
    }

    @Test func launchAgentPlist() throws {
        let home = EraHome(root: URL(fileURLWithPath: "/tmp/era-x"))
        func plist(_ h: EraHome, _ env: [String: String] = [:]) throws -> [String: Any] {
            try PropertyListSerialization.propertyList(from: LaunchAgent(home: h).plist(environment: env), format: nil) as! [String: Any]
        }
        let p = try plist(home)
        #expect(p["ProgramArguments"] as? [String] == ["/tmp/era-x/bin/era", "daemon"])
        #expect(p["Label"] as? String == "com.tayfunerbilen.era")
        #expect(p["KeepAlive"] as? Bool == true && p["RunAtLoad"] as? Bool == true)
        #expect(p["EnvironmentVariables"] as? [String: String] == ["ERA_HOME": "/tmp/era-x"])
        #expect(try plist(.standard)["EnvironmentVariables"] == nil)
        // The file is readable for others, so no token goes in.
        let env = ["CLAUDE_CONFIG_DIR": "/tmp/claude", "CLAUDE_CODE_OAUTH_TOKEN": "x"]
        #expect(try plist(.standard, env)["EnvironmentVariables"] as? [String: String] == ["CLAUDE_CONFIG_DIR": "/tmp/claude"])
    }

    @Test func installedProgramIsACopyThatCanBeReplaced() async throws {
        let home = try tempHome(), agent = LaunchAgent(home: home, sign: { _, _ in false })
        try await agent.copyBinary(from: URL(fileURLWithPath: "/bin/echo"))
        try await agent.copyBinary(from: URL(fileURLWithPath: "/bin/cat"))
        try await agent.copyBinary(from: home.binary)
        #expect(try Data(contentsOf: home.binary) == Data(contentsOf: URL(fileURLWithPath: "/bin/cat")))
        #expect(FileManager.default.isExecutableFile(atPath: home.binary.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.binary.deletingLastPathComponent().path) == ["era"])
        // A signature that fails half-way spoils only a copy.
        try await LaunchAgent(home: home, sign: { f, _ in try? Data("x".utf8).write(to: f); return false }).copyBinary(from: URL(fileURLWithPath: "/bin/echo"))
        #expect(try Data(contentsOf: home.binary) == Data(contentsOf: URL(fileURLWithPath: "/bin/echo")))
        try await LaunchAgent(home: home, sign: { f, _ in try? Data("imzalı".utf8).write(to: f); return true }).copyBinary(from: URL(fileURLWithPath: "/bin/cat"))
        #expect(try Data(contentsOf: home.binary) == Data("imzalı".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.binary.deletingLastPathComponent().path) == ["era"])
    }
    @Test func programsAreFoundWithoutPath() {
        #expect(Tools.find("ls", configured: nil) == "/bin/ls")
        #expect(Tools.find("ls", configured: "/bin/ls") == "/bin/ls")
        #expect(Tools.find("ls", configured: "/yok/ls") == nil)
        #expect(Tools.find("boyle-bir-sey-yok", configured: nil) == nil)
    }
    @Test func scriptsFindTheProgramNextToThem() async throws {
        let folder = try tempHome().root, name = "era-node-\(UUID().uuidString.prefix(6))"
        try SafeFile.write(Data("#!/bin/sh\necho burada\n".utf8), to: folder.appendingPathComponent(name), mode: 0o755)
        let script = folder.appendingPathComponent("claude")
        try SafeFile.write(Data("#!/usr/bin/env \(name)\n".utf8), to: script, mode: 0o755)
        let o = await Tools.run(script.path, [], timeout: 10)
        #expect(o.status == 0 && String(decoding: o.out, as: UTF8.self) == "burada\n")
    }
    @Test func doctorAsksClaudeOneQuestion() async throws {
        let claude = try tempHome().root.appendingPathComponent("claude")
        func answer(_ s: String) async throws -> Bool? {
            try SafeFile.write(Data("#!/bin/sh\n\(s)\n".utf8), to: claude, mode: 0o755)
            return await Doctor.canAnswer(claude: claude.path, model: "haiku")
        }
        #expect(try await answer(#"echo '{"type":"result","is_error":false,"result":"ok"}'"#) == true)
        #expect(try await answer(#"echo '{"type":"result","is_error":true,"result":"OAuth session expired"}'; exit 1"#) == false)
        #expect(try await answer("exit 1") == nil)
    }
    @Test func hangingProgramsAreStopped() async {
        let began = Date()
        let o = await Tools.run("/bin/sleep", ["20"], timeout: 0.3)
        #expect(o.timedOut && o.status != 0)
        #expect(Date().timeIntervalSince(began) < 5)
    }
    @Test func keepAwakeHoldsOneAssertion() {
        let k = KeepAwake()
        k.set(true); k.set(true)
        #expect(k.isOn)
        k.set(false)
        #expect(!k.isOn)
    }
    @Test func filesAreReplacedInOneStepAndPrivate() throws {
        let f = try tempHome().root.appendingPathComponent("a.json")
        try SafeFile.write(Data("1".utf8), to: f)
        try SafeFile.write(Data("2".utf8), to: f)
        #expect(try String(contentsOf: f, encoding: .utf8) == "2")
        #expect(try FileManager.default.attributesOfItem(atPath: f.path)[.posixPermissions] as? Int == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.deletingLastPathComponent().path).filter { $0.contains("a.json") } == ["a.json"])
    }
}

@Suite struct DownloadTests {
    /// Serves one file over HTTP from this process; `Range` is honoured, and the first answer can be cut short.
    final class FileServer: @unchecked Sendable {
        let port: UInt16
        private let fd: Int32
        private let lock = NSLock()
        private var log: [String] = []
        var requests: [String] { lock.lock(); defer { lock.unlock() }; return log }

        init(_ content: Data, cutFirstAt cut: Int?) throws {
            fd = socket(AF_INET, SOCK_STREAM, 0)
            var a = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
            a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1")
            let fd = fd
            let isBound = withUnsafeMutablePointer(to: &a) { p in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) == 0 && listen(fd, 4) == 0 && getsockname(fd, $0, &size) == 0 }
            }
            guard isBound else { throw EraFailure("no port") }
            port = UInt16(bigEndian: a.sin_port)
            Thread.detachNewThread { [weak self] in
                var isFirst = true
                while true {
                    let c = accept(fd, nil, nil)
                    guard c >= 0 else { return }
                    var on: Int32 = 1
                    setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
                    var buffer = [UInt8](repeating: 0, count: 8192)
                    let n = read(c, &buffer, buffer.count)
                    let request = String(decoding: buffer[0..<max(n, 0)], as: UTF8.self)
                    if let self { lock.lock(); log.append(request); lock.unlock() }
                    let from = request.firstMatch(of: /[Rr]ange: bytes=(\d+)-/).flatMap { Int($0.1) } ?? 0
                    let status = from > 0 ? "206 Partial Content" : "200 OK"
                    var answer = Data("HTTP/1.1 \(status)\r\nContent-Length: \(content.count - from)\r\nConnection: close\r\n\r\n".utf8) + content[from...]
                    if isFirst, let cut { answer = answer.prefix(answer.count - content.count + cut) }
                    _ = answer.withUnsafeBytes { write(c, $0.baseAddress!, $0.count) }
                    // URLSession drops what it has not handed over yet when the connection breaks.
                    if isFirst, cut != nil { usleep(300_000) }
                    isFirst = false
                    close(c)
                }
            }
        }
        deinit { close(fd) }
    }

    @Test func continuesWhereItStoppedAndChecksTheContent() async throws {
        let content = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) })
        let sum = SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined()
        let server = try FileServer(content, cutFirstAt: 70_000), url = URL(string: "http://127.0.0.1:\(server.port)/m.bin")!
        let target = try tempHome().model
        await #expect(throws: EraFailure.self) { try await WhisperModel.download(from: url, to: target, checksum: sum) { _, _ in } }
        #expect(!FileManager.default.fileExists(atPath: target.path))
        let last = Shared<(Int64, Int64)>((0, 0))
        try await WhisperModel.download(from: url, to: target, checksum: sum) { last.value = ($0, $1) }
        #expect(try Data(contentsOf: target) == content)
        #expect(last.value == (200_000, 200_000))
        #expect(server.requests.count == 2 && server.requests.last?.contains(/bytes=[1-9]\d+-/) == true, "\(server.requests)")
        await #expect(throws: EraFailure("İnen model dosyası bozuk. Tekrar dene.")) {
            try await WhisperModel.download(from: url, to: target.appendingPathExtension("x"), checksum: "0") { _, _ in }
        }
    }

    @Test func progressLine() {
        let m = Setup.Meter(), t = Date()
        #expect(m.line(0, 1_600_000_000, now: t) == "░░░░░░░░░░░░░░░░░░░░░░░░ %0  0 MB / 1,60 GB")
        #expect(m.line(1, 1_600_000_000, now: t.addingTimeInterval(0.1)) == nil)
        #expect(m.line(800_000_000, 1_600_000_000, now: t.addingTimeInterval(80)) == "████████████░░░░░░░░░░░░ %50  800 MB / 1,60 GB  1 dk kaldı")
    }
}

@Suite struct SocketTests {
    @Test func answersInOrderAndNoticesAClientThatLeaves() async throws {
        let home = try tempHome()
        let cancelled = Shared(false), delivered = Shared<[Bool]>([])
        let server = SocketServer(path: home.socket.path) { c in
            switch c.cmd {
            case "echo": return SocketReply(c.args ?? .null) { sent in delivered.value.append(sent) }
            case "hang":
                await withTaskCancellationHandler { _ = try? await Task.sleep(for: .seconds(30)) } onCancel: { cancelled.value = true }
                return SocketReply { sent in delivered.value.append(sent) }
            default: throw EraFailure("bilinmiyor")
            }
        }
        try server.start()
        defer { server.stop() }
        #expect(try FileManager.default.attributesOfItem(atPath: home.socket.path)[.posixPermissions] as? Int == 0o600)
        let client = SocketClient(path: home.socket.path)
        let long = JSONValue.string(String(repeating: "ğ", count: 300_000))
        #expect(try client.call("echo", long) == long)
        #expect(throws: SocketClient.Failure.self) { try client.call("x") }

        let nc = Process(), input = Pipe()
        nc.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        nc.arguments = ["-U", home.socket.path]
        nc.standardInput = input
        nc.standardOutput = FileHandle.nullDevice
        try nc.run()
        input.fileHandleForWriting.write(Data("{\"cmd\":\"hang\"}\n".utf8))
        try await Task.sleep(for: .milliseconds(200))
        #expect(!cancelled.value)
        nc.terminate()
        _ = try await eventually("cancel") { cancelled.value && delivered.value.last == false ? true : nil }
        server.stop()
        #expect(throws: SocketClient.Failure.self) { try client.call("echo") }
    }
}
