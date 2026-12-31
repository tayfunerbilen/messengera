import EraCore
import Foundation

/// `era setup`: asks, or takes everything from options.
struct Setup {
    let home: EraHome
    let client: SocketClient

    func run(_ args: [String]) async throws {
        let o = try Options(args, values: ["relay", "relay-secret-file", "apns-key-file", "apns-key-id", "apns-team-id", "mac-name", "model-file"],
                            flags: ["download-model"])
        guard o.words.isEmpty else { throw EraFailure(tx("Unexpected value: \(o.words[0]). Passwords don't go on the command line.", tr: "Beklenmeyen değer: \(o.words[0]). Parolalar komut satırına yazılmaz.")) }
        try home.prepare()
        let isAsking = args.isEmpty
        if isAsking, !Terminal.isInteractive { throw EraFailure(tx("There's nobody here to answer the questions. To set it up with options instead: era setup --help", tr: "Sorulara cevap verilemiyor. Seçenekler için: era setup --help")) }
        let (config, secrets) = try SettingsStore(home: home).load()

        var c = SetupChange()
        if isAsking { try await askRelay(&c, config, secrets); try askKey(&c, config, secrets) }
        else { try read(o, &c) }
        if c != SetupChange() { try save(c); Terminal.out(tx("Settings saved.", tr: "Ayarlar kaydedildi.")) }
        if !isAsking, let relay = c.relay, await !Doctor.isHealthy(relay) { Terminal.error(tx("Warning: \(relay) doesn't answer right now.", tr: "Uyarı: \(relay) şu an cevap vermiyor.")) }

        if let f = o["model-file"] { try useModel(URL(fileURLWithPath: (f as NSString).expandingTildeInPath)) }
        else if isAsking || o.has("download-model") { try await model(ask: isAsking) }

        if Tools.whisper(configured: config.whisperPath) == nil { Terminal.out(tx("whisper.cpp is needed to understand your voice. Install it: brew install whisper-cpp", tr: "Ses tanıma için whisper.cpp gerekiyor: brew install whisper-cpp")) }
        if isAsking {
            Terminal.out("\n" + (client.isRunning ? tx("Next step: era pair", tr: "Sıradaki adım: era pair") : tx("Next steps: era install, then era pair", tr: "Sıradaki adımlar: era install, sonra era pair")))
        }
    }

    private func save(_ c: SetupChange) throws {
        do { _ = try client.call("setup", JSONValue(encoding: c)) }
        catch SocketClient.Failure.notRunning {
            // No service, so nobody else writes these files.
            let store = SettingsStore(home: home)
            var (config, secrets) = try store.load()
            c.apply(to: &config, &secrets)
            try store.save(config)
            try store.save(secrets)
        }
    }

    // MARK: Options

    private func read(_ o: Options, _ c: inout SetupChange) throws {
        if let r = o["relay"] {
            guard let origin = SetupChange.relayOrigin(r) else { throw EraFailure(tx("This isn't a valid relay address: \(r). It looks like https://era.example.com", tr: "Aktarıcı adresi geçersiz: \(r)")) }
            c.relay = origin
        }
        if let f = o["relay-secret-file"] { c.relaySecret = try Self.checkedSecret(try text(f)) }
        if let f = o["apns-key-file"] { try useKey(f, id: o["apns-key-id"], &c) }
        else { c.apnsKeyId = try o["apns-key-id"].map(Self.appleId) }
        c.apnsTeamId = try o["apns-team-id"].map(Self.appleId)
        c.macName = o["mac-name"]
        if c.apnsKey != nil, c.apnsTeamId == nil, try SettingsStore(home: home).load().0.apnsTeamId == nil {
            throw EraFailure(tx("--apns-team-id is needed too.", tr: "--apns-team-id de gerekli."))
        }
    }

    private func text(_ path: String) throws -> String {
        let p = (path as NSString).expandingTildeInPath
        guard let s = try? String(contentsOfFile: p, encoding: .utf8) else { throw EraFailure(tx("The file can't be read: \(path)", tr: "Dosya okunamadı: \(path)")) }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func checkedSecret(_ s: String) throws -> String {
        guard s.count >= 24, !s.contains(where: \.isWhitespace) else { throw EraFailure(tx("The relay password needs at least 24 characters and no spaces.", tr: "Aktarıcı parolası en az 24 karakter olmalı ve boşluk içermemeli.")) }
        return s
    }
    static func appleId(_ s: String) throws -> String {
        let t = s.trimmingCharacters(in: .whitespaces).uppercased()
        guard t.count == 10, t.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { throw EraFailure(tx("The id has to be 10 letters and digits: \(s)", tr: "Kimlik 10 harf ve rakamdan oluşmalı: \(s)")) }
        return t
    }
    /// Apple names the file AuthKey_<id>.p8.
    static func keyId(fromFile path: String) -> String? {
        let n = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return n.hasPrefix("AuthKey_") ? try? appleId(String(n.dropFirst(8).prefix(10))) : nil
    }

    private func useKey(_ path: String, id: String?, _ c: inout SetupChange) throws {
        let pem = try text(path)
        _ = try APNsClient.parseKey(pem)
        guard let id = try id.map(Self.appleId) ?? Self.keyId(fromFile: path) else { throw EraFailure(tx("The file name doesn't tell the key id. Give it with --apns-key-id.", tr: "Anahtar kimliği dosya adından anlaşılamadı; --apns-key-id ile ver.")) }
        c.apnsKey = pem
        c.apnsKeyId = id
    }

    // MARK: Questions

    private func askRelay(_ c: inout SetupChange, _ config: EraConfig, _ secrets: EraSecrets) async throws {
        Terminal.out(tx("The relay is a server of your own that carries encrypted messages between your phone and your Mac. If you don't have one yet, see relay/ in the project.\n", tr: "Aktarıcı, telefonunla Mac'in arasında şifreli mesajları taşıyan kendi sunucun.\n"))
        while true {
            guard let a = Terminal.ask(tx("Relay address", tr: "Aktarıcı adresi"), default: config.relay) else { throw EraFailure(tx("Setup was left unfinished. To start again: era setup", tr: "Kurulum yarıda bırakıldı.")) }
            guard let origin = SetupChange.relayOrigin(a) else { Terminal.out(tx("That isn't a valid address. It looks like https://era.example.com", tr: "Bu geçerli bir adres değil.")); continue }
            if await !Doctor.isHealthy(origin), !Terminal.confirm(tx("\(origin) doesn't answer. Save it anyway?", tr: "\(origin) cevap vermiyor. Yine de kaydedilsin mi?"), default: false) { continue }
            c.relay = origin
            break
        }
        let hasSecret = secrets.relaySecret != nil
        while true {
            guard let s = Terminal.secret(tx("Relay password (hidden while you type\(hasSecret ? ", Enter to keep it" : ""))", tr: "Aktarıcı parolası (yazarken görünmez\(hasSecret ? ", değiştirmemek için Enter" : ""))")) else {
                if hasSecret { return }
                Terminal.out(tx("The password is needed. It's the value of ERA_RELAY_SECRET on the server.", tr: "Parola gerekli; sunucudaki ERA_RELAY_SECRET değeri."))
                if feof(stdin) != 0 { throw EraFailure(tx("Setup was left unfinished. To start again: era setup", tr: "Kurulum yarıda bırakıldı.")) }
                continue
            }
            do { c.relaySecret = try Self.checkedSecret(s); return } catch { Terminal.out("\(error)") }
        }
    }

    private func askKey(_ c: inout SetupChange, _ config: EraConfig, _ secrets: EraSecrets) throws {
        Terminal.out(tx("\nTo ring while the phone is locked, an APNs key (.p8) from your Apple Developer account is needed.", tr: "\nTelefonun kilitliyken de çalması için Apple Developer hesabından bir APNs anahtarı (.p8) gerekiyor."))
        while true {
            let q = secrets.apnsKey == nil ? tx("Path of the key file (Enter to do this later)", tr: "Anahtar dosyasının yolu (sonraya bırakmak için Enter)")
                : tx("Path of a new key file (Enter to keep the current one)", tr: "Yeni anahtar dosyasının yolu (değiştirmemek için Enter)")
            guard let path = Terminal.ask(q)?.trimmingCharacters(in: CharacterSet(charactersIn: "'\" ")), !path.isEmpty else { return }
            do {
                // A path dragged into the terminal has escaped spaces.
                let file = path.replacingOccurrences(of: "\\ ", with: " ")
                _ = try APNsClient.parseKey(text(file))
                try useKey(file, id: Self.keyId(fromFile: file) ?? Terminal.ask(tx("Key ID", tr: "Anahtar kimliği (Key ID)"), default: config.apnsKeyId), &c)
                while c.apnsTeamId == nil {
                    guard let t = Terminal.ask(tx("Team ID", tr: "Takım kimliği (Team ID)"), default: config.apnsTeamId) else { throw EraFailure(tx("Setup was left unfinished. To start again: era setup", tr: "Kurulum yarıda bırakıldı.")) }
                    do { c.apnsTeamId = try Self.appleId(t) } catch { Terminal.out("\(error)") }
                }
                return
            } catch let e as EraFailure { Terminal.out(e.message) }
        }
    }

    // MARK: Model

    private func model(ask: Bool) async throws {
        if FileManager.default.fileExists(atPath: home.model.path) {
            Terminal.out(tx("Checking the speech model…", tr: "Ses modeli denetleniyor…"))
            if try WhisperModel.sha256(of: home.model) == WhisperModel.checksum { return Terminal.out(tx("The speech model is ready.", tr: "Ses modeli hazır.")) }
            Terminal.out(tx("The speech model is damaged and has to be downloaded again.", tr: "Ses modeli bozuk; yeniden indirilmesi gerekiyor."))
        }
        guard !ask || Terminal.confirm(tx("\nDownload the model that turns your voice into text? (1.6 GB, once)", tr: "\nSesini yazıya döken model indirilsin mi? (1,6 GB, bir kez)"), default: true) else {
            return Terminal.out(tx("Without the model your voice can't be understood in calls. To download it later: era setup --download-model", tr: "Model olmadan aramalarda sesin anlaşılamaz. Sonra indirmek için: era setup --download-model"))
        }
        let meter = Meter()
        try await WhisperModel.download(to: home.model) { have, total in
            if let line = meter.line(have, total) { Terminal.progress(line) }
        }
        Terminal.progress("")
        Terminal.out(tx("The speech model was downloaded and checked.", tr: "Ses modeli indirildi ve doğrulandı."))
    }

    private func useModel(_ file: URL) throws {
        guard FileManager.default.fileExists(atPath: file.path) else { throw EraFailure(tx("The file wasn't found: \(file.path)", tr: "Dosya bulunamadı: \(file.path)")) }
        guard try WhisperModel.sha256(of: file) == WhisperModel.checksum else { throw EraFailure(tx("This isn't the expected model (ggml-large-v3-turbo.bin).", tr: "Bu dosya beklenen model değil (ggml-large-v3-turbo.bin).")) }
        if file.standardizedFileURL != home.model.standardizedFileURL {
            try? FileManager.default.removeItem(at: home.model)
            try FileManager.default.copyItem(at: file, to: home.model)
        }
        Terminal.out(tx("The speech model is ready.", tr: "Ses modeli hazır."))
    }

    /// Text of the progress line, at most five times a second.
    final class Meter: @unchecked Sendable {
        private var start: (at: Date, bytes: Int64)?
        private var last = Date.distantPast
        func line(_ have: Int64, _ total: Int64, now: Date = Date()) -> String? {
            let begin = start ?? (now, have)
            start = begin
            guard now.timeIntervalSince(last) >= 0.2 || have == total else { return nil }
            last = now
            guard total > 0 else { return tx("Downloading  \(Terminal.size(have))", tr: "İndiriliyor  \(Terminal.size(have))") }
            let done = Double(have) / Double(total), cells = 24
            let bar = String(repeating: "█", count: Int(done * Double(cells))).padding(toLength: cells, withPad: "░", startingAt: 0)
            let speed = Double(have - begin.bytes) / max(now.timeIntervalSince(begin.at), 0.1)
            let rest = speed > 0 ? Int(Double(total - have) / speed) : 0
            let time = speed <= 0 || have == total ? "" : "  " + (rest >= 60 ? tx("\(rest / 60) min left", tr: "\(rest / 60) dk kaldı") : tx("\(rest) s left", tr: "\(rest) sn kaldı"))
            let percent = Int(done * 100)
            return "\(bar) \(tx("\(percent)%", tr: "%\(percent)"))  \(Terminal.size(have)) / \(Terminal.size(total))\(time)"
        }
    }
}
