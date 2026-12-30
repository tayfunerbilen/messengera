import EraCore
import Foundation

/// `era setup`: asks, or takes everything from options.
struct Setup {
    let home: EraHome
    let client: SocketClient

    func run(_ args: [String]) async throws {
        let o = try Options(args, values: ["relay", "relay-secret-file", "apns-key-file", "apns-key-id", "apns-team-id", "mac-name", "model-file"],
                            flags: ["download-model"])
        guard o.words.isEmpty else { throw EraFailure("Beklenmeyen değer: \(o.words[0]). Parolalar komut satırına yazılmaz.") }
        try home.prepare()
        let isAsking = args.isEmpty
        if isAsking, !Terminal.isInteractive { throw EraFailure("Sorulara cevap verilemiyor. Seçenekler için: era setup --help") }
        let (config, secrets) = try SettingsStore(home: home).load()

        var c = SetupChange()
        if isAsking { try await askRelay(&c, config, secrets); try askKey(&c, config, secrets) }
        else { try read(o, &c) }
        if c != SetupChange() { try save(c); Terminal.out("Ayarlar kaydedildi.") }
        if !isAsking, let relay = c.relay, await !Doctor.isHealthy(relay) { Terminal.error("Uyarı: \(relay) şu an cevap vermiyor.") }

        if let f = o["model-file"] { try useModel(URL(fileURLWithPath: (f as NSString).expandingTildeInPath)) }
        else if isAsking || o.has("download-model") { try await model(ask: isAsking) }

        if Tools.whisper(configured: config.whisperPath) == nil { Terminal.out("Ses tanıma için whisper.cpp gerekiyor: brew install whisper-cpp") }
        if isAsking {
            Terminal.out("\n" + (client.isRunning ? "Sıradaki adım: era pair" : "Sıradaki adımlar: era install, sonra era pair"))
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
            guard let origin = SetupChange.relayOrigin(r) else { throw EraFailure("Aktarıcı adresi geçersiz: \(r)") }
            c.relay = origin
        }
        if let f = o["relay-secret-file"] { c.relaySecret = try Self.checkedSecret(try text(f)) }
        if let f = o["apns-key-file"] { try useKey(f, id: o["apns-key-id"], &c) }
        else { c.apnsKeyId = try o["apns-key-id"].map(Self.appleId) }
        c.apnsTeamId = try o["apns-team-id"].map(Self.appleId)
        c.macName = o["mac-name"]
        if c.apnsKey != nil, c.apnsTeamId == nil, try SettingsStore(home: home).load().0.apnsTeamId == nil {
            throw EraFailure("--apns-team-id de gerekli.")
        }
    }

    private func text(_ path: String) throws -> String {
        let p = (path as NSString).expandingTildeInPath
        guard let s = try? String(contentsOfFile: p, encoding: .utf8) else { throw EraFailure("Dosya okunamadı: \(path)") }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func checkedSecret(_ s: String) throws -> String {
        guard s.count >= 24, !s.contains(where: \.isWhitespace) else { throw EraFailure("Aktarıcı parolası en az 24 karakter olmalı ve boşluk içermemeli.") }
        return s
    }
    static func appleId(_ s: String) throws -> String {
        let t = s.trimmingCharacters(in: .whitespaces).uppercased()
        guard t.count == 10, t.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { throw EraFailure("Kimlik 10 harf ve rakamdan oluşmalı: \(s)") }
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
        guard let id = try id.map(Self.appleId) ?? Self.keyId(fromFile: path) else { throw EraFailure("Anahtar kimliği dosya adından anlaşılamadı; --apns-key-id ile ver.") }
        c.apnsKey = pem
        c.apnsKeyId = id
    }

    // MARK: Questions

    private func askRelay(_ c: inout SetupChange, _ config: EraConfig, _ secrets: EraSecrets) async throws {
        Terminal.out("Aktarıcı, telefonunla Mac'in arasında şifreli mesajları taşıyan kendi sunucun.\n")
        while true {
            guard let a = Terminal.ask("Aktarıcı adresi", default: config.relay) else { throw EraFailure("Kurulum yarıda bırakıldı.") }
            guard let origin = SetupChange.relayOrigin(a) else { Terminal.out("Bu geçerli bir adres değil."); continue }
            if await !Doctor.isHealthy(origin), !Terminal.confirm("\(origin) cevap vermiyor. Yine de kaydedilsin mi?", default: false) { continue }
            c.relay = origin
            break
        }
        let hasSecret = secrets.relaySecret != nil
        while true {
            guard let s = Terminal.secret("Aktarıcı parolası (yazarken görünmez\(hasSecret ? ", değiştirmemek için Enter" : ""))") else {
                if hasSecret { return }
                Terminal.out("Parola gerekli; sunucudaki ERA_RELAY_SECRET değeri.")
                if feof(stdin) != 0 { throw EraFailure("Kurulum yarıda bırakıldı.") }
                continue
            }
            do { c.relaySecret = try Self.checkedSecret(s); return } catch { Terminal.out("\(error)") }
        }
    }

    private func askKey(_ c: inout SetupChange, _ config: EraConfig, _ secrets: EraSecrets) throws {
        Terminal.out("\nTelefonun kilitliyken de çalması için Apple Developer hesabından bir APNs anahtarı (.p8) gerekiyor.")
        while true {
            let q = secrets.apnsKey == nil ? "Anahtar dosyasının yolu (sonraya bırakmak için Enter)" : "Yeni anahtar dosyasının yolu (değiştirmemek için Enter)"
            guard let path = Terminal.ask(q)?.trimmingCharacters(in: CharacterSet(charactersIn: "'\" ")), !path.isEmpty else { return }
            do {
                // A path dragged into the terminal has escaped spaces.
                let file = path.replacingOccurrences(of: "\\ ", with: " ")
                _ = try APNsClient.parseKey(text(file))
                try useKey(file, id: Self.keyId(fromFile: file) ?? Terminal.ask("Anahtar kimliği (Key ID)", default: config.apnsKeyId), &c)
                while c.apnsTeamId == nil {
                    guard let t = Terminal.ask("Takım kimliği (Team ID)", default: config.apnsTeamId) else { throw EraFailure("Kurulum yarıda bırakıldı.") }
                    do { c.apnsTeamId = try Self.appleId(t) } catch { Terminal.out("\(error)") }
                }
                return
            } catch let e as EraFailure { Terminal.out(e.message) }
        }
    }

    // MARK: Model

    private func model(ask: Bool) async throws {
        if FileManager.default.fileExists(atPath: home.model.path) {
            Terminal.out("Ses modeli denetleniyor…")
            if try WhisperModel.sha256(of: home.model) == WhisperModel.checksum { return Terminal.out("Ses modeli hazır.") }
            Terminal.out("Ses modeli bozuk; yeniden indirilmesi gerekiyor.")
        }
        guard !ask || Terminal.confirm("\nSesini yazıya döken model indirilsin mi? (1,6 GB, bir kez)", default: true) else {
            return Terminal.out("Model olmadan aramalarda sesin anlaşılamaz. Sonra indirmek için: era setup --download-model")
        }
        let meter = Meter()
        try await WhisperModel.download(to: home.model) { have, total in
            if let line = meter.line(have, total) { Terminal.progress(line) }
        }
        Terminal.progress("")
        Terminal.out("Ses modeli indirildi ve doğrulandı.")
    }

    private func useModel(_ file: URL) throws {
        guard FileManager.default.fileExists(atPath: file.path) else { throw EraFailure("Dosya bulunamadı: \(file.path)") }
        guard try WhisperModel.sha256(of: file) == WhisperModel.checksum else { throw EraFailure("Bu dosya beklenen model değil (ggml-large-v3-turbo.bin).") }
        if file.standardizedFileURL != home.model.standardizedFileURL {
            try? FileManager.default.removeItem(at: home.model)
            try FileManager.default.copyItem(at: file, to: home.model)
        }
        Terminal.out("Ses modeli hazır.")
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
            guard total > 0 else { return "İndiriliyor  \(Terminal.size(have))" }
            let done = Double(have) / Double(total), cells = 24
            let bar = String(repeating: "█", count: Int(done * Double(cells))).padding(toLength: cells, withPad: "░", startingAt: 0)
            let speed = Double(have - begin.bytes) / max(now.timeIntervalSince(begin.at), 0.1)
            let rest = speed > 0 ? Int(Double(total - have) / speed) : 0
            let time = speed <= 0 || have == total ? "" : rest >= 60 ? "  \(rest / 60) dk kaldı" : "  \(rest) sn kaldı"
            return "\(bar) %\(Int(done * 100))  \(Terminal.size(have)) / \(Terminal.size(total))\(time)"
        }
    }
}
