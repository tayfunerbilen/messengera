import EraCore
import Foundation

struct Doctor {
    enum Mark: String, Codable { case ok, warning, failed }
    struct Finding: Codable { var mark: Mark; var name: String; var note: String }

    let home: EraHome

    static func isHealthy(_ relay: String) async -> Bool {
        guard let u = URL(string: relay + "/healthz") else { return false }
        var r = URLRequest(url: u)
        r.timeoutInterval = 8
        guard let (d, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200 else { return false }
        return (try? EraJSON.decode(JSONValue.self, from: d))?["ok"] == .bool(true)
    }

    func run() async -> [Finding] {
        let settings: (EraConfig, EraSecrets)
        do { settings = try SettingsStore(home: home).load() }
        catch { return [Finding(mark: .failed, name: "Ayarlar", note: "\(error)")] }
        let (config, secrets) = settings
        let status = (try? SocketClient(path: home.socket.path).call("status"))?.decodeStatus()

        var out: [Finding] = []
        func add(_ mark: Mark, _ name: String, _ note: String) { out.append(Finding(mark: mark, name: name, note: note)) }

        if let status { add(.ok, "Servis", "çalışıyor (pid \(status.pid))") }
        else { add(.failed, "Servis", "çalışmıyor. Başlat: era install") }
        if FileManager.default.fileExists(atPath: home.binary.path) {
            if Signing.signer(of: home.binary) != nil { add(.ok, "İmza", "kalıcı; macOS izinleri güncellemelerde korunur") }
            else { add(.warning, "İmza", "geçici; macOS izinleri her güncellemede yeniden sorabilir. Xcode'da Apple hesabınla bir geliştirici sertifikası oluştur, sonra çalıştır: era install") }
        }

        if let relay = config.relay {
            if await Self.isHealthy(relay) { add(.ok, "Aktarıcı", relay) } else { add(.failed, "Aktarıcı", "\(relay) cevap vermiyor") }
            if relay.hasPrefix("http://"), !["localhost", "127.0.0.1"].contains(URL(string: relay)?.host ?? "") {
                add(.warning, "Aktarıcı", "https kullanmıyor; içerik yine şifreli ama telefonun erişim kodu ağda açık gider")
            }
            switch status?.link {
            case "refused"?: add(.failed, "Bağlantı", "aktarıcı bu eşleştirmeyi kabul etmiyor. Yeniden eşleştir: era pair")
            case "offline"?: add(.warning, "Bağlantı", "servis aktarıcıya şu an bağlı değil, yeniden deniyor")
            default: break
            }
        } else { add(.failed, "Aktarıcı", "ayarlı değil. Çalıştır: era setup") }

        if let p = status?.phone {
            add(.ok, "Telefon", "\(p.name), \(p.online ? "şu an bağlı" : "son görülme \(Terminal.ago(p.lastSeenAt))")")
        } else { add(status == nil ? .warning : .failed, "Telefon", status == nil ? "servis çalışmadığı için bakılamadı" : "eşleşmemiş. Çalıştır: era pair") }

        if let pem = secrets.apnsKey, config.apnsKeyId != nil, config.apnsTeamId != nil {
            if (try? APNsClient.parseKey(pem)) == nil { add(.failed, "Bildirim anahtarı", "okunamıyor. Çalıştır: era setup") }
            else if let problem = status?.problem { add(.warning, "Bildirim anahtarı", "kayıtlı ama son gönderimde sorun oldu: \(problem)") }
            else if let p = status?.phone, !p.canBePushed { add(.warning, "Bildirim anahtarı", "kayıtlı ama telefon arama adresini henüz bildirmedi; uygulamayı telefonda bir kez aç") }
            else { add(.ok, "Bildirim anahtarı", "kayıtlı (\(config.apnsKeyId!))") }
        } else { add(.warning, "Bildirim anahtarı", "yok; telefon yalnızca uygulama açıkken çalar. Eklemek için: era setup") }

        if let w = Tools.whisper(configured: config.whisperPath) { add(.ok, "whisper-cli", w) }
        else { add(.failed, "whisper-cli", "bulunamadı. Kur: brew install whisper-cpp") }
        if let f = Tools.ffmpeg() { add(.ok, "ffmpeg", f) }
        else { add(.warning, "ffmpeg", "yok; telefona webm, mkv, avi ya da ogg gönderilemez. Kur: brew install ffmpeg") }

        let model = config.modelPath.map { URL(fileURLWithPath: $0) } ?? home.model
        if !FileManager.default.fileExists(atPath: model.path) { add(.failed, "Whisper modeli", "yok. İndir: era setup") }
        else if (try? WhisperModel.sha256(of: model)) == WhisperModel.checksum { add(.ok, "Whisper modeli", "sağlam") }
        else { add(.failed, "Whisper modeli", "dosya bozuk ya da farklı bir model: \(model.path)") }

        if let p = status?.voiceProblem { add(.warning, "Sesli cevap", Self.describe(voiceProblem: p)) }

        if let c = Tools.claude(configured: config.claudePath) {
            let version = await Tools.run(c, ["--version"], timeout: 10)
            let v = String(decoding: version.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            // Documented: 0 when logged in, 1 when not. The output holds account details, so it is not shown.
            let login = await Tools.run(c, ["auth", "status"], timeout: 15).status
            if login == 0 {
                switch await Self.canAnswer(claude: c, model: config.voice(home: home).claudeModel) {
                case true?: add(.ok, "Claude", "\(v), giriş yapılmış")
                case false?: add(.failed, "Claude", "\(v), soruya cevap veremiyor; aramalarda söylediklerin anlaşılmaz. Girişi yenile: claude auth login")
                case nil: add(.warning, "Claude", "\(v), giriş yapılmış ama deneme sorusuna zamanında cevap gelmedi")
                }
            }
            else if login == 1 { add(.failed, "Claude", "\(v), giriş yapılmamış. Çalıştır: claude auth login") }
            else { add(.warning, "Claude", "\(v), giriş durumu okunamadı") }

            let list = await Tools.run(c, ["plugin", "list", "--json"], timeout: 15)
            if list.status != 0 { add(.warning, "Claude eklentisi", "liste okunamadı") }
            else if Self.hasPlugin(list.out) { add(.ok, "Claude eklentisi", "kurulu") }
            else { add(.failed, "Claude eklentisi", "kurulu değil. Kur: claude plugin marketplace add <proje klasörü> && claude plugin install callme@era-messenger") }
        } else { add(.failed, "Claude", "claude komutu bulunamadı") }
        return out
    }

    /// `p` comes from the conversation, such as "interpreter: login". The log has it as it is.
    static func describe(voiceProblem p: String) -> String {
        if p.hasSuffix("login") { return "son aramada söylediğin anlaşılamadı, çünkü Claude girişi geçersiz. Yenile: claude auth login" }
        return p.hasPrefix("transcriber") ? "son aramada sesin yazıya dökülemedi. Ayrıntı: era logs" : "son aramada söylediğin yorumlanamadı. Ayrıntı: era logs"
    }

    /// `auth status` only looks at the stored login, which may have expired. One short turn, with the options that calls use, tells.
    /// nil: no usable answer in time.
    static func canAnswer(claude: String, model: String) async -> Bool? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("era-doctor-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let o = await Tools.run(claude, ["-p", "Say ok.", "--output-format", "json", "--model", model, "--effort", "low", "--tools", "", "--setting-sources", "project",
                                         "--strict-mcp-config", "--no-session-persistence", "--disable-slash-commands", "--system-prompt", "Answer with one word."],
                                folder: folder, timeout: 20)
        guard !o.timedOut, let isError = (try? EraJSON.decode(JSONValue.self, from: o.out))?["is_error"] else { return nil }
        return isError != .bool(true)
    }

    static let pluginName = "callme"

    /// Looks for an enabled plugin called `callme` or `callme@…` in `claude plugin list --json`.
    static func hasPlugin(_ json: Data) -> Bool {
        guard let v = try? EraJSON.decode(JSONValue.self, from: json) else { return false }
        func search(_ v: JSONValue) -> Bool {
            switch v {
            case .array(let a): return a.contains(where: search)
            case .object(let o):
                let id = (o["id"] ?? o["name"])?.string ?? ""
                if id == pluginName || id.hasPrefix(pluginName + "@") { return o["enabled"] != .bool(false) }
                return o.values.contains(where: search)
            default: return false
            }
        }
        return search(v)
    }
}

extension JSONValue {
    func decodeStatus() -> Service.Status? { try? decode(Service.Status.self) }
}
