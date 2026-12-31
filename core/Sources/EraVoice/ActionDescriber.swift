import EraCore
import Foundation

/// Says what a tool call does, without reading the command aloud. The risky parts come first and nothing is left out silently.
enum ActionDescriber {
    /// Verbs in -mek/-mak form: ["commit atmak", "push etmek"]. In English what follows a "to": ["commit", "push"].
    static func actions(tool: String?, detail: String?) -> [String] {
        let detail = detail ?? ""
        switch tool ?? "" {
        case "Bash", "Monitor": return shell(detail)
        case "Edit", "MultiEdit", "NotebookEdit": return [fileName(detail).map { tx("edit \($0)", tr: "\($0) dosyasını değiştirmek") } ?? tx("edit a file", tr: "bir dosyayı değiştirmek")]
        case "Write": return [fileName(detail).map { tx("write \($0)", tr: "\($0) dosyasını yazmak") } ?? tx("write a file", tr: "bir dosya yazmak")]
        case "Read": return [fileName(detail).map { tx("read \($0)", tr: "\($0) dosyasını okumak") } ?? tx("read a file", tr: "bir dosyayı okumak")]
        case "WebFetch": return [host(detail).map { tx("read a page on \($0)", tr: "\($0) adresindeki sayfayı okumak") } ?? tx("read a web page", tr: "bir web sayfasını okumak")]
        case "WebSearch": return [tx("search the web", tr: "web'de arama yapmak")]
        case let t where t.hasPrefix("mcp__"):
            let parts = t.dropFirst(5).components(separatedBy: "__")
            // Connectors of the account are called `claude_ai_Gmail`. Where they come from says nothing to the user.
            let name = parts.first ?? "", own = "claude_ai_"
            let service = (name.hasPrefix(own) && name != own ? String(name.dropFirst(own.count)) : name).replacingOccurrences(of: "_", with: " ")
            let action = (parts.count > 1 ? parts.last! : "").replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
            let losses = dataLosses(detail)
            if !losses.isEmpty { return losses.map { tx("\($0) in \(service)", tr: "\(service) aracında \($0)") } }
            return [action.isEmpty ? tx("use \(service)", tr: "\(service) aracını kullanmak") : tx("use \(service) to \(action)", tr: "\(service) aracında \(action) işlemini yapmak")]
        case "": return []
        case let t: return [tx("use \(t)", tr: "\(t) aracını kullanmak")]
        }
    }

    /// "commit atmak ve push etmek istiyorum"
    static func wish(_ actions: [String]) -> String { tx("I'd like to \(joined(actions))", tr: "\(joined(actions)) istiyorum") }

    /// "commit atmama ve push etmeme izin veriyorsun"
    static func permission(_ actions: [String]) -> String { tx("You're letting me \(joined(actions))", tr: "\(joined(actions.map(dative))) izin veriyorsun") }

    private static func dative(_ verb: String) -> String {
        guard verb.hasSuffix("mek") || verb.hasSuffix("mak") else { return verb }
        return String(verb.dropLast(1)) + (verb.hasSuffix("mek") ? "me" : "ma")
    }

    static func joined(_ items: [String]) -> String {
        items.count < 2 ? items.first ?? "" : items.dropLast().joined(separator: ", ") + tx(" and ", tr: " ve ") + items.last!
    }

    /// Something risky is in it that `actions` only calls by the name of a program.
    static func hidesDanger(tool: String?, detail: String?) -> Bool {
        guard ["Bash", "Monitor"].contains(tool ?? "") else { return !actions(tool: tool, detail: detail).contains(where: soundsRisky) }
        let script = ShellScript(detail ?? ""), risky = script.commands.filter { RiskPolicy.command($0) == .high }
        return script.isUnclear || risky.isEmpty || !risky.flatMap(describe).allSatisfy(soundsRisky)
    }

    private static func soundsRisky(_ action: String) -> Bool {
        WordRisk.actions(action) || Text.matches(Text.folded(action), tx("\\b(secrets?|live|production)\\b|^(send|shut|reset|erase|discard|force)\\b", tr: "\\b(gizli|canli)\\b|\\b(gondermek|baslatmak)$"))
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
        if out.isEmpty { return [tx("run a command in the terminal", tr: "terminalde bir komut çalıştırmak")] }
        if out.count > max(3, named) { out = Array(out.prefix(named)) + [tx("run \(out.count - named) more command\(out.count - named == 1 ? "" : "s")", tr: "\(out.count - named) komut daha çalıştırmak")] }
        return out
    }

    private static let deleting: Set<String> = ["rm", "rmdir", "unlink", "shred", "srm", "trash"]

    private static func describe(_ c: ShellCommand) -> [String] {
        let code = c.arguments.joined(separator: " ") + "\n" + c.heredoc
        // A commit message may talk about deleting.
        let losses = c.program == "git" || RiskPolicy.command(c) != .high ? [] : dataLosses(code)
        if !losses.isEmpty { return losses }
        if ["python", "python3", "node", "ruby", "perl", "osascript", "tsx", "ts-node"].contains(c.program), RiskPolicy.command(c) == .high {
            let kinds = [("rmtree|os\\.(remove|rmdir)|\\bunlink|rmSync|\\bfs\\.rm|File\\.delete|FileUtils\\.rm|(?i:\\b(delete|trash)\\b)", tx("delete files or data with a script", tr: "kodla dosya ya da veri silmek")),
                         ("requests\\.(post|put)|smtplib|(?i:\\bsend\\b)", tx("send data out with a script", tr: "kodla dışarıya veri göndermek")),
                         ("os\\.system|subprocess|child_process|do shell script|\\b(system|exec|shell_exec)\\(", tx("run other commands from inside a script", tr: "kodun içinden başka komutlar çalıştırmak"))]
            let found = kinds.filter { Text.matches(code, $0.0) }.map(\.1)
            if !found.isEmpty { return found }
        }
        guard !deleting.contains(c.program) else { return [phrase(c)] }
        if let file = c.writes.first(where: RiskPolicy.isSecretPath) { return [tx("write to \(secret(file))", tr: "\(secret(file)) dosyasına yazmak")] }
        if let file = c.arguments.first(where: RiskPolicy.isSecretPath) {
            let isOnlyRead = ["ls", "cat", "head", "tail", "grep", "rg", "less", "more", "bat", "wc"].contains(c.program) && c.writes.isEmpty
            return [isOnlyRead ? tx("read \(secret(file))", tr: "\(secret(file)) dosyasını okumak") : tx("\(phrase(c)) using \(secret(file))", tr: "\(secret(file)) dosyasını kullanıp \(phrase(c))")]
        }
        if c.arguments.contains(where: RiskPolicy.readsSecretVariable) { return [tx("\(phrase(c)) using a secret key", tr: "gizli bir anahtarı kullanıp \(phrase(c))")] }
        return [phrase(c)]
    }

    private static func secret(_ path: String) -> String {
        let name = path.split { "/=@:\"'".contains($0) }.last.map(String.init) ?? ""
        return name.count <= 40 ? tx("the secrets in \(name)", tr: "gizli bilgiler içeren \(name)") : tx("a file with secrets", tr: "gizli bilgiler içeren bir")
    }

    /// ["users tablosunu silmek"]: what SQL in a command or a tool call destroys.
    private static func dataLosses(_ text: String) -> [String] {
        guard RiskPolicy.destroysData(text) else { return [] }
        let statement = /\b(drop\s+table|drop\s+database|truncate(?:\s+table)?|delete\s+from)\s+(?:if\s+exists\s+)?(?:only\s+)?["'`\\\[]*(?:\w+["'`\\\]]*\.["'`\\\[]*)?(\w+)/.ignoresCase()
        var out: [String] = []
        for m in text.matches(of: statement) {
            let verb = m.1.lowercased(), name = String(m.2)
            let loss = verb.hasSuffix("database") ? tx("delete the \(name) database", tr: "\(name) veritabanını silmek") : verb.hasPrefix("drop") ? tx("delete the \(name) table", tr: "\(name) tablosunu silmek") : verb.hasPrefix("delete") ? tx("delete records from the \(name) table", tr: "\(name) tablosundan kayıt silmek") : tx("delete everything in the \(name) table", tr: "\(name) tablosunu boşaltmak")
            if !out.contains(loss) { out.append(loss) }
        }
        return out.isEmpty || Text.matches(text, "(?i)\\bdrop\\s+(?!table|database)\\w") ? out + [tx("delete data from the database", tr: "veritabanından veri silmek")] : out
    }

    private static func phrase(_ c: ShellCommand) -> String {
        let plain = c.arguments.filter { !$0.hasPrefix("-") }
        let line = c.arguments.joined(separator: " "), isHigh = RiskPolicy.command(c) == .high
        switch c.program {
        case let p where deleting.contains(p): return c.hasMoreArguments ? tx("delete several files", tr: "birden çok dosyayı silmek") : deletion(plain)
        case "dropdb": return tx(plain.last.map { "delete the \($0) database" } ?? "delete a database", tr: "\(plain.last ?? "bir") veritabanını silmek")
        case let p where p.hasPrefix("mkfs") || ["dd", "wipefs", "fdisk", "newfs"].contains(p) || p == "diskutil" && isHigh: return tx("erase a disk", tr: "bir diskin içindekileri silmek")
        case "shutdown", "reboot": return tx("shut down or restart the computer", tr: "bilgisayarı kapatmak ya da yeniden başlatmak")
        case "scp", "sftp", "ftp": return tx("send files to another computer", tr: "başka bir bilgisayara dosya göndermek")
        case "mail", "sendmail", "mutt", "msmtp": return tx("send an email", tr: "e-posta göndermek")
        case "printenv", "env", "security", "op", "vault", "pass", "gopass", "doppler", "sops", "gpg": return tx("access secrets with \(c.program)", tr: "\(c.program) ile gizli bilgilere erişmek")
        case "redis-cli", "mongo", "mongosh":
            guard isHigh else { return tx("run a database query", tr: "veritabanında sorgu çalıştırmak") }
            return Text.matches(line.lowercased(), "flush|dropdatabase") ? tx("delete the whole database", tr: "veritabanının tamamını silmek") : tx("delete data from the database", tr: "veritabanından veri silmek")
        case "prisma", "drizzle-kit", "sequelize", "knex", "typeorm", "alembic", "artisan", "rails", "php", "manage.py", "django-admin", "flyway", "dbmate", "goose":
            return isHigh && Text.matches(line, "reset|fresh|drop|flush|wipe|\\bclean\\b|--accept-data-loss") ? tx("reset the database", tr: "veritabanını sıfırlamak") : tx("run \(spoken(c.program))", tr: "\(spoken(c.program)) komutunu çalıştırmak")
        case "find" where c.has("-delete"): return tx("delete the files it finds", tr: "bulunan dosyaları silmek")
        case "git": return git(c)
        case "npm", "pnpm", "yarn", "bun", "pip", "pip3", "brew", "gem", "cargo", "uv":
            if Text.matches(c.arguments.joined(separator: " "), "\\bpublish\\b") { return tx("publish the package", tr: "paketi herkese açık yayınlamak") }
            if ["install", "i", "add", "ci"].contains(c.subcommand) { return tx("install packages", tr: "paket kurmak") }
            if ["uninstall", "remove", "rm"].contains(c.subcommand) { return tx("uninstall packages", tr: "paket kaldırmak") }
            let script = c.subcommand == "run" ? plain.dropFirst().first ?? "" : c.subcommand
            if script.hasPrefix("test") || script == "t" { return tx("run the tests", tr: "testleri çalıştırmak") }
            if script.hasPrefix("build") { return tx("build the project", tr: "projeyi derlemek") }
            return script.isEmpty ? tx("run \(c.program)", tr: "\(c.program) çalıştırmak") : tx("run \(spoken(script)) with \(c.program)", tr: "\(c.program) ile \(spoken(script)) komutunu çalıştırmak")
        case "curl", "wget", "http", "https", "xh", "httpie":
            let url = plain.first { host($0) != nil } ?? "", to = host(url)
            if Text.matches(line, "(^| )(-X ?|--request[ =]|--method[ =])?DELETE\\b") {
                let what = (URL(string: url)?.path ?? "").split(separator: "/").suffix(2).filter { Text.matches(String($0), "^[\\w.-]{1,40}$") }.joined(separator: " ")
                guard let to else { return tx("delete data from a server", tr: "bir sunucudan veri silmek") }
                return what.isEmpty ? tx("delete data from \(to)", tr: "\(to) adresinden veri silmek") : tx("delete \(what) on \(to)", tr: "\(to) adresindeki \(what) kaydını silmek")
            }
            return isHigh ? tx("send data to \(to ?? "a server")", tr: "\(to ?? "bir sunucu") adresine veri göndermek") : tx("make a request to \(to ?? "a server")", tr: "\(to ?? "bir sunucu") adresine istek atmak")
        case "psql", "mysql", "sqlite3", "mariadb": return tx("run a database query", tr: "veritabanında sorgu çalıştırmak")
        case "aws", "gcloud", "az", "gsutil", "doctl", "hcloud", "s3cmd", "mc", "bq":
            let words = plain.prefix(3).filter { Text.matches($0, "^[a-z0-9-]+$") }.joined(separator: " ").replacingOccurrences(of: "-", with: " ")
            guard let i = c.arguments.firstIndex(where: { Text.matches($0, "^(rm|rb|del|(delete|terminate|remove|destroy|purge)[\\w-]*)$") }) else { return tx("run \(c.program) \(words)", tr: "\(c.program) ile \(words) işlemini yapmak") }
            let targets = c.arguments.dropFirst(i + 1).prefix { !$0.hasPrefix("-") }
            return targets.isEmpty ? tx("delete something in the cloud with \(words)", tr: "bulutta \(words) işlemiyle bir şey silmek") : tx("\(deletion(Array(targets))) in the cloud", tr: "bulutta \(deletion(Array(targets)))")
        case "ls", "cat", "head", "tail", "grep", "rg", "find", "wc", "less": return c.writes.isEmpty ? tx("look at some files", tr: "dosyalara bakmak") : tx("write to a file", tr: "bir dosyaya yazmak")
        case "mkdir": return tx("create a folder", tr: "klasör oluşturmak")
        case "mv": return tx("move files", tr: "dosya taşımak")
        case "cp": return tx("copy files", tr: "dosya kopyalamak")
        case "chmod", "chown": return tx("change file permissions", tr: "dosya izinlerini değiştirmek")
        case "kill", "pkill", "killall": return tx("stop a running program", tr: "çalışan bir programı kapatmak")
        case "pytest", "jest", "vitest", "xctest": return tx("run the tests", tr: "testleri çalıştırmak")
        case "": return c.writes.isEmpty ? tx("set a variable", tr: "ayar değişkeni tanımlamak") : tx("delete everything in a file", tr: "bir dosyanın içini boşaltmak")
        case "swift" where c.subcommand == "test", "go" where c.subcommand == "test": return tx("run the tests", tr: "testleri çalıştırmak")
        case "docker", "docker-compose", "kubectl", "terraform", "helm", "vercel", "fly", "railway", "wrangler", "netlify", "firebase", "gh":
            let words = isHigh ? plain.prefix(4).filter { Text.matches($0, "^[\\w.:/-]{1,40}$") }.joined(separator: " ") : plain.prefix(2).filter { Text.matches($0, "^[a-z-]+$") }.joined(separator: " ")
            let live = c.arguments.contains { Text.matches($0, "prod") } ? tx(" in production", tr: "canlı ortamda ") : ""
            return words.isEmpty ? tx("run \(c.program)\(live)", tr: "\(live)\(c.program) çalıştırmak") : tx("run \(c.program) \(words)\(live)", tr: "\(live)\(c.program) ile \(words) işlemini yapmak")
        default:
            let isReadable = Text.matches(c.program, "^[\\w.-]{1,24}$")
            return isReadable ? tx("run \(spoken(c.program))", tr: "\(spoken(c.program)) komutunu çalıştırmak") : tx("run a command in the terminal", tr: "terminalde bir komut çalıştırmak")
        }
    }

    private static func git(_ c: ShellCommand) -> String {
        let line = c.arguments.joined(separator: " ")
        let isHigh = RiskPolicy.command(c) == .high
        switch RiskPolicy.gitSubcommand(c).name {
        case "commit": return Text.matches(line, "--amend") ? tx("change the last commit", tr: "son commit'i değiştirmek") : tx("commit", tr: "commit atmak")
        case "add": return tx("stage the changes", tr: "değişiklikleri commit'e hazırlamak")
        case "push":
            if Text.matches(line, "(^| )(--force\\S*|-\\w*f\\w*|\\+\\S+)( |$)") { return tx("force push and overwrite the remote history", tr: "force push yapıp uzaktaki geçmişi ezmek") }
            return isHigh ? Text.matches(line, "--delete| -d |:") ? tx("delete a remote branch", tr: "uzaktaki bir branch'i silmek") : tx("push to the live branch", tr: "canlı branch'e push etmek") : tx("push", tr: "push etmek")
        case "pull": return tx("pull the latest changes", tr: "son değişiklikleri çekmek")
        case "fetch", "status", "log", "diff", "show": return tx("look at the repository", tr: "depoya bakmak")
        case "merge": return tx("merge a branch", tr: "branch birleştirmek")
        case "rebase": return tx("rebase", tr: "rebase yapmak")
        case "reset": return isHigh ? tx("permanently discard uncommitted changes", tr: "kaydedilmemiş değişiklikleri kalıcı olarak silmek") : tx("undo commits", tr: "commit'leri geri almak")
        case "clean", "restore": return isHigh ? tx("discard uncommitted file changes", tr: "kaydedilmemiş dosya değişikliklerini silmek") : tx("undo changes", tr: "değişiklikleri geri almak")
        case "checkout", "switch": return isHigh ? tx("discard uncommitted changes", tr: "kaydedilmemiş değişiklikleri silmek") : tx("switch branches", tr: "branch değiştirmek")
        case "branch": return isHigh ? tx("delete a branch", tr: "bir branch'i silmek") : tx("run a branch command", tr: "branch'lerle ilgili bir komut çalıştırmak")
        case "stash": return isHigh ? tx("discard stashed changes", tr: "kenara ayrılmış değişiklikleri silmek") : tx("stash the changes", tr: "değişiklikleri kenara ayırmak")
        case let s: return isHigh ? tx("run git \(s), which can delete data", tr: "git \(s) ile veri silebilecek bir işlem yapmak") : tx("run git \(s)", tr: "git \(s) komutunu çalıştırmak")
        }
    }

    private static func deletion(_ targets: [String]) -> String {
        guard !targets.isEmpty else { return tx("delete files", tr: "dosya silmek") }
        if targets.contains(where: { Text.matches($0, "^(~|/|\\$\\{?HOME\\}?)?/?\\*?$") && $0 != "*" }) { return tx("delete the whole home folder or disk", tr: "ana klasörün ya da diskin tamamını silmek") }
        let names = targets.compactMap { $0.split(separator: "/").last.map(String.init) }.filter { Text.matches($0, "^[\\w.-]{1,40}$") && !$0.hasPrefix("..") && $0 != "." }
        if names.count == targets.count, names.count <= 3 { return tx("delete \(joined(names))", tr: "\(joined(names)) adlı \(names.count == 1 ? "öğeyi" : "öğeleri") silmek") }
        return targets.count == 1 || names.isEmpty ? tx("delete several files", tr: "birden çok dosyayı silmek") : tx("delete \(names.prefix(2).joined(separator: ", ")) and \(targets.count - min(2, names.count)) more", tr: "\(names.prefix(2).joined(separator: ", ")) ve \(targets.count - min(2, names.count)) öğeyi daha silmek")
    }

    private static func spoken(_ s: String) -> String { s.replacingOccurrences(of: ":", with: " ").replacingOccurrences(of: "_", with: " ") }

    /// The first line of `detail` when it is a path.
    private static func fileName(_ detail: String) -> String? {
        guard let line = detail.split(separator: "\n").first.map({ Text.trimmed(String($0)) }), Text.matches(line, "^[^<>{}=;]{1,300}$"), line.contains("/") || Text.matches(line, "^[\\w-]+\\.\\w+$"),
              let name = line.split(separator: "/").last.map(String.init), name.count <= 60 else { return nil }
        return RiskPolicy.isSecretPath(line) ? tx("\(name), which holds secrets", tr: "gizli bilgiler içeren \(name)") : name
    }

    private static func host(_ s: String) -> String? {
        guard let line = s.split(separator: "\n").first, let u = URL(string: String(line)), let h = u.host() else { return nil }
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }
}
