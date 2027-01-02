import EraCore
import Foundation

/// The `era` command.
public struct CLI: Sendable {
    enum Code { static let ok: Int32 = 0, error: Int32 = 1, denied: Int32 = 2, notRunning: Int32 = 3, noAnswer: Int32 = 4, instructed: Int32 = 5 }
    static let version = "1.0.0"

    let home: EraHome
    let dependencies: Dependencies
    var client: SocketClient { SocketClient(path: home.socket.path) }

    public init(home: EraHome = .current, dependencies: Dependencies) { self.home = home; self.dependencies = dependencies }

    static var help: String { tx("""
    Messengera: your Claude sessions call you on your iPhone.

    Usage: era <command> [options]

    Setup
      setup        Sets the relay, the push key and the speech model
      voice        Installs natural voices for calls
      install      Installs the service; it starts with your Mac
      uninstall    Removes the service (settings and pairing stay)
      pair         Shows a QR code to pair your phone
      unpair       Removes the pairing with the phone

    Status
      status       Service, phone, chats and open questions
      doctor       Checks the whole installation
      logs         The log of the service (-f follows it, -n sets the number of lines)
      daemon       Runs the service in this window

    Calls and messages
      call "question"  Calls the phone and waits for the answer
      message "text"   Sends a message, photo, video, sound or file to the phone
      test-call        Makes a test call

    For the options of a command: era <command> --help
    """, tr: """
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
    """) }

    static var commandHelp: [String: String] { [
        "setup": tx("""
        era setup [options]

        Without options it asks for everything, one by one.

          --relay <address>             Address of the relay, such as https://era.example.com
          --relay-secret-file <file>    File that holds the password of the relay
          --apns-key-file <file>        The .p8 push key downloaded from Apple
          --apns-key-id <id>            Key ID (not needed if the file is named AuthKey_…)
          --apns-team-id <id>           Team ID of your Apple Developer account
          --mac-name <name>             Name of this Mac on the phone
          --model-file <file>           Uses a ggml-large-v3-turbo.bin that you already have
          --download-model              Downloads the speech model without asking (1.6 GB)

        Passwords and keys don't go on the command line. They're asked for or read from a file.
        """, tr: """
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
        """),
        "voice": voiceHelp,
        "pair": tx("""
        era pair [--force] [--png <file>] [--url]

        Starts a new pairing and shows its QR code. The phone paired before is disconnected.

          --force        Replaces a paired phone without asking
          --png <file>   Also saves the code as a picture
          --url          Prints the link instead of the QR code and exits. The link is secret, don't share it.
        """, tr: """
        era pair [--force] [--png <dosya>] [--url]

        Yeni bir eşleştirme başlatır ve QR kodu gösterir. Önceki telefonun bağlantısı kesilir.

          --force        Eşleşmiş telefon varsa sormadan yenisine geçer
          --png <dosya>  Kodu ayrıca resim olarak kaydeder
          --url          QR yerine bağlantıyı yazar ve çıkar. Bağlantı gizlidir, kimseyle paylaşma.
        """),
        "call": tx("""
        era call "question" [options]

        Calls the phone and waits for the answer.

          --summary <text>      A few sentences about the situation, read aloud
          --title <text>        Short title
          --detail <text>       A command, recipient or text to show on the screen exactly as it is
          --option <text>       A choice; can be repeated
          --image <file>        A photo, video, sound or any other file; can be repeated
          --risk <level>        low, medium or high. It can only raise the risk.
          --wait <seconds>      Longest time to wait (1800 by default). 0 exits without waiting.
          --json                Prints the result as JSON

        Exit code: 0 approved or answered, 2 declined, 4 no answer, 5 a new instruction instead of approval, 3 service not running, 1 error.
        No answer or an instruction is not an approval.
        """, tr: """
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
        """),
        "message": tx("""
        era message "text" [--file <file>]…

        Sends a message to the phone without calling.

          --file <file>         A photo, video, sound or any other file; up to 10 times
        """, tr: """
        era message "metin" [--file <dosya>]…

        Telefona mesaj gönderir; aramaz.

          --file <dosya>        Fotoğraf, video, ses ya da başka bir dosya; en fazla 10 kez yazılabilir
        """),
        "status": "era status [--json]",
        "doctor": "era doctor [--json]",
        "logs": tx("era logs [-f] [-n <lines>]",
                tr: "era logs [-f] [-n <satır>]"),
        "test-call": tx("era test-call\n\nCalls the phone right away and asks a simple question.",
                     tr: "era test-call\n\nTelefonu hemen arar ve basit bir soru sorar."),
        "install": tx("era install\n\nCopies the program to ~/.era/bin/era and starts it as a LaunchAgent.",
                   tr: "era install\n\nProgramı ~/.era/bin/era konumuna kopyalar ve LaunchAgent olarak başlatır."),
        "uninstall": tx("era uninstall\n\nStops and removes the service. The settings in ~/.era stay.",
                     tr: "era uninstall\n\nServisi durdurur ve kaldırır. ~/.era içindeki ayarlara dokunmaz."),
        "unpair": tx("era unpair [--force]\n\nRevokes the phone's access and deletes the chat history from the Mac.",
                  tr: "era unpair [--force]\n\nTelefonun erişimini iptal eder ve sohbet geçmişini Mac'ten siler."),
        "daemon": tx("era daemon\n\nRuns the service in this window. Ctrl+C stops it.",
                  tr: "era daemon\n\nServisi bu pencerede çalıştırır. Durdurmak için Ctrl+C."),
    ] }

    public func run(_ arguments: [String]) async -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        if let l = home.language { Language.process = l }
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
                Terminal.out(tx("The service was removed. Your settings are still in \(home.root.path).", tr: "Servis kaldırıldı. Ayarların \(home.root.path) içinde duruyor."))
            case "call": return try call(rest)
            case "message": try message(rest)
            case "test-call": return try testCall(rest)
            case "logs": try logs(rest)
            case "screen-access": return MacApp.access()
            case "live-helper": return await LiveWorker.run()
            case "dev-live": return try await DevLive.run(rest)
            case "dev-hands": return try await DevHands.run(rest)
            case "dev-look": try devLook(rest)
            case "dev-phone": return try await DevPhone.run(rest)
            case "dev-screen": return try await DevScreen.run(rest)
            default:
                Terminal.error(tx("Unknown command: \(command). For the commands: era help", tr: "Bilinmeyen komut: \(command). Komutlar için: era help"))
                return Code.error
            }
            return Code.ok
        } catch SocketClient.Failure.notRunning {
            Terminal.error(tx("The Messengera service isn't running. Start it: era install", tr: "Messengera servisi çalışmıyor. Başlatmak için: era install"))
            return Code.notRunning
        } catch SocketClient.Failure.disconnected {
            Terminal.error(tx("The connection to the service was lost.", tr: "Servisle bağlantı koptu."))
            return Code.error
        } catch SocketClient.Failure.refused(let m) {
            Terminal.error(m)
            return Code.error
        } catch let e as EraFailure {
            Terminal.error(e.message)
            return Code.error
        } catch {
            Terminal.error(tx("Error: \(error.localizedDescription)", tr: "Hata: \(error.localizedDescription)"))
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
        guard args.count == 1, ["session", "activity", "request", "wait", "cancel", "takeup", "inbox", "message", "files", "ack", "reload", "starts", "tuning", "usage", "live", "simulator"].contains(args[0]) else {
            return fail(tx("Usage: era plugin session|activity|request|wait|cancel|inbox|message|files|ack|reload|starts|live|simulator", tr: "Kullanım: era plugin session|activity|request|wait|cancel|inbox|message|files|ack|reload|starts|live|simulator"), Code.error)
        }
        guard var input = try? EraJSON.decode(JSONValue.self, from: FileHandle.standardInput.readDataToEndOfFile()), case .object = input else {
            return fail(tx("The input isn't a valid JSON object.", tr: "Girdi geçerli bir JSON nesnesi değil."), Code.error)
        }
        let watch = Self.exitWithParent()
        defer { watch?.cancel() }
        do {
            // The plugin cannot know which process it runs in. We are a child of it.
            if ["session", "activity", "inbox"].contains(args[0]), getppid() > 1 { input["pid"] = .int(Int64(getppid())) }
            let name = "plugin.\(args[0])", handed = try handOver(&input, command: args[0])
            defer { HandedFile.remove(handed, home: home) }
            let r = try args[0] == "wait" ? client.patientCall(name, input) : client.call(name, input)
            Terminal.out(String(decoding: try EraJSON.encode(r), as: UTF8.self))
            return Code.ok
        } catch SocketClient.Failure.notRunning { return fail(tx("The Messengera service isn't running.", tr: "Messengera servisi çalışmıyor."), Code.notRunning) }
        catch SocketClient.Failure.refused(let m) { return fail(m, Code.error) }
        // Not a refusal: the caller may try again when the service is back.
        catch SocketClient.Failure.disconnected { return fail(tx("The connection to the service was lost.", tr: "Servisle bağlantı koptu."), Code.notRunning) }
        catch let e as EraFailure { return fail(e.message, Code.error) }
        catch { return fail("\(error)", Code.error) }
    }

    /// Puts copies in the place of the paths that a session names.
    private func handOver(_ input: inout JSONValue, command: String) throws -> [HandedFile] {
        let key = command == "files" ? "files" : command == "request" ? "images" : ""
        guard case .array(let list)? = input[key], !list.isEmpty else { return [] }
        let paths = list.compactMap(\.string)
        guard paths.count == list.count else { throw EraFailure(tx("File paths have to be text.", tr: "Dosya yolları metin olmalı.")) }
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
    static func exitWithParent() -> (any DispatchSourceProcess)? {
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
        guard o.words.count == 1 else { throw EraFailure(tx("Put the question in quotes: era call \"Shall I publish it?\"", tr: "Soruyu tırnak içinde yaz: era call \"Yayına alayım mı?\"")) }
        var r = RequestInput(sessionId: caller.sessionId, cwd: caller.cwd, kind: .call)
        r.prompt = o.words[0]; r.summary = o["summary"]; r.title = o["title"]; r.detail = o["detail"]
        r.choices = o.all("option").map { .init(label: $0) }
        r.images = o.all("image")
        if let level = o["risk"] {
            guard let risk = Risk(rawValue: level) else { throw EraFailure(tx("--risk has to be low, medium or high.", tr: "--risk low, medium ya da high olmalı.")) }
            r.risk = risk
        }
        let wait: Int64 = try o["wait"].map { s -> Int64 in
            guard let n = Int64(s), (0...86_400).contains(n) else { throw EraFailure(tx("--wait has to be a number of seconds from 0 to 86400.", tr: "--wait 0 ile 86400 arasında bir saniye değeri olmalı.")) }
            return n
        } ?? 1800
        return try ask(r, wait: wait, grace: nil, json: o.has("json"))
    }

    private func testCall(_ args: [String]) throws -> Int32 {
        _ = try Options(args)
        let phone = try client.call("status").decodeStatus()?.phone
        guard phone != nil else { throw EraFailure(tx("No phone is paired. Run this first: era pair", tr: "Eşleşmiş telefon yok. Önce: era pair")) }
        var r = RequestInput(sessionId: Service.localPrefix + "deneme", cwd: tx("Messengera test", tr: "Messengera denemesi"), kind: .call)
        r.title = tx("Test call", tr: "Deneme araması")
        r.summary = tx("This is a test call. If you can hear me, everything works.", tr: "Bu bir deneme araması. Beni duyabiliyorsan her şey çalışıyor demektir.")
        r.prompt = tx("How does the design look, do you like it?", tr: "Tasarım nasıl görünüyor, beğendin mi?")
        r.choices = [.init(id: "1", label: tx("I like it", tr: "Beğendim")), .init(id: "2", label: tx("I don't like it", tr: "Beğenmedim"))]
        Terminal.error(tx("Calling \(phone!.name)…", tr: "\(phone!.name) aranıyor…"))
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
        guard let id = made["requestId"]?.string else { throw EraFailure(tx("The service gave an unexpected answer. After an update, run: era install", tr: "Servis beklenmeyen bir cevap verdi.")) }
        guard wait > 0 else {
            Terminal.out(json ? "{\"requestId\":\"\(id)\"}" : tx("Question sent: \(id)", tr: "Soru gönderildi: \(id)"))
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
        guard let o = r.outcome else { return r.status == "expired" ? tx("Time ran out, no answer.", tr: "Süre doldu, cevap yok.") : tx("No answer. This is not an approval.", tr: "Cevap yok. Bu bir onay değildir.") }
        let words = o.text.map { ": \($0)" } ?? ""
        return switch o.verdict {
        case .allow: tx("Approved\(words)", tr: "Onaylandı\(words)")
        case .deny: tx("Declined\(words)", tr: "Reddedildi\(words)")
        case .instruct: tx("New instruction\(words)", tr: "Yeni talimat\(words)")
        case .answer: tx("Answer: ", tr: "Cevap: ") + (o.choiceLabel ?? o.answers?.values.flatMap { $0 }.joined(separator: ", ") ?? o.text ?? "")
        }
    }

    private func message(_ args: [String]) throws {
        // `--image` is the older name of `--file`.
        let o = try Options(args, values: ["file", "image"]), files = o.all("image") + o.all("file")
        guard o.words.count <= 1, !o.words.isEmpty || !files.isEmpty else { throw EraFailure(tx("Put the message in quotes: era message \"Done\"", tr: "Mesajı tırnak içinde yaz: era message \"Bitti\"")) }
        let c = caller, handed = try handOver(files, cwd: c.cwd, isStrict: true)
        defer { HandedFile.remove(handed, home: home) }
        _ = try client.call("message", JSONValue(encoding: Service.MessageArgs(sessionId: c.sessionId, cwd: c.cwd, text: o.words.first ?? "", files: handed)))
        Terminal.out(tx("Message sent.", tr: "Mesaj gönderildi."))
    }

    // MARK: Pairing

    private func pair(_ args: [String]) async throws {
        let o = try Options(args, values: ["png"], flags: ["force", "url"])
        if let p = try client.call("status").decodeStatus()?.phone, !o.has("force") {
            guard Terminal.isInteractive else { throw EraFailure(tx("\(p.name) is already paired. To replace it, add --force.", tr: "\(p.name) zaten eşleşmiş. Yenisine geçmek için --force ekle.")) }
            guard Terminal.confirm(tx("\(p.name) is already paired. A new pairing disconnects it. Go on?", tr: "\(p.name) zaten eşleşmiş. Yeni eşleştirme onun bağlantısını keser. Devam edilsin mi?"), default: false) else { return }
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
                return Terminal.out(tx("Paired: \(p.name)", tr: "Eşleşti: \(p.name)"))
            }
            if offer.expiresAt - .now < 15_000 {
                offer = try client.call("pair.renew").decode(Service.Offer.self)
                Terminal.out(tx("\nThe code has expired, here's a new one:\n", tr: "\nKodun süresi doldu, yenisi:\n"))
                try show(offer, png: o["png"])
            }
        }
    }

    private func show(_ offer: Service.Offer, png: String?) throws {
        guard let m = QRCode.modules(offer.url) else { throw EraFailure(tx("The QR code couldn't be made.", tr: "QR kod oluşturulamadı.")) }
        if let png {
            guard let d = QRCode.png(m) else { throw EraFailure(tx("The QR code couldn't be made.", tr: "QR kod oluşturulamadı.")) }
            try SafeFile.write(d, to: URL(fileURLWithPath: png))
            Terminal.out(tx("QR code saved: \(png)", tr: "QR kod kaydedildi: \(png)"))
        }
        let width = (m.first?.count ?? 0) + 4
        if Terminal.isInteractive, Terminal.columns < width {
            Terminal.out(tx("The window is too narrow for the QR code. Make it at least \(width) columns wide and run the command again.", tr: "Pencere QR kod için dar. En az \(width) sütun genişliğe getirip komutu yeniden çalıştır."))
        }
        Terminal.out(QRCode.terminal(m))
        Terminal.out(tx("\nOpen Messengera on your phone and scan this code. It works for 10 minutes; don't share it.\nWaiting… (Ctrl+C to cancel)", tr: "\nTelefonda Messengera'yı aç ve bu kodu okut. Kod 10 dakika geçerli; kimseyle paylaşma.\nBekleniyor… (vazgeçmek için Ctrl+C)"))
    }

    private func unpair(_ args: [String]) throws {
        let o = try Options(args, flags: ["force"])
        let status = try client.call("status").decodeStatus()
        guard let p = status?.phone else {
            guard let status, status.link != "none" else { throw EraFailure(tx("No phone is paired.", tr: "Eşleşmiş telefon yok.")) }
            // Only a code that no phone has used yet.
            _ = try client.call("unpair")
            return Terminal.out(tx("The open pairing was cancelled.", tr: "Bekleyen eşleştirme iptal edildi."))
        }
        if !o.has("force") {
            guard Terminal.isInteractive else { throw EraFailure(tx("To confirm, add --force.", tr: "Onay için --force ekle.")) }
            guard Terminal.confirm(tx("Remove the pairing with \(p.name)?", tr: "\(p.name) ile eşleştirme silinsin mi?"), default: false) else { return }
        }
        _ = try client.call("unpair")
        Terminal.out(tx("The pairing was removed.", tr: "Eşleştirme silindi."))
    }

    // MARK: Status

    private func status(_ args: [String]) throws {
        let o = try Options(args, flags: ["json"])
        let raw = try client.call("status")
        if o.has("json") { return Terminal.out(String(decoding: try EraJSON.encode(raw), as: UTF8.self)) }
        guard let s = raw.decodeStatus() else { throw EraFailure(tx("The service gave an unexpected answer. After an update, run: era install", tr: "Servis beklenmeyen bir cevap verdi. Güncelledikten sonra 'era install' çalıştır.")) }
        Terminal.out(Self.text(s))
    }

    static func text(_ s: Service.Status, now: Millis = .now) -> String {
        var l = [tx("Service    running", tr: "Servis     çalışıyor")]
        let link = switch s.link {
        case "connected": tx("connected", tr: "bağlı")
        case "refused": tx("doesn't accept the pairing; pair again: era pair", tr: "eşleştirmeyi kabul etmiyor; 'era pair' ile yeniden eşleştir")
        case "offline": tx("no connection, trying again", tr: "bağlantı yok, yeniden deneniyor")
        default: s.relay == nil ? tx("not set up; run: era setup", tr: "ayarlı değil; çalıştır: era setup") : tx("waiting to be paired; run: era pair", tr: "eşleştirme bekliyor; çalıştır: era pair")
        }
        l.append(tx("Relay      ", tr: "Aktarıcı   ") + link)
        let seen = s.phone.map { $0.online ? tx("connected", tr: "bağlı") : tx("last seen \(Terminal.ago($0.lastSeenAt, now: now))", tr: "son görülme \(Terminal.ago($0.lastSeenAt, now: now))") }
        l.append(tx("Phone      ", tr: "Telefon    ") + (s.phone.map { "\($0.name), \(seen!)" } ?? tx("not paired", tr: "eşleşmemiş")))
        l.append(tx("Push       ", tr: "Bildirim   ") + (s.problem ?? (s.apns ? tx("ready", tr: "hazır") : tx("no key; rings only while the app is open", tr: "anahtar yok; yalnızca uygulama açıkken çalar"))))
        if let p = s.voiceProblem { l.append(tx("Voice      ", tr: "Ses        ") + "\(Doctor.describe(voiceProblem: p))") }
        if s.inCall { l.append(tx("Call       in progress", tr: "Arama      sürüyor")) }
        let sessions = s.sessions.filter { $0.enabled }
        if !sessions.isEmpty {
            l.append(tx("\nChats", tr: "\nSohbetler"))
            for x in sessions {
                l.append("  \(x.name)  (\(x.project))\(x.online ? "" : x.absence == "silent" ? tx(", not responding", tr: ", yanıt vermiyor") : tx(", closed", tr: ", kapalı"))"
                         + (x.mutedUntil.map { tx(", can call again \(Terminal.until($0, now: now))", tr: ", \(Terminal.until($0, now: now)) yeniden arayabilir") } ?? ""))
            }
        }
        let open = s.requests.filter { $0.status == "open" }
        if !open.isEmpty {
            l.append(tx("\nOpen questions", tr: "\nBekleyen sorular"))
            for r in open {
                l.append("  \(r.session): \(r.title)  (\(Terminal.ago(r.createdAt, now: now))"
                         + (r.ringAt.map { $0 > now ? tx(", calls \(Terminal.until($0, now: now))", tr: ", \(Terminal.until($0, now: now)) arayacak") : tx(", next in line", tr: ", sırada") } ?? "") + ")")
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
            Terminal.out("\n" + (bad > 0 ? tx(bad == 1 ? "1 problem." : "\(bad) problems.", tr: "\(bad) sorun var.")
                : open > 0 ? tx("No problems, \(open) \(open == 1 ? "warning" : "warnings").", tr: "Sorun yok, \(open) uyarı var.") : tx("Everything is ready.", tr: "Her şey hazır.")))
        }
        return found.contains { $0.mark == .failed } ? Code.error : Code.ok
    }

    private func logs(_ args: [String]) throws {
        var lines = "100", follow = false, i = 0
        while i < args.count {
            switch args[i] {
            case "-f": follow = true
            case "-n" where i + 1 < args.count && Int(args[i + 1]) != nil: lines = args[i + 1]; i += 1
            default: throw EraFailure(tx("Usage: ", tr: "Kullanım: ") + Self.commandHelp["logs"]!)
            }
            i += 1
        }
        guard FileManager.default.fileExists(atPath: home.log.path) else { throw EraFailure(tx("There's no log yet. The service writes it once it runs: era install", tr: "Henüz günlük yok.")) }
        let tail = ["/usr/bin/tail", "-n", lines] + (follow ? ["-F"] : []) + [home.log.path]
        var argv = tail.map { strdup($0) } + [nil]
        execv(tail[0], &argv)
        throw EraFailure(tx("The log couldn't be opened: \(home.log.path)", tr: "Günlük açılamadı: \(home.log.path)"))
    }

    // MARK: Service

    private func install(_ args: [String]) async throws {
        _ = try Options(args)
        guard let program = Bundle.main.executableURL else { throw EraFailure(tx("The program couldn't find itself on the disk.", tr: "Programın yeri bulunamadı.")) }
        try await LaunchAgent(home: home).install(program: program)
        for _ in 0..<20 where !client.isRunning { try await Task.sleep(for: .milliseconds(250)) }
        guard client.isRunning else { throw EraFailure(tx("The service was installed but doesn't answer. Take a look: era doctor, era logs", tr: "Servis kuruldu ama cevap vermiyor. Bak: era doctor, era logs")) }
        Terminal.out(tx("The service is installed and running. It starts with your Mac.", tr: "Servis kuruldu ve çalışıyor. Mac açılınca kendiliğinden başlar."))
        if Tools.find("era", configured: nil) == nil {
            Terminal.out(tx("To use the command from anywhere:\n  mkdir -p ~/.local/bin && ln -sf \(home.binary.path) ~/.local/bin/era", tr: "Komutu her yerden kullanmak için:\n  mkdir -p ~/.local/bin && ln -sf \(home.binary.path) ~/.local/bin/era"))
        }
        if try SettingsStore(home: home).load().0.relay == nil { Terminal.out(tx("Next step: era setup", tr: "Sıradaki adım: era setup")) }
    }
}
