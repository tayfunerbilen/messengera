import EraCore
import Foundation

/// Says in Turkish what a tool call does, without reading the command aloud. The risky parts come first and nothing is left out silently.
enum ActionDescriber {
    /// Verbs in -mek/-mak form: ["commit atmak", "push etmek"].
    static func actions(tool: String?, detail: String?) -> [String] {
        let detail = detail ?? ""
        switch tool ?? "" {
        case "Bash", "Monitor": return shell(detail)
        case "Edit", "MultiEdit", "NotebookEdit": return [fileName(detail).map { "\($0) dosyasını değiştirmek" } ?? "bir dosyayı değiştirmek"]
        case "Write": return [fileName(detail).map { "\($0) dosyasını yazmak" } ?? "bir dosya yazmak"]
        case "Read": return [fileName(detail).map { "\($0) dosyasını okumak" } ?? "bir dosyayı okumak"]
        case "WebFetch": return [host(detail).map { "\($0) adresindeki sayfayı okumak" } ?? "bir web sayfasını okumak"]
        case "WebSearch": return ["web'de arama yapmak"]
        case let t where t.hasPrefix("mcp__"):
            let parts = t.dropFirst(5).components(separatedBy: "__")
            // Connectors of the account are called `claude_ai_Gmail`. Where they come from says nothing to the user.
            let name = parts.first ?? "", own = "claude_ai_"
            let service = (name.hasPrefix(own) && name != own ? String(name.dropFirst(own.count)) : name).replacingOccurrences(of: "_", with: " ")
            let action = (parts.count > 1 ? parts.last! : "").replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
            let losses = dataLosses(detail)
            if !losses.isEmpty { return losses.map { "\(service) aracında \($0)" } }
            return [action.isEmpty ? "\(service) aracını kullanmak" : "\(service) aracında \(action) işlemini yapmak"]
        case "": return []
        case let t: return ["\(t) aracını kullanmak"]
        }
    }

    /// "commit atmak ve push etmek istiyorum"
    static func wish(_ actions: [String]) -> String { "\(joined(actions)) istiyorum" }

    /// "commit atmama ve push etmeme izin veriyorsun"
    static func permission(_ actions: [String]) -> String { "\(joined(actions.map(dative))) izin veriyorsun" }

    private static func dative(_ verb: String) -> String {
        guard verb.hasSuffix("mek") || verb.hasSuffix("mak") else { return verb }
        return String(verb.dropLast(1)) + (verb.hasSuffix("mek") ? "me" : "ma")
    }

    static func joined(_ items: [String]) -> String {
        items.count < 2 ? items.first ?? "" : items.dropLast().joined(separator: ", ") + " ve " + items.last!
    }

    /// Something risky is in it that `actions` only calls by the name of a program.
    static func hidesDanger(tool: String?, detail: String?) -> Bool {
        guard ["Bash", "Monitor"].contains(tool ?? "") else { return !actions(tool: tool, detail: detail).contains(where: soundsRisky) }
        let script = ShellScript(detail ?? ""), risky = script.commands.filter { RiskPolicy.command($0) == .high }
        return script.isUnclear || risky.isEmpty || !risky.flatMap(describe).allSatisfy(soundsRisky)
    }

    private static func soundsRisky(_ action: String) -> Bool {
        WordRisk.actions(action) || Text.matches(Text.folded(action), "\\b(gizli|canli)\\b|\\b(gondermek|baslatmak)$")
    }

    private static func shell(_ text: String) -> [String] {
        let script = ShellScript(text)
        // Plain reading and `cd` are noise next to a real action.
        let ranked = script.commands.enumerated().map { (i: $0.offset, risk: RiskPolicy.command($0.element), texts: describe($0.element)) }
        let notable = ranked.filter { $0.risk > .low }
        let shown = (notable.isEmpty ? Array(ranked.prefix(1)) : notable).sorted { ($1.risk, $0.i) < ($0.risk, $1.i) }
        var out: [String] = []
        for text in shown.flatMap(\.texts) where !out.contains(text) { out.append(text) }
        // What cannot be taken back is always named.
        let named = max(2, Set(shown.filter { $0.risk == .high }.flatMap(\.texts)).count)
        if out.isEmpty { return ["terminalde bir komut çalıştırmak"] }
        if out.count > max(3, named) { out = Array(out.prefix(named)) + ["\(out.count - named) komut daha çalıştırmak"] }
        return out
    }

    private static let deleting: Set<String> = ["rm", "rmdir", "unlink", "shred", "srm", "trash"]

    private static func describe(_ c: ShellCommand) -> [String] {
        let code = c.arguments.joined(separator: " ") + "\n" + c.heredoc
        // A commit message may talk about deleting.
        let losses = c.program == "git" || RiskPolicy.command(c) != .high ? [] : dataLosses(code)
        if !losses.isEmpty { return losses }
        if ["python", "python3", "node", "ruby", "perl", "osascript", "tsx", "ts-node"].contains(c.program), RiskPolicy.command(c) == .high {
            let kinds = [("rmtree|os\\.(remove|rmdir)|\\bunlink|rmSync|\\bfs\\.rm|File\\.delete|FileUtils\\.rm|(?i:\\b(delete|trash)\\b)", "kodla dosya ya da veri silmek"),
                         ("requests\\.(post|put)|smtplib|(?i:\\bsend\\b)", "kodla dışarıya veri göndermek"),
                         ("os\\.system|subprocess|child_process|do shell script|\\b(system|exec|shell_exec)\\(", "kodun içinden başka komutlar çalıştırmak")]
            let found = kinds.filter { Text.matches(code, $0.0) }.map(\.1)
            if !found.isEmpty { return found }
        }
        guard !deleting.contains(c.program) else { return [phrase(c)] }
        if let file = c.writes.first(where: RiskPolicy.isSecretPath) { return ["\(secret(file)) dosyasına yazmak"] }
        if let file = c.arguments.first(where: RiskPolicy.isSecretPath) {
            let isOnlyRead = ["ls", "cat", "head", "tail", "grep", "rg", "less", "more", "bat", "wc"].contains(c.program) && c.writes.isEmpty
            return [isOnlyRead ? "\(secret(file)) dosyasını okumak" : "\(secret(file)) dosyasını kullanıp \(phrase(c))"]
        }
        if c.arguments.contains(where: RiskPolicy.readsSecretVariable) { return ["gizli bir anahtarı kullanıp \(phrase(c))"] }
        return [phrase(c)]
    }

    private static func secret(_ path: String) -> String {
        let name = path.split { "/=@:\"'".contains($0) }.last.map(String.init) ?? ""
        return "gizli bilgiler içeren \(name.count <= 40 ? name : "bir")"
    }

    /// ["users tablosunu silmek"]: what SQL in a command or a tool call destroys.
    private static func dataLosses(_ text: String) -> [String] {
        guard RiskPolicy.destroysData(text) else { return [] }
        let statement = /\b(drop\s+table|drop\s+database|truncate(?:\s+table)?|delete\s+from)\s+(?:if\s+exists\s+)?(?:only\s+)?["'`\\\[]*(?:\w+["'`\\\]]*\.["'`\\\[]*)?(\w+)/.ignoresCase()
        var out: [String] = []
        for m in text.matches(of: statement) {
            let verb = m.1.lowercased(), name = String(m.2)
            let loss = verb.hasSuffix("database") ? "\(name) veritabanını silmek" : verb.hasPrefix("drop") ? "\(name) tablosunu silmek" : verb.hasPrefix("delete") ? "\(name) tablosundan kayıt silmek" : "\(name) tablosunu boşaltmak"
            if !out.contains(loss) { out.append(loss) }
        }
        return out.isEmpty || Text.matches(text, "(?i)\\bdrop\\s+(?!table|database)\\w") ? out + ["veritabanından veri silmek"] : out
    }

    private static func phrase(_ c: ShellCommand) -> String {
        let plain = c.arguments.filter { !$0.hasPrefix("-") }
        let line = c.arguments.joined(separator: " "), isHigh = RiskPolicy.command(c) == .high
        switch c.program {
        case let p where deleting.contains(p): return c.hasMoreArguments ? "birden çok dosyayı silmek" : deletion(plain)
        case "dropdb": return "\(plain.last ?? "bir") veritabanını silmek"
        case let p where p.hasPrefix("mkfs") || ["dd", "wipefs", "fdisk", "newfs"].contains(p) || p == "diskutil" && isHigh: return "bir diskin içindekileri silmek"
        case "shutdown", "reboot": return "bilgisayarı kapatmak ya da yeniden başlatmak"
        case "scp", "sftp", "ftp": return "başka bir bilgisayara dosya göndermek"
        case "mail", "sendmail", "mutt", "msmtp": return "e-posta göndermek"
        case "printenv", "env", "security", "op", "vault", "pass", "gopass", "doppler", "sops", "gpg": return "\(c.program) ile gizli bilgilere erişmek"
        case "redis-cli", "mongo", "mongosh":
            guard isHigh else { return "veritabanında sorgu çalıştırmak" }
            return Text.matches(line.lowercased(), "flush|dropdatabase") ? "veritabanının tamamını silmek" : "veritabanından veri silmek"
        case "prisma", "drizzle-kit", "sequelize", "knex", "typeorm", "alembic", "artisan", "rails", "php", "manage.py", "django-admin", "flyway", "dbmate", "goose":
            return isHigh && Text.matches(line, "reset|fresh|drop|flush|wipe|\\bclean\\b|--accept-data-loss") ? "veritabanını sıfırlamak" : "\(spoken(c.program)) komutunu çalıştırmak"
        case "find" where c.has("-delete"): return "bulunan dosyaları silmek"
        case "git": return git(c)
        case "npm", "pnpm", "yarn", "bun", "pip", "pip3", "brew", "gem", "cargo", "uv":
            if Text.matches(c.arguments.joined(separator: " "), "\\bpublish\\b") { return "paketi herkese açık yayınlamak" }
            if ["install", "i", "add", "ci"].contains(c.subcommand) { return "paket kurmak" }
            if ["uninstall", "remove", "rm"].contains(c.subcommand) { return "paket kaldırmak" }
            let script = c.subcommand == "run" ? plain.dropFirst().first ?? "" : c.subcommand
            if script.hasPrefix("test") || script == "t" { return "testleri çalıştırmak" }
            if script.hasPrefix("build") { return "projeyi derlemek" }
            return script.isEmpty ? "\(c.program) çalıştırmak" : "\(c.program) ile \(spoken(script)) komutunu çalıştırmak"
        case "curl", "wget", "http", "https", "xh", "httpie":
            let url = plain.first { host($0) != nil } ?? "", to = host(url)
            if Text.matches(line, "(^| )(-X ?|--request[ =]|--method[ =])?DELETE\\b") {
                let what = (URL(string: url)?.path ?? "").split(separator: "/").suffix(2).filter { Text.matches(String($0), "^[\\w.-]{1,40}$") }.joined(separator: " ")
                guard let to else { return "bir sunucudan veri silmek" }
                return what.isEmpty ? "\(to) adresinden veri silmek" : "\(to) adresindeki \(what) kaydını silmek"
            }
            return isHigh ? "\(to ?? "bir sunucu") adresine veri göndermek" : "\(to ?? "bir sunucu") adresine istek atmak"
        case "psql", "mysql", "sqlite3", "mariadb": return "veritabanında sorgu çalıştırmak"
        case "aws", "gcloud", "az", "gsutil", "doctl", "hcloud", "s3cmd", "mc", "bq":
            let words = plain.prefix(3).filter { Text.matches($0, "^[a-z0-9-]+$") }.joined(separator: " ").replacingOccurrences(of: "-", with: " ")
            guard let i = c.arguments.firstIndex(where: { Text.matches($0, "^(rm|rb|del|(delete|terminate|remove|destroy|purge)[\\w-]*)$") }) else { return "\(c.program) ile \(words) işlemini yapmak" }
            let targets = c.arguments.dropFirst(i + 1).prefix { !$0.hasPrefix("-") }
            return targets.isEmpty ? "bulutta \(words) işlemiyle bir şey silmek" : "bulutta \(deletion(Array(targets)))"
        case "ls", "cat", "head", "tail", "grep", "rg", "find", "wc", "less": return c.writes.isEmpty ? "dosyalara bakmak" : "bir dosyaya yazmak"
        case "mkdir": return "klasör oluşturmak"
        case "mv": return "dosya taşımak"
        case "cp": return "dosya kopyalamak"
        case "chmod", "chown": return "dosya izinlerini değiştirmek"
        case "kill", "pkill", "killall": return "çalışan bir programı kapatmak"
        case "pytest", "jest", "vitest", "xctest": return "testleri çalıştırmak"
        case "": return c.writes.isEmpty ? "ayar değişkeni tanımlamak" : "bir dosyanın içini boşaltmak"
        case "swift" where c.subcommand == "test", "go" where c.subcommand == "test": return "testleri çalıştırmak"
        case "docker", "docker-compose", "kubectl", "terraform", "helm", "vercel", "fly", "railway", "wrangler", "netlify", "firebase", "gh":
            let words = isHigh ? plain.prefix(4).filter { Text.matches($0, "^[\\w.:/-]{1,40}$") }.joined(separator: " ") : plain.prefix(2).filter { Text.matches($0, "^[a-z-]+$") }.joined(separator: " ")
            let live = c.arguments.contains { Text.matches($0, "prod") } ? "canlı ortamda " : ""
            return words.isEmpty ? "\(live)\(c.program) çalıştırmak" : "\(live)\(c.program) ile \(words) işlemini yapmak"
        default:
            let isReadable = Text.matches(c.program, "^[\\w.-]{1,24}$")
            return isReadable ? "\(spoken(c.program)) komutunu çalıştırmak" : "terminalde bir komut çalıştırmak"
        }
    }

    private static func git(_ c: ShellCommand) -> String {
        let line = c.arguments.joined(separator: " ")
        let isHigh = RiskPolicy.command(c) == .high
        switch RiskPolicy.gitSubcommand(c).name {
        case "commit": return Text.matches(line, "--amend") ? "son commit'i değiştirmek" : "commit atmak"
        case "add": return "değişiklikleri commit'e hazırlamak"
        case "push":
            if Text.matches(line, "(^| )(--force\\S*|-\\w*f\\w*|\\+\\S+)( |$)") { return "force push yapıp uzaktaki geçmişi ezmek" }
            return isHigh ? Text.matches(line, "--delete| -d |:") ? "uzaktaki bir branch'i silmek" : "canlı branch'e push etmek" : "push etmek"
        case "pull": return "son değişiklikleri çekmek"
        case "fetch", "status", "log", "diff", "show": return "depoya bakmak"
        case "merge": return "branch birleştirmek"
        case "rebase": return "rebase yapmak"
        case "reset": return isHigh ? "kaydedilmemiş değişiklikleri kalıcı olarak silmek" : "commit'leri geri almak"
        case "clean", "restore": return isHigh ? "kaydedilmemiş dosya değişikliklerini silmek" : "değişiklikleri geri almak"
        case "checkout", "switch": return isHigh ? "kaydedilmemiş değişiklikleri silmek" : "branch değiştirmek"
        case "branch": return isHigh ? "bir branch'i silmek" : "branch'lerle ilgili bir komut çalıştırmak"
        case "stash": return isHigh ? "kenara ayrılmış değişiklikleri silmek" : "değişiklikleri kenara ayırmak"
        case let s: return isHigh ? "git \(s) ile veri silebilecek bir işlem yapmak" : "git \(s) komutunu çalıştırmak"
        }
    }

    private static func deletion(_ targets: [String]) -> String {
        guard !targets.isEmpty else { return "dosya silmek" }
        if targets.contains(where: { Text.matches($0, "^(~|/|\\$\\{?HOME\\}?)?/?\\*?$") && $0 != "*" }) { return "ana klasörün ya da diskin tamamını silmek" }
        let names = targets.compactMap { $0.split(separator: "/").last.map(String.init) }.filter { Text.matches($0, "^[\\w.-]{1,40}$") && !$0.hasPrefix("..") && $0 != "." }
        if names.count == targets.count, names.count <= 3 { return "\(joined(names)) adlı \(names.count == 1 ? "öğeyi" : "öğeleri") silmek" }
        return targets.count == 1 || names.isEmpty ? "birden çok dosyayı silmek" : "\(names.prefix(2).joined(separator: ", ")) ve \(targets.count - min(2, names.count)) öğeyi daha silmek"
    }

    private static func spoken(_ s: String) -> String { s.replacingOccurrences(of: ":", with: " ").replacingOccurrences(of: "_", with: " ") }

    /// The first line of `detail` when it is a path.
    private static func fileName(_ detail: String) -> String? {
        guard let line = detail.split(separator: "\n").first.map({ Text.trimmed(String($0)) }), Text.matches(line, "^[^<>{}=;]{1,300}$"), line.contains("/") || Text.matches(line, "^[\\w-]+\\.\\w+$"),
              let name = line.split(separator: "/").last.map(String.init), name.count <= 60 else { return nil }
        return RiskPolicy.isSecretPath(line) ? "gizli bilgiler içeren \(name)" : name
    }

    private static func host(_ s: String) -> String? {
        guard let line = s.split(separator: "\n").first, let u = URL(string: String(line)), let h = u.host() else { return nil }
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }
}
