import EraCore
import Foundation

/// The `era` command.
public struct CLI: Sendable {
    enum Code { static let ok: Int32 = 0, error: Int32 = 1, denied: Int32 = 2, notRunning: Int32 = 3, noAnswer: Int32 = 4, instructed: Int32 = 5 }
    static let version = "1.0.0"

    let home: EraHome
    let dependencies: Dependencies
    private var client: SocketClient { SocketClient(path: home.socket.path) }

    public init(home: EraHome = .current, dependencies: Dependencies) { self.home = home; self.dependencies = dependencies }

    static let help = """
    Messengera: Claude oturumların seni iPhone'undan arasın.

    Kullanım: era <komut> [seçenekler]

    Kurulum
      setup        Aktarıcı, bildirim anahtarı ve ses modelini ayarlar
      voice        Aramalarda konuşan doğal Türkçe sesleri kurar
      install      Servisi kurar; Mac açılınca kendiliğinden başlar
      uninstall    Servisi kaldırır (ayarlar ve eşleştirme kalır)
      pair         Telefonu eşleştirmek için QR kod gösterir
      unpair       Telefonla eşleştirmeyi siler

    Durum
      status       Servis, telefon, sohbetler ve bekleyen sorular
      doctor       Kurulumu baştan sona denetler
      logs         Servis günlüğü (-f ile canlı izler, -n ile satır sayısı)
      daemon       Servisi bu pencerede çalıştırır

    Arama ve mesaj
      call "soru"      Telefonu arar ve cevabı bekler
      message "metin"  Telefona mesaj, fotoğraf, video, ses ya da dosya gönderir
      test-call        Deneme araması yapar

    Bir komutun seçenekleri için: era <komut> --help
    """

    static let commandHelp: [String: String] = [
        "setup": """
        era setup [seçenekler]

        Seçenek vermezsen her şeyi sırayla sorar.

          --relay <adres>               Aktarıcının adresi, ör. https://era.ornek.com
          --relay-secret-file <dosya>   Aktarıcı parolasının yazılı olduğu dosya
          --apns-key-file <dosya>       Apple'dan indirilen .p8 bildirim anahtarı
          --apns-key-id <kimlik>        Anahtar kimliği (dosya adı AuthKey_… ise gerekmez)
          --apns-team-id <kimlik>       Apple Developer takım kimliği
          --mac-name <ad>               Telefonda görünecek Mac adı
          --model-file <dosya>          Elindeki ggml-large-v3-turbo.bin dosyasını kullanır
          --download-model              Ses modelini sormadan indirir (1,6 GB)

        Parola ve anahtar komut satırına yazılmaz; ya sorulur ya da dosyadan okunur.
        """,
        "voice": """
        era voice install     Yazgı seslerini indirir ve kurar (yaklaşık 1,3 GB). uv gerekir.
        era voice remove      Sesleri siler; telefon kendi sesiyle konuşur
        era voice status      Kurulu mu, gösterir
        """,
        "pair": """
        era pair [--force] [--png <dosya>] [--url]

        Yeni bir eşleştirme başlatır ve QR kodu gösterir. Önceki telefonun bağlantısı kesilir.

          --force        Eşleşmiş telefon varsa sormadan yenisine geçer
          --png <dosya>  Kodu ayrıca resim olarak kaydeder
          --url          QR yerine bağlantıyı yazar ve çıkar. Bağlantı gizlidir, kimseyle paylaşma.
        """,
        "call": """
        era call "soru" [seçenekler]

        Telefonu arar ve cevabı bekler.

          --summary <metin>     Durumu anlatan, sesli okunacak birkaç cümle
          --title <metin>       Kısa başlık
          --detail <metin>      Ekranda aynen gösterilecek komut, alıcı ya da metin
          --option <metin>      Seçenek; birden çok kez yazılabilir
          --image <dosya>       Fotoğraf, video, ses ya da başka bir dosya; birden çok kez yazılabilir
          --risk <düzey>        low, medium ya da high. Riski yalnızca yükseltebilir.
          --wait <saniye>       En uzun bekleme (varsayılan 1800). 0 yazarsan beklemeden çıkar.
          --json                Sonucu JSON olarak yazar

        Çıkış kodu: 0 onay ya da cevap, 2 ret, 4 cevap yok, 5 onay yerine yeni talimat, 3 servis çalışmıyor, 1 hata.
        Cevap yoksa ya da talimat geldiyse bu bir onay değildir.
        """,
        "message": """
        era message "metin" [--file <dosya>]…

        Telefona mesaj gönderir; aramaz.

          --file <dosya>        Fotoğraf, video, ses ya da başka bir dosya; en fazla 10 kez yazılabilir
        """,
        "status": "era status [--json]",
        "doctor": "era doctor [--json]",
        "logs": "era logs [-f] [-n <satır>]",
        "test-call": "era test-call\n\nTelefonu hemen arar ve basit bir soru sorar.",
        "install": "era install\n\nProgramı ~/.era/bin/era konumuna kopyalar ve LaunchAgent olarak başlatır.",
        "uninstall": "era uninstall\n\nServisi durdurur ve kaldırır. ~/.era içindeki ayarlara dokunmaz.",
        "unpair": "era unpair [--force]\n\nTelefonun erişimini iptal eder ve sohbet geçmişini Mac'ten siler.",
        "daemon": "era daemon\n\nServisi bu pencerede çalıştırır. Durdurmak için Ctrl+C.",
    ]

    public func run(_ arguments: [String]) async -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        guard let command = arguments.first else { Terminal.out(Self.help); return Code.ok }
        let rest = Array(arguments.dropFirst())
        if ["help", "--help", "-h"].contains(command) {
            Terminal.out(rest.first.flatMap { Self.commandHelp[$0] } ?? Self.help)
            return Code.ok
        }
        if command == "plugin" { return plugin(rest) }
        if let h = Self.commandHelp[command], rest.prefix(while: { $0 != "--" }).contains(where: { $0 == "--help" || $0 == "-h" }) {
            Terminal.out(h)
            return Code.ok
        }
        do {
            switch command {
            case "version", "--version": Terminal.out("era \(Self.version)")
            case "setup": try await Setup(home: home, client: client).run(rest)
            case "voice": try await voice(rest)
            case "pair": try await pair(rest)
            case "unpair": try unpair(rest)
            case "status": try status(rest)
            case "doctor": return try await doctor(rest)
            case "daemon":
                _ = try Options(rest)
                try await Daemon.run(home: home, dependencies: dependencies, echo: isatty(STDERR_FILENO) == 1)
            case "install": try await install(rest)
            case "uninstall":
                _ = try Options(rest)
                try await LaunchAgent(home: home).uninstall()
                Terminal.out("Servis kaldırıldı. Ayarların \(home.root.path) içinde duruyor.")
            case "call": return try call(rest)
            case "message": try message(rest)
            case "test-call": return try testCall(rest)
            case "logs": try logs(rest)
            case "dev-phone": return try await DevPhone.run(rest)
            default:
                Terminal.error("Bilinmeyen komut: \(command). Komutlar için: era help")
                return Code.error
            }
            return Code.ok
        } catch SocketClient.Failure.notRunning {
            Terminal.error("Messengera servisi çalışmıyor. Başlatmak için: era install")
            return Code.notRunning
        } catch SocketClient.Failure.disconnected {
            Terminal.error("Servisle bağlantı koptu.")
            return Code.error
        } catch SocketClient.Failure.refused(let m) {
            Terminal.error(m)
            return Code.error
        } catch let e as EraFailure {
            Terminal.error(e.message)
            return Code.error
        } catch {
            Terminal.error("Hata: \(error.localizedDescription)")
            return Code.error
        }
    }

    // MARK: Plugin

    /// One JSON object in, one out.
    private func plugin(_ args: [String]) -> Int32 {
        func fail(_ message: String, _ code: Int32) -> Int32 {
            Terminal.error(message)
            Terminal.out(String(decoding: (try? EraJSON.encode(["error": message])) ?? Data("{}".utf8), as: UTF8.self))
            return code
        }
        guard args.count == 1, ["session", "activity", "request", "wait", "cancel", "inbox", "message", "files", "ack", "reload", "starts", "tuning", "usage"].contains(args[0]) else {
            return fail("Kullanım: era plugin session|activity|request|wait|cancel|inbox|message|files|ack|reload|starts", Code.error)
        }
        guard var input = try? EraJSON.decode(JSONValue.self, from: FileHandle.standardInput.readDataToEndOfFile()), case .object = input else {
            return fail("Girdi geçerli bir JSON nesnesi değil.", Code.error)
        }
        let watch = exitWithParent()
        defer { watch?.cancel() }
        do {
            // The plugin cannot know which process it runs in. We are a child of it.
            if ["session", "activity", "inbox"].contains(args[0]), getppid() > 1 { input["pid"] = .int(Int64(getppid())) }
            let name = "plugin.\(args[0])", handed = try handOver(&input, command: args[0])
            defer { HandedFile.remove(handed, home: home) }
            let r = try args[0] == "wait" ? client.patientCall(name, input) : client.call(name, input)
            Terminal.out(String(decoding: try EraJSON.encode(r), as: UTF8.self))
            return Code.ok
        } catch SocketClient.Failure.notRunning { return fail("Messengera servisi çalışmıyor.", Code.notRunning) }
        catch SocketClient.Failure.refused(let m) { return fail(m, Code.error) }
        // Not a refusal: the caller may try again when the service is back.
        catch SocketClient.Failure.disconnected { return fail("Servisle bağlantı koptu.", Code.notRunning) }
        catch let e as EraFailure { return fail(e.message, Code.error) }
        catch { return fail("\(error)", Code.error) }
    }

    /// Puts copies in the place of the paths that a session names.
    private func handOver(_ input: inout JSONValue, command: String) throws -> [HandedFile] {
        let key = command == "files" ? "files" : command == "request" ? "images" : ""
        guard case .array(let list)? = input[key], !list.isEmpty else { return [] }
        let paths = list.compactMap(\.string)
        guard paths.count == list.count else { throw EraFailure("Dosya yolları metin olmalı.") }
        let files = try handOver(paths, cwd: input["cwd"]?.string, isStrict: command != "files")
        input[key] = nil
        input["files"] = try JSONValue(encoding: files)
        return files
    }

    /// See `HandedFile`. Without a service nobody would clear the copies away.
    private func handOver(_ paths: [String], cwd: String?, isStrict: Bool) throws -> [HandedFile] {
        guard !paths.isEmpty else { return [] }
        guard client.isRunning else { throw SocketClient.Failure.notRunning }
        return HandedFile.hand(paths, cwd: cwd, home: home, isStrict: isStrict)
    }

    /// Without Claude Code nobody reads the answer, but the service would take this waiting process for a live session.
    private func exitWithParent() -> (any DispatchSourceProcess)? {
        let parent = getppid()
        guard parent > 1 else { return nil }
        let d = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .global())
        d.setEventHandler { _exit(Code.error) }
        d.resume()
        // It may have ended before anyone was watching.
        if getppid() != parent { _exit(Code.error) }
        return d
    }

    // MARK: Calls and messages

    /// Inside Claude Code the call belongs to that session; elsewhere to the folder.
    private var caller: (sessionId: String, cwd: String) {
        let cwd = FileManager.default.currentDirectoryPath
        let id = ProcessInfo.processInfo.environment["CLAUDE_CODE_SESSION_ID"] ?? ""
        return (id.isEmpty ? Service.localPrefix + cwd : id, cwd)
    }

    private func call(_ args: [String]) throws -> Int32 {
        let o = try Options(args, values: ["summary", "title", "detail", "option", "image", "risk", "wait"], flags: ["json"])
        guard o.words.count == 1 else { throw EraFailure("Soruyu tırnak içinde yaz: era call \"Yayına alayım mı?\"") }
        var r = RequestInput(sessionId: caller.sessionId, cwd: caller.cwd, kind: .call)
        r.prompt = o.words[0]; r.summary = o["summary"]; r.title = o["title"]; r.detail = o["detail"]
        r.choices = o.all("option").map { .init(label: $0) }
        r.images = o.all("image")
        if let level = o["risk"] {
            guard let risk = Risk(rawValue: level) else { throw EraFailure("--risk low, medium ya da high olmalı.") }
            r.risk = risk
        }
        let wait: Int64 = try o["wait"].map { s -> Int64 in
            guard let n = Int64(s), (0...86_400).contains(n) else { throw EraFailure("--wait 0 ile 86400 arasında bir saniye değeri olmalı.") }
            return n
        } ?? 1800
        return try ask(r, wait: wait, grace: nil, json: o.has("json"))
    }

    private func testCall(_ args: [String]) throws -> Int32 {
        _ = try Options(args)
        let phone = try client.call("status").decodeStatus()?.phone
        guard phone != nil else { throw EraFailure("Eşleşmiş telefon yok. Önce: era pair") }
        var r = RequestInput(sessionId: Service.localPrefix + "deneme", cwd: "Messengera denemesi", kind: .call)
        r.title = "Deneme araması"
        r.summary = "Merhaba, bu bir deneme araması. Beni duyabiliyorsan her şey çalışıyor demektir."
        r.prompt = "Tasarım nasıl görünüyor, beğendin mi?"
        r.choices = [.init(id: "1", label: "Beğendim"), .init(id: "2", label: "Beğenmedim")]
        Terminal.error("\(phone!.name) aranıyor…")
        return try ask(r, wait: 300, grace: 0, json: false)
    }

    private func ask(_ request: RequestInput, wait: Int64, grace: Millis?, json: Bool) throws -> Int32 {
        var r = request
        let handed = try handOver(r.images ?? [], cwd: r.cwd, isStrict: true)
        r.images = nil; r.files = handed
        let made = try { () throws -> JSONValue in
            defer { HandedFile.remove(handed, home: home) }
            return try client.call("call", JSONValue(encoding: Service.CallArgs(request: r, waits: wait > 0, graceMs: grace)))
        }()
        guard let id = made["requestId"]?.string else { throw EraFailure("Servis beklenmeyen bir cevap verdi.") }
        guard wait > 0 else {
            Terminal.out(json ? "{\"requestId\":\"\(id)\"}" : "Soru gönderildi: \(id)")
            return Code.ok
        }
        let c = client
        let withdraw: @Sendable () -> Void = { _ = try? c.call("plugin.cancel", .object(["requestId": .string(id), "reason": .string("cancelled")])) }
        // After Ctrl+C nobody would receive the answer, so the phone must stop ringing.
        let sources = onInterrupt(withdraw)
        defer { sources.forEach { $0.cancel() } }

        let end = Date().addingTimeInterval(TimeInterval(wait))
        var result = WaitResult(status: "waiting")
        while result.status == "waiting", end.timeIntervalSinceNow > 0 {
            let ms = Int64(min(end.timeIntervalSinceNow, 300) * 1000) + 1
            result = try client.patientCall("wait", .object(["requestId": .string(id), "timeoutMs": .int(ms)])).decode(WaitResult.self)
        }
        if result.status == "waiting" { withdraw() }
        if json { Terminal.out(String(decoding: try EraJSON.encode(result), as: UTF8.self)) }
        else { Terminal.out(Self.describe(result)) }
        switch result.outcome?.verdict {
        case .allow, .answer: return Code.ok
        case .deny: return Code.denied
        case .instruct: return Code.instructed
        case nil: return Code.noAnswer
        }
    }

    /// Runs `cleanUp` on Ctrl+C or a termination signal, then ends the program.
    private func onInterrupt(_ cleanUp: @escaping @Sendable () -> Void) -> [any DispatchSourceSignal] {
        [SIGINT, SIGTERM].map { s in
            signal(s, SIG_IGN)
            let d = DispatchSource.makeSignalSource(signal: s, queue: .global())
            d.setEventHandler { cleanUp(); exit(128 + s) }
            d.resume()
            return d
        }
    }

    static func describe(_ r: WaitResult) -> String {
        guard let o = r.outcome else { return r.status == "expired" ? "Süre doldu, cevap yok." : "Cevap yok. Bu bir onay değildir." }
        let words = o.text.map { ": \($0)" } ?? ""
        return switch o.verdict {
        case .allow: "Onaylandı\(words)"
        case .deny: "Reddedildi\(words)"
        case .instruct: "Yeni talimat\(words)"
        case .answer: "Cevap: \(o.choiceLabel ?? o.answers?.values.flatMap { $0 }.joined(separator: ", ") ?? o.text ?? "")"
        }
    }

    private func message(_ args: [String]) throws {
        // `--image` is the older name of `--file`.
        let o = try Options(args, values: ["file", "image"]), files = o.all("image") + o.all("file")
        guard o.words.count <= 1, !o.words.isEmpty || !files.isEmpty else { throw EraFailure("Mesajı tırnak içinde yaz: era message \"Bitti\"") }
        let c = caller, handed = try handOver(files, cwd: c.cwd, isStrict: true)
        defer { HandedFile.remove(handed, home: home) }
        _ = try client.call("message", JSONValue(encoding: Service.MessageArgs(sessionId: c.sessionId, cwd: c.cwd, text: o.words.first ?? "", files: handed)))
        Terminal.out("Mesaj gönderildi.")
    }

    // MARK: Pairing

    private func pair(_ args: [String]) async throws {
        let o = try Options(args, values: ["png"], flags: ["force", "url"])
        if let p = try client.call("status").decodeStatus()?.phone, !o.has("force") {
            guard Terminal.isInteractive else { throw EraFailure("\(p.name) zaten eşleşmiş. Yenisine geçmek için --force ekle.") }
            guard Terminal.confirm("\(p.name) zaten eşleşmiş. Yeni eşleştirme onun bağlantısını keser. Devam edilsin mi?", default: false) else { return }
        }
        var offer = try client.call("pair").decode(Service.Offer.self)
        if o.has("url") { return Terminal.out(offer.url) }
        // After Ctrl+C nobody watches who scans the code, so it must stop working.
        let c = client
        let sources = onInterrupt { if (try? c.call("status").decodeStatus())?.phone == nil { _ = try? c.call("unpair") } }
        defer { sources.forEach { $0.cancel() } }
        try show(offer, png: o["png"])
        while true {
            try await Task.sleep(for: .seconds(1))
            let status = try client.call("status").decodeStatus()
            if let p = status?.phone {
                if let f = o["png"] { try? FileManager.default.removeItem(atPath: f) }
                return Terminal.out("Eşleşti: \(p.name)")
            }
            if offer.expiresAt - .now < 15_000 {
                offer = try client.call("pair.renew").decode(Service.Offer.self)
                Terminal.out("\nKodun süresi doldu, yenisi:\n")
                try show(offer, png: o["png"])
            }
        }
    }

    private func show(_ offer: Service.Offer, png: String?) throws {
        guard let m = QRCode.modules(offer.url) else { throw EraFailure("QR kod oluşturulamadı.") }
        if let png {
            guard let d = QRCode.png(m) else { throw EraFailure("QR kod oluşturulamadı.") }
            try SafeFile.write(d, to: URL(fileURLWithPath: png))
            Terminal.out("QR kod kaydedildi: \(png)")
        }
        let width = (m.first?.count ?? 0) + 4
        if Terminal.isInteractive, Terminal.columns < width {
            Terminal.out("Pencere QR kod için dar. En az \(width) sütun genişliğe getirip komutu yeniden çalıştır.")
        }
        Terminal.out(QRCode.terminal(m))
        Terminal.out("\nTelefonda Messengera'yı aç ve bu kodu okut. Kod 10 dakika geçerli; kimseyle paylaşma.\nBekleniyor… (vazgeçmek için Ctrl+C)")
    }

    private func unpair(_ args: [String]) throws {
        let o = try Options(args, flags: ["force"])
        let status = try client.call("status").decodeStatus()
        guard let p = status?.phone else {
            guard let status, status.link != "none" else { throw EraFailure("Eşleşmiş telefon yok.") }
            // Only a code that no phone has used yet.
            _ = try client.call("unpair")
            return Terminal.out("Bekleyen eşleştirme iptal edildi.")
        }
        if !o.has("force") {
            guard Terminal.isInteractive else { throw EraFailure("Onay için --force ekle.") }
            guard Terminal.confirm("\(p.name) ile eşleştirme silinsin mi?", default: false) else { return }
        }
        _ = try client.call("unpair")
        Terminal.out("Eşleştirme silindi.")
    }

    // MARK: Status

    private func status(_ args: [String]) throws {
        let o = try Options(args, flags: ["json"])
        let raw = try client.call("status")
        if o.has("json") { return Terminal.out(String(decoding: try EraJSON.encode(raw), as: UTF8.self)) }
        guard let s = raw.decodeStatus() else { throw EraFailure("Servis beklenmeyen bir cevap verdi. Güncelledikten sonra 'era install' çalıştır.") }
        Terminal.out(Self.text(s))
    }

    static func text(_ s: Service.Status, now: Millis = .now) -> String {
        var l = ["Servis     çalışıyor"]
        let link = switch s.link {
        case "connected": "bağlı"
        case "refused": "eşleştirmeyi kabul etmiyor; 'era pair' ile yeniden eşleştir"
        case "offline": "bağlantı yok, yeniden deneniyor"
        default: s.relay == nil ? "ayarlı değil; çalıştır: era setup" : "eşleştirme bekliyor; çalıştır: era pair"
        }
        l.append("Aktarıcı   \(link)")
        l.append("Telefon    " + (s.phone.map { "\($0.name), \($0.online ? "bağlı" : "son görülme \(Terminal.ago($0.lastSeenAt, now: now))")" } ?? "eşleşmemiş"))
        l.append("Bildirim   " + (s.problem ?? (s.apns ? "hazır" : "anahtar yok; yalnızca uygulama açıkken çalar")))
        if let p = s.voiceProblem { l.append("Ses        \(Doctor.describe(voiceProblem: p))") }
        if s.inCall { l.append("Arama      sürüyor") }
        let sessions = s.sessions.filter { $0.enabled }
        if !sessions.isEmpty {
            l.append("\nSohbetler")
            for x in sessions {
                l.append("  \(x.name)  (\(x.project))\(x.online ? "" : x.absence == "silent" ? ", yanıt vermiyor" : ", kapalı")\(x.mutedUntil.map { ", \(Terminal.until($0, now: now)) yeniden arayabilir" } ?? "")")
            }
        }
        let open = s.requests.filter { $0.status == "open" }
        if !open.isEmpty {
            l.append("\nBekleyen sorular")
            for r in open {
                l.append("  \(r.session): \(r.title)  (\(Terminal.ago(r.createdAt, now: now))\(r.ringAt.map { $0 > now ? ", \(Terminal.until($0, now: now)) arayacak" : ", sırada" } ?? ""))")
            }
        }
        return l.joined(separator: "\n")
    }

    private func doctor(_ args: [String]) async throws -> Int32 {
        let o = try Options(args, flags: ["json"])
        let found = await Doctor(home: home).run()
        if o.has("json") { Terminal.out(String(decoding: try EraJSON.encode(found), as: UTF8.self)) }
        else {
            let width = found.map(\.name.count).max() ?? 0
            for f in found {
                let mark = switch f.mark { case .ok: "✓"; case .warning: "!"; case .failed: "✗" }
                Terminal.out("\(mark) \(f.name.padding(toLength: width, withPad: " ", startingAt: 0))  \(f.note)")
            }
            let bad = found.count { $0.mark == .failed }, open = found.count { $0.mark == .warning }
            Terminal.out(bad > 0 ? "\n\(bad) sorun var." : open > 0 ? "\nSorun yok, \(open) uyarı var." : "\nHer şey hazır.")
        }
        return found.contains { $0.mark == .failed } ? Code.error : Code.ok
    }

    private func logs(_ args: [String]) throws {
        var lines = "100", follow = false, i = 0
        while i < args.count {
            switch args[i] {
            case "-f": follow = true
            case "-n" where i + 1 < args.count && Int(args[i + 1]) != nil: lines = args[i + 1]; i += 1
            default: throw EraFailure("Kullanım: \(Self.commandHelp["logs"]!)")
            }
            i += 1
        }
        guard FileManager.default.fileExists(atPath: home.log.path) else { throw EraFailure("Henüz günlük yok.") }
        let tail = ["/usr/bin/tail", "-n", lines] + (follow ? ["-F"] : []) + [home.log.path]
        var argv = tail.map { strdup($0) } + [nil]
        execv(tail[0], &argv)
        throw EraFailure("Günlük açılamadı: \(home.log.path)")
    }

    // MARK: Service

    private func voice(_ args: [String]) async throws {
        switch args.first {
        case "install":
            try await VoiceModel.install(home) { Terminal.out($0) }
            Terminal.out("Sesler hazır. Telefonda Ayarlar > Ses ekranından seçebilirsin.")
        case "remove":
            try VoiceModel.remove(home)
            Terminal.out("Sesler silindi.")
        case "status", nil: Terminal.out(VoiceModel.isInstalled(home) ? "Yazgı sesleri kurulu." : "Yazgı sesleri kurulu değil. Kurmak için: era voice install")
        case "render" where args.count == 3:
            // For developers: the sound of the sentences that the app says by itself.
            let lines = try String(contentsOfFile: args[2], encoding: .utf8).split(separator: "\n").map(String.init)
            let worker = VoiceWorker(home: home, log: EraLog(url: home.log))
            for v in worker.voices {
                var all: [String: Data] = [:]
                for text in lines {
                    var sound = Data()
                    for try await d in worker.speak(text, voice: v.id) { sound.append(d.audio) }
                    all[VoiceCodec.key(text)] = sound
                }
                let file = URL(fileURLWithPath: args[1]).appendingPathComponent("speech-\(v.id).json")
                let e = JSONEncoder()
                e.outputFormatting = .sortedKeys
                try e.encode(all).write(to: file)
                Terminal.out("\(file.lastPathComponent): \(all.values.map(\.count).reduce(0, +) / 1024) KB")
            }
        default: throw EraFailure("Kullanım: era voice install | remove | status")
        }
    }

    private func install(_ args: [String]) async throws {
        _ = try Options(args)
        guard let program = Bundle.main.executableURL else { throw EraFailure("Programın yeri bulunamadı.") }
        try await LaunchAgent(home: home).install(program: program)
        for _ in 0..<20 where !client.isRunning { try await Task.sleep(for: .milliseconds(250)) }
        guard client.isRunning else { throw EraFailure("Servis kuruldu ama cevap vermiyor. Bak: era doctor, era logs") }
        Terminal.out("Servis kuruldu ve çalışıyor. Mac açılınca kendiliğinden başlar.")
        if Tools.find("era", configured: nil) == nil {
            Terminal.out("Komutu her yerden kullanmak için:\n  mkdir -p ~/.local/bin && ln -sf \(home.binary.path) ~/.local/bin/era")
        }
        if try SettingsStore(home: home).load().0.relay == nil { Terminal.out("Sıradaki adım: era setup") }
    }
}
