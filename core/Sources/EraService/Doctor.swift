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
        catch { return [Finding(mark: .failed, name: tx("Settings", tr: "Ayarlar"), note: "\(error)")] }
        let (config, secrets) = settings
        let status = (try? SocketClient(path: home.socket.path).call("status"))?.decodeStatus()

        var out: [Finding] = []
        func add(_ mark: Mark, _ name: String, _ note: String) { out.append(Finding(mark: mark, name: name, note: note)) }

        if let status { add(.ok, tx("Service", tr: "Servis"), tx("running (pid \(status.pid))", tr: "çalışıyor (pid \(status.pid))")) }
        else { add(.failed, tx("Service", tr: "Servis"), tx("not running. Start it: era install", tr: "çalışmıyor. Başlat: era install")) }
        if FileManager.default.fileExists(atPath: home.binary.path) {
            if Signing.signer(of: home.binary) != nil { add(.ok, tx("Signature", tr: "İmza"), tx("permanent; macOS keeps its permissions across updates", tr: "kalıcı; macOS izinleri güncellemelerde korunur")) }
            else { add(.warning, tx("Signature", tr: "İmza"), tx("temporary; macOS may ask for permissions again after every update. Create a developer certificate in Xcode with your Apple account, then run: era install", tr: "geçici; macOS izinleri her güncellemede yeniden sorabilir. Xcode'da Apple hesabınla bir geliştirici sertifikası oluştur, sonra çalıştır: era install")) }
        }

        if let relay = config.relay {
            if await Self.isHealthy(relay) { add(.ok, tx("Relay", tr: "Aktarıcı"), relay) } else { add(.failed, tx("Relay", tr: "Aktarıcı"), tx("\(relay) doesn't answer. Check that the relay is running and the address is right: era setup", tr: "\(relay) cevap vermiyor")) }
            if relay.hasPrefix("http://"), !["localhost", "127.0.0.1"].contains(URL(string: relay)?.host ?? "") {
                add(.warning, tx("Relay", tr: "Aktarıcı"), tx("doesn't use https; the content is still encrypted, but the phone's access code crosses the network in the clear", tr: "https kullanmıyor; içerik yine şifreli ama telefonun erişim kodu ağda açık gider"))
            }
            switch status?.link {
            case "refused"?: add(.failed, tx("Connection", tr: "Bağlantı"), tx("the relay doesn't accept this pairing. Pair again: era pair", tr: "aktarıcı bu eşleştirmeyi kabul etmiyor. Yeniden eşleştir: era pair"))
            case "offline"?: add(.warning, tx("Connection", tr: "Bağlantı"), tx("the service isn't connected to the relay right now, it keeps trying", tr: "servis aktarıcıya şu an bağlı değil, yeniden deniyor"))
            default: break
            }
        } else { add(.failed, tx("Relay", tr: "Aktarıcı"), tx("not set up. Run: era setup", tr: "ayarlı değil. Çalıştır: era setup")) }

        if let p = status?.phone {
            add(.ok, tx("Phone", tr: "Telefon"), "\(p.name), \(p.online ? tx("connected right now", tr: "şu an bağlı") : tx("last seen \(Terminal.ago(p.lastSeenAt))", tr: "son görülme \(Terminal.ago(p.lastSeenAt))"))")
        } else { add(status == nil ? .warning : .failed, tx("Phone", tr: "Telefon"), status == nil ? tx("can't tell while the service isn't running", tr: "servis çalışmadığı için bakılamadı") : tx("not paired. Run: era pair", tr: "eşleşmemiş. Çalıştır: era pair")) }

        if let pem = secrets.apnsKey, config.apnsKeyId != nil, config.apnsTeamId != nil {
            if (try? APNsClient.parseKey(pem)) == nil { add(.failed, tx("Push key", tr: "Bildirim anahtarı"), tx("can't be read. Run: era setup", tr: "okunamıyor. Çalıştır: era setup")) }
            else if let problem = status?.problem { add(.warning, tx("Push key", tr: "Bildirim anahtarı"), tx("saved, but the last push had a problem: \(problem)", tr: "kayıtlı ama son gönderimde sorun oldu: \(problem)")) }
            else if let p = status?.phone, !p.canBePushed { add(.warning, tx("Push key", tr: "Bildirim anahtarı"), tx("saved, but the phone hasn't sent its address for calls yet; open the app on the phone once", tr: "kayıtlı ama telefon arama adresini henüz bildirmedi; uygulamayı telefonda bir kez aç")) }
            else { add(.ok, tx("Push key", tr: "Bildirim anahtarı"), tx("saved (\(config.apnsKeyId!))", tr: "kayıtlı (\(config.apnsKeyId!))")) }
        } else { add(.warning, tx("Push key", tr: "Bildirim anahtarı"), tx("missing; the phone only rings while the app is open. Add one: era setup", tr: "yok; telefon yalnızca uygulama açıkken çalar. Eklemek için: era setup")) }

        if let w = Tools.whisper(configured: config.whisperPath) { add(.ok, "whisper-cli", w) }
        else { add(.failed, "whisper-cli", tx("not found. Install it: brew install whisper-cpp", tr: "bulunamadı. Kur: brew install whisper-cpp")) }
        if let f = Tools.ffmpeg() { add(.ok, "ffmpeg", f) }
        else { add(.warning, "ffmpeg", tx("missing; webm, mkv, avi and ogg files can't be sent to the phone. Install it: brew install ffmpeg", tr: "yok; telefona webm, mkv, avi ya da ogg gönderilemez. Kur: brew install ffmpeg")) }

        let model = config.modelPath.map { URL(fileURLWithPath: $0) } ?? home.model
        if !FileManager.default.fileExists(atPath: model.path) { add(.failed, tx("Whisper model", tr: "Whisper modeli"), tx("missing. Download it: era setup --download-model", tr: "yok. İndir: era setup")) }
        else if (try? WhisperModel.sha256(of: model)) == WhisperModel.checksum { add(.ok, tx("Whisper model", tr: "Whisper modeli"), tx("intact", tr: "sağlam")) }
        else { add(.failed, tx("Whisper model", tr: "Whisper modeli"), tx("damaged, or a different model: \(model.path). Download it again: era setup --download-model", tr: "dosya bozuk ya da farklı bir model: \(model.path)")) }

        if let p = status?.voiceProblem { add(.warning, tx("Spoken answers", tr: "Sesli cevap"), Self.describe(voiceProblem: p)) }

        if let c = Tools.claude(configured: config.claudePath) {
            let version = await Tools.run(c, ["--version"], timeout: 10)
            let v = String(decoding: version.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            // Documented: 0 when logged in, 1 when not. The output holds account details, so it is not shown.
            let login = await Tools.run(c, ["auth", "status"], timeout: 15).status
            if login == 0 {
                switch await Self.canAnswer(claude: c, model: config.voice(home: home).claudeModel) {
                case true?: add(.ok, "Claude", tx("\(v), logged in", tr: "\(v), giriş yapılmış"))
                case false?: add(.failed, "Claude", tx("\(v), can't answer a question, so what you say in calls won't be understood. Log in again: claude auth login", tr: "\(v), soruya cevap veremiyor; aramalarda söylediklerin anlaşılmaz. Girişi yenile: claude auth login"))
                case nil: add(.warning, "Claude", tx("\(v), logged in, but a test question got no answer in time", tr: "\(v), giriş yapılmış ama deneme sorusuna zamanında cevap gelmedi"))
                }
            }
            else if login == 1 { add(.failed, "Claude", tx("\(v), not logged in. Run: claude auth login", tr: "\(v), giriş yapılmamış. Çalıştır: claude auth login")) }
            else { add(.warning, "Claude", tx("\(v), couldn't tell whether it's logged in", tr: "\(v), giriş durumu okunamadı")) }

            let list = await Tools.run(c, ["plugin", "list", "--json"], timeout: 15)
            if list.status != 0 { add(.warning, tx("Claude plugin", tr: "Claude eklentisi"), tx("the list of plugins can't be read. Look at it yourself: claude plugin list", tr: "liste okunamadı")) }
            else if Self.hasPlugin(list.out) { add(.ok, tx("Claude plugin", tr: "Claude eklentisi"), tx("installed", tr: "kurulu")) }
            else { add(.failed, tx("Claude plugin", tr: "Claude eklentisi"), tx("not installed. Install it: claude plugin marketplace add <project folder> && claude plugin install callme@era-messenger", tr: "kurulu değil. Kur: claude plugin marketplace add <proje klasörü> && claude plugin install callme@era-messenger")) }
        } else { add(.failed, "Claude", tx("the claude command wasn't found. Install Claude Code: https://code.claude.com", tr: "claude komutu bulunamadı")) }
        return out
    }

    /// `p` comes from the conversation, such as "interpreter: login". The log has it as it is.
    static func describe(voiceProblem p: String) -> String {
        if p.hasSuffix("login") { return tx("what you said in the last call wasn't understood, because the Claude login is no longer valid. Log in again: claude auth login", tr: "son aramada söylediğin anlaşılamadı, çünkü Claude girişi geçersiz. Yenile: claude auth login") }
        return p.hasPrefix("transcriber") ? tx("your voice couldn't be transcribed in the last call. For details: era logs", tr: "son aramada sesin yazıya dökülemedi. Ayrıntı: era logs") : tx("what you said in the last call couldn't be understood. For details: era logs", tr: "son aramada söylediğin yorumlanamadı. Ayrıntı: era logs")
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
