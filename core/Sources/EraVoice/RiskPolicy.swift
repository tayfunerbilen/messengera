import EraCore
import Foundation

/// PROTOCOL section 4. Unsure means medium; a caller can raise the result, never lower it.
public enum RiskPolicy {
    /// `toolInput` is the tool's input as JSON text.
    public static func assess(kind: RequestKind, toolName: String? = nil, toolInput: String? = nil, detail: String? = nil,
                              prompt: String? = nil, summary: String? = nil, requested: Risk? = nil) -> Risk {
        let own: Risk
        let (prompt, summary, detail) = kind == .permission ? (prompt, summary, detail) : (prompt.map(WordRisk.withoutUsersPart), summary.map(WordRisk.withoutUsersPart), detail.map(WordRisk.withoutUsersPart))
        switch kind {
        case .permission: own = tool(toolName ?? "", input: toolInput, detail: detail, text: "\(prompt ?? "") \(summary ?? "")")
        case .plan: own = WordRisk.actions("\(prompt ?? "")\n\(summary ?? "")\n\(detail ?? toolInput ?? "")") ? .high : .medium
        case .talk: own = .low
        case .question: own = question(prompt: prompt ?? "", summary: summary ?? "")
        case .call: own = spoken(prompt: prompt ?? "", summary: summary ?? "", detail: detail ?? "")
        // The detail is the whole last message, more than what is spoken. A mere mention of a token in it is no danger.
        // A question about how something works or looks gives nothing free, whatever the report above it mentions.
        case .stopped where isReport(prompt: prompt ?? "", detail: "\(detail ?? "")\n\(summary ?? "")"): own = spoken(prompt: prompt ?? "", summary: "", detail: "")
        case .stopped: own = WordRisk.actions(detail ?? "") || WordRisk.clearsWhatWasDescribed(detail ?? "") ? .high : spoken(prompt: prompt ?? "", summary: summary ?? "", detail: "")
        }
        return max(own, requested ?? .low)
    }

    /// The user's own words would start something destructive, public, paid or outgoing. Prohibitions ("silme") do not count.
    public static func isRiskyInstruction(_ text: String) -> Bool { WordRisk.isRiskyInstruction(text) }

    /// The session asks something, but not for leave to do anything: "Sesi beğendin mi?", "Mobilde takılıyor mu?"
    /// It has to look like such a question; there are too many ways to ask for a "go" to know them all.
    static func isReport(prompt: String, detail: String) -> Bool {
        WordRisk.asksHowItIs(prompt) && !WordRisk.asksForGoAhead(prompt) && !WordRisk.asksForGoAhead(detail)
    }

    // MARK: Text written by the agent

    private static func spoken(prompt: String, summary: String, detail: String) -> Risk {
        let everything = "\(prompt)\n\(summary)\n\(detail)"
        if WordRisk.actions(everything) || WordRisk.sendsWhatWasDescribed(prompt: prompt, everything: everything)
            || WordRisk.clearsWhatWasDescribed(everything) { return .high }
        let isFeedback = WordRisk.isFeedback(prompt)
        // "Ödeme sayfasının tasarımını beğendin mi?" pays nothing.
        if WordRisk.nouns(prompt), !(WordRisk.isAboutLooks(prompt) && !WordRisk.changes(prompt)) { return .high }
        if !isFeedback, WordRisk.nouns(everything) { return .high }
        return isFeedback && !WordRisk.changes(prompt) ? .low : .medium
    }

    private static func question(prompt: String, summary: String) -> Risk {
        if WordRisk.actions("\(prompt)\n\(summary)") || WordRisk.clearsWhatWasDescribed("\(prompt)\n\(summary)") { return .high }
        return WordRisk.nouns(prompt) ? .medium : .low
    }

    // MARK: Tools

    private static let readOnlyTools: Set<String> = [
        "Read", "Glob", "Grep", "LS", "NotebookRead", "TodoRead", "TodoWrite", "TaskList", "TaskGet", "TaskOutput", "BashOutput", "WebSearch", "ToolSearch", "LSP",
    ]

    private static func tool(_ name: String, input: String?, detail: String?, text: String) -> Risk {
        let fields = input.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
        let command = commandLine(fields)
        if name == "Bash" || name == "Monitor" { return command.map(shell) ?? max(.medium, shell(detail ?? input ?? "")) }
        if let command, shell(command) == .high { return .high }

        let paths = ["file_path", "path", "notebook_path", "pattern", "glob"].compactMap { fields[$0] as? String } + (fields.isEmpty ? [detail ?? ""] : [])
        if paths.contains(where: { $0.split(separator: "\n").first.map { isSecretPath(String($0)) } ?? false }) { return .high }
        if readOnlyTools.contains(name) { return .low }
        if ["Edit", "Write", "MultiEdit", "NotebookEdit", "WebFetch"].contains(name) { return .medium }

        // MCP and unknown tools: the name says what they do, the input may carry SQL or a destructive wish.
        let verbs = Set(Text.words(Text.replace(name, "([a-z])([A-Z])", "$1 $2").replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")))
        let highVerbs: Set<String> = [
            "delete", "remove", "destroy", "drop", "purge", "erase", "wipe", "truncate", "trash", "reset", "revoke", "publish", "deploy", "redeploy", "release", "pay", "charge",
            "refund", "purchase", "buy", "transfer", "checkout", "send", "forward", "reply", "tweet", "post", "share", "invite", "secret", "secrets", "credentials", "password",
            "terminate", "unpublish", "restore",
        ]
        if !verbs.isDisjoint(with: highVerbs) { return .high }
        let raw = (input ?? detail ?? "").replacingOccurrences(of: "\\n", with: " ")
        if destroysData(raw) || WordRisk.actions(text) { return .high }
        let readVerbs: Set<String> = ["get", "list", "search", "read", "find", "fetch", "view", "describe", "query", "screenshot", "status"]
        let writeVerbs: Set<String> = ["create", "update", "set", "write", "edit", "execute", "run", "add", "move", "merge", "close", "click", "type", "fill", "submit", "upload"]
        return !verbs.isDisjoint(with: readVerbs) && verbs.isDisjoint(with: writeVerbs) ? .low : .medium
    }

    /// The command of a tool that runs one, written as a string or as a list of words.
    private static func commandLine(_ fields: [String: Any]) -> String? {
        func words(_ v: Any?) -> String? {
            if let s = v as? String { return s }
            return (v as? [String])?.map { $0.contains(where: \.isWhitespace) ? "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" : $0 }.joined(separator: " ")
        }
        if let line = words(fields["command"]) ?? words(fields["cmd"]) { return [line, words(fields["args"])].compactMap { $0 }.joined(separator: " ") }
        return fields["script"] as? String ?? (fields["commands"] as? [String])?.joined(separator: "\n")
    }

    // MARK: Shell

    static func shell(_ text: String) -> Risk {
        let script = ShellScript(text)
        var risk: Risk = script.commands.isEmpty ? .medium : .low
        for c in script.commands { risk = max(risk, command(c)) }
        // Text we could not follow: a dangerous word anywhere is enough.
        if script.isUnclear {
            let words = Text.folded(text)
            let bad = "\\b(rm|dd|mkfs|shred)\\b|--force|--hard|\\b(prod|production|deploy|publish)\\b"
            risk = max(risk, Text.matches(words, bad) || destroysData(text) ? .high : .medium)
        }
        return risk
    }

    private static let readOnlyPrograms: Set<String> = [
        "ls", "cat", "head", "tail", "less", "more", "bat", "grep", "egrep", "fgrep", "rg", "ag", "pwd", "echo", "printf", "wc", "which", "type", "file", "stat", "du", "df", "tree", "diff",
        "cmp", "sort", "uniq", "cut", "tr", "jq", "yq", "date", "whoami", "uname", "ps", "basename", "dirname", "realpath", "readlink", "true", "false", "test", "[", "[[", "cd", "sleep", "find", "fd",
        "hostname", "md5", "shasum", "column", "nl", "seq", "for", "case", "wait", "trap", "exit", "set", "export", "return", "lsof", "mdfind", "sw_vers",
    ]

    static func command(_ c: ShellCommand) -> Risk {
        guard !c.program.isEmpty else { return c.writes.contains(where: isSecretPath) ? .high : c.writes.isEmpty ? .low : .medium }
        let args = c.arguments
        let line = args.joined(separator: " ")
        let isCommitMessage = c.program == "git" && ["commit", "log", "grep", "show", "tag"].contains(gitSubcommand(c).name)

        if !isCommitMessage {
            if (args + c.writes).contains(where: { isSecretPath($0) || readsSecretVariable($0) }) { return .high }
            if !readOnlyPrograms.contains(c.program), destroysData(line + "\n" + c.heredoc) { return .high }
        }
        if c.assignments.contains(where: { Text.matches($0.lowercased(), "^(?!node_env|rails_env|app_env|babel_env)\\w*(env|stage|target)\\w*=(prod|production|live)$") }) { return .high }
        // Whatever arrives through the pipe would run.
        if ["sh", "bash", "zsh", "dash", "ksh", "fish", "source", "."].contains(c.program) { return c.receivesPipe || args.contains(where: { $0.hasPrefix("$(") }) ? .high : scriptName(args) }

        let floor: Risk = c.isElevated || c.isRemote || !c.writes.isEmpty ? .medium : .low
        let risk = max(floor, program(c, line: line))
        // Text handed to a program we do not follow may still hold a command that destroys something.
        return risk == .medium && !isCommitMessage && Text.matches(line + "\n" + c.heredoc, "\\brm\\s+-\\w*[rfRF]|\\bpush\\b.*\\s(--force|-f)\\b|\\breset --hard\\b") ? .high : risk
    }

    /// Code of a scripting language that deletes, sends or starts other programs.
    private static func isDangerousCode(_ code: String) -> Bool {
        Text.matches(code, "rmtree|os\\.(remove|rmdir)|\\bunlink|rmSync|\\bfs\\.rm|File\\.delete|FileUtils\\.rm|requests\\.(post|put|delete)|smtplib|os\\.system|subprocess|child_process|do shell script|\\b(system|exec|shell_exec)\\(|\\bdelete\\b")
    }

    private static func program(_ c: ShellCommand, line: String) -> Risk {
        let sub = c.subcommand
        switch c.program {
        case "rm", "rmdir", "unlink", "shred", "srm", "trash", "rimraf", "del-cli", "dd", "truncate", "dropdb", "dropuser", "wipefs", "fdisk", "newfs", "shutdown", "reboot": return .high
        case let p where p.hasPrefix("mkfs"): return .high
        case "diskutil": return ["list", "info"].contains(sub) ? .low : .high
        case "find", "fd": return c.has("-delete") ? .high : .low
        case "git": return git(c)
        case "gh", "glab": return forge(c, line: line)
        case "curl", "wget", "http", "https", "xh", "httpie": return web(c, line: line)
        case "scp", "sftp", "nc", "ncat", "telnet", "ftp", "mail", "sendmail", "mutt", "msmtp": return .high
        case "rsync": return Text.matches(line, "--(del|remove)|\\S\\S:") ? .high : .medium
        case "ssh": return c.receivesPipe ? .high : .medium
        case "rclone": return Text.matches(line, "\\b(delete\\w*|purge|sync|move\\w*|cleanup|rmdirs?)\\b") ? .high : .medium
        case "mv": return Text.matches(line, "\\.Trash\\b") ? .high : wordsInArguments(line)
        // These only take file and test names, and "release" in a name publishes nothing.
        case "mkdir", "touch", "vim", "vi", "nano", "code", "eslint", "prettier", "tsc", "jest", "vitest", "pytest", "playwright", "xcodebuild", "swiftlint", "swiftformat": return .medium
        case "awk", "gawk", "mawk": return isDangerousCode(line) ? .high : .medium
        case "printenv", "env": return .high
        case "security": return .high
        case "op", "vault", "pass", "gopass", "doppler", "sops", "gpg": return .high
        case "crontab": return c.has("-r") ? .high : c.has("-l") ? .low : .medium
        case "defaults": return sub == "delete" ? .high : sub == "read" ? .low : .medium
        case "redis-cli", "mongo", "mongosh": return Text.matches(line.lowercased(), "flush|\\bdel\\b|unlink|drop|delete|remove") ? .high : .medium
        case "kubectl", "oc", "k9s", "helm":
            if Text.matches(line, "\\b(delete|drain|uninstall|evict|secrets?)\\b") { return .high }
            if ["get", "describe", "logs", "top", "list", "status", "version", "diff"].contains(sub) { return .low }
            return .high
        case "terraform", "tofu", "terragrunt", "pulumi", "cdk", "ansible-playbook":
            return ["plan", "validate", "fmt", "show", "output", "version", "preview", "diff", "synth", "init"].contains(sub) && !c.has("-destroy") ? .medium : .high
        case "docker", "podman", "docker-compose", "nerdctl":
            if Text.matches(line, "(?<![-\\w])(prune|rm|rmi|push|kill|login)\\b|--push\\b|type=registry|\\bdown\\b.*(-v\\b|--volumes|--rmi)") { return .high }
            return ["ps", "images", "logs", "inspect", "version", "info", "stats"].contains(sub) ? .low : .medium
        case "aws", "gcloud", "az", "gsutil", "doctl", "hcloud", "s3cmd", "mc", "bq":
            if Text.matches(line, "\\b(rm|rb|mv|cp|sync|del|deploy|secretsmanager|secrets?|get-login\\S*|print-access-token)\\b|\\b(delete|terminate|remove|destroy|purge|put|send|publish|invoke|get-secret|get-parameter)") { return .high }
            return Text.matches(line, "\\b(list|describe|get|ls|show)") ? .low : .medium
        case "stripe", "paypal", "iyzipay": return Text.matches(line, "\\b(create|refund|capture|confirm|delete|cancel|trigger)") ? .high : .medium
        case "npm", "pnpm", "yarn", "bun", "deno", "cargo", "gem", "pod", "twine", "vsce", "ovsx", "poetry", "uv", "dotnet", "mvn", "gradle", "gradlew", "lerna", "changeset", "nx", "turbo", "make", "just", "rake", "fastlane", "composer":
            return packageTool(c, line: line)
        case "vercel", "netlify", "fly", "flyctl", "railway", "render", "wrangler", "firebase", "heroku", "eas", "surge", "sst", "serverless", "sls", "supabase", "kamal", "cap", "amplify", "servera":
            if ["login", "whoami", "logs", "ls", "list", "status", "dev", "build", "version", "help", "inspect"].contains(sub), !Text.matches(line, "--prod|\\bprod") { return .medium }
            return isOnlyStaging(line) ? .medium : .high
        case "prisma", "drizzle-kit", "sequelize", "knex", "typeorm", "alembic", "artisan", "rails", "php", "manage.py", "django-admin", "flyway", "dbmate", "goose":
            if Text.matches(line, "\\b(reset|fresh|drop|flush|rollback|undo|clean|downgrade|wipe)\\b|migrate:(fresh|reset)|db:(drop|reset|wipe)|--force-reset|--accept-data-loss") { return .high }
            return isDangerousCode(line) ? .high : wordsInArguments(line)
        case "python", "python3", "node", "ruby", "perl", "osascript", "tsx", "ts-node":
            // Without a script the program reads its code from the pipe.
            if c.receivesPipe, c.arguments.allSatisfy({ $0.hasPrefix("-") }) { return .high }
            var code = line + "\n" + c.heredoc
            // AppleScript does not care about capitals.
            if c.program == "osascript" { code += "\n" + code.lowercased() }
            if isDangerousCode(code) || c.program == "osascript" && Text.matches(code, "\\bsend\\b|\\b(empty|to)\\s*(the\\s+)?trash\\b") { return .high }
            if Text.matches(line, "\\bmanage\\.py\\b.*\\b(flush|reset_db)\\b") { return .high }
            return max(.medium, scriptName(c.arguments))
        case let p where readOnlyPrograms.contains(p): return .low
        case "$(…)": return .high
        case let p where p.contains("$"): return .medium
        default:
            if Text.matches(line, "(^| )(--(force|hard|purge|destroy|delete|remove-files|clean|upload-app)|drop|rm|(delete|destroy|purge|wipe|erase)\\w*)( |$)") { return .high }
            return max(.medium, max(wordsInArguments(line), scriptName([c.program])))
        }
    }

    static func gitSubcommand(_ c: ShellCommand) -> (name: String, rest: [String]) {
        var a = c.arguments
        while let first = a.first, first.hasPrefix("-") { a.removeFirst(["-C", "-c", "--git-dir", "--work-tree", "--namespace"].contains(first) ? min(2, a.count) : 1) }
        return (a.first ?? "", Array(a.dropFirst()))
    }

    private static func git(_ c: ShellCommand) -> Risk {
        let (name, rest) = gitSubcommand(c)
        func has(_ o: String...) -> Bool { rest.contains { o.contains($0) } }
        func short(_ letter: Character) -> Bool { rest.contains { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains(letter) } }
        switch name {
        case "push":
            let isForced = short("f") || rest.contains { $0.hasPrefix("--force") || ($0.hasPrefix("+") && $0.count > 1) }
            let deletes = short("d") || has("--delete", "--mirror", "--prune") || rest.contains { $0.hasPrefix(":") }
            let isLive = rest.contains { Text.matches($0.lowercased(), "(^|[/:])(prod|production|live|release)$") }
            return isForced || deletes || isLive ? .high : .medium
        case "reset": return has("--hard", "--merge", "--keep") ? .high : .medium
        case "clean": return has("-n", "--dry-run") ? .low : .high
        case "checkout":
            // "git checkout -- file" and "git checkout ." throw away changes.
            return has("--", ".", "-f", "--force") ? .high : .medium
        case "restore": return has("--staged", "-S") && !has("--worktree", "-W") ? .medium : .high
        case "switch": return has("-f", "--force", "--discard-changes") ? .high : .medium
        case "branch":
            if short("d") || short("D") || has("--delete", "--force") || short("f") { return .high }
            return rest.allSatisfy { $0.hasPrefix("-") } && !short("m") ? .low : .medium
        case "stash": return has("drop", "clear") ? .high : has("list", "show") ? .low : .medium
        case "tag": return short("d") || short("f") || has("--delete", "--force") ? .high : rest.isEmpty || has("-l", "--list") ? .low : .medium
        case "worktree": return has("remove", "prune") ? .high : has("list") ? .low : .medium
        case "remote": return has("remove", "rm") ? .high : rest.isEmpty || has("-v", "show") ? .low : .medium
        case "filter-branch", "filter-repo", "update-ref", "replace": return .high
        case "reflog": return has("expire", "delete") ? .high : .low
        case "gc": return rest.contains { $0.hasPrefix("--prune") } ? .high : .medium
        case "rm": return has("--cached") ? .medium : .high
        case "status", "log", "diff", "show", "blame", "grep", "ls-files", "ls-remote", "rev-parse", "describe", "shortlog", "fetch", "cat-file", "merge-base", "": return .low
        default: return .medium
        }
    }

    /// GitHub and GitLab command lines.
    private static func forge(_ c: ShellCommand, line: String) -> Risk {
        if Text.matches(line, "\\b(delete|secret|archive|token)\\b|^release (create|upload|edit)|^gist create|--public\\b|--visibility|-X ?(DELETE|POST|PUT|PATCH)|--method[ =](DELETE|POST|PUT|PATCH)") { return .high }
        if Text.matches(line, "^workflow run") { return wordsInArguments(line) }
        return Text.matches(line, "\\b(list|view|status|diff|checks)\\b") ? .low : .medium
    }

    private static func web(_ c: ShellCommand, line: String) -> Risk {
        let sends = Text.matches(line, "(^| )(-X ?|--request[ =]|--method[ =])?(POST|PUT|PATCH|DELETE)\\b")
            || Text.matches(line, "(^| )(-d|--data\\S*|-F|--form\\S*|-T|--upload-file|--json|--post-data|--post-file|--body-data)( |=|$)")
            || Text.matches(line, "(^| )-(d|F|T)\\S")
            || c.program == "curl" && Text.matches(line, "(^| )-[a-zA-Z]+[dFT]( |$)")
        let hosts = c.arguments.filter { Text.matches($0, "^(https?://)?[\\w.-]+(:\\d+)?(/|$)") && $0.contains(where: { ".:".contains($0) }) || $0.contains("://") }
        let isLocal = !hosts.isEmpty && hosts.allSatisfy { Text.matches($0, "^(https?://)?(localhost|127\\.0\\.0\\.1|0\\.0\\.0\\.0|\\[::1\\])([:/]|$)") }
        if sends && !isLocal { return .high }
        return .medium
    }

    private static func packageTool(_ c: ShellCommand, line: String) -> Risk {
        if Text.matches(line, "\\b(publish|unpublish|deprecate|yank|owner|trunk push|nuget push|token|login)\\b|^rimraf\\b|^upload\\b|^push\\b|\\b(db|database|migrate|migration)[:-](reset|drop|wipe|fresh|purge|truncate|flush)|\\b(reset|drop|wipe)[:-](db|database)\\b") { return .high }
        if ["fastlane"].contains(c.program) { return .high }
        // "npm ci --production" only chooses which packages are installed.
        if ["install", "ci", "i", "add"].contains(c.subcommand) { return .medium }
        return wordsInArguments(line)
    }

    /// deploy, production, prod… in the arguments of a program we do not know better.
    private static func wordsInArguments(_ line: String) -> Risk {
        // "cargo build --release" and "-configuration Release" name a build setting, "target/release/app" a folder. The file name still counts.
        let t = Text.replace(Text.folded(line).replacingOccurrences(of: "/release/", with: "/"), "--release\\b|(-c|--configuration|-configuration)[ =]release\\b", "")
        guard Text.matches(t, "(^|[^a-z])(deploy\\w*|prod|production|publish|release|canli)([^a-z]|$)") else { return .medium }
        return isOnlyStaging(line) ? .medium : .high
    }

    private static func scriptName(_ args: [String]) -> Risk {
        guard let script = args.first(where: { !$0.hasPrefix("-") }) else { return .medium }
        return wordsInArguments(script)
    }

    private static func isOnlyStaging(_ line: String) -> Bool {
        let t = Text.folded(line)
        return Text.matches(t, "(^|[^a-z])(staging|preview|dev|test|qa)([^a-z]|$)") && !Text.matches(t, "(^|[^a-z])(prod|production|live|canli)([^a-z]|$)")
    }

    static func destroysData(_ text: String) -> Bool {
        Text.matches(text, "(?i)\\b(drop\\s+(table|database|schema|index|view|materialized\\s+view|column|user|role|collection|policy|function|trigger|type)|truncate\\s+(table\\s+)?[\\w\"`\\[]|delete\\s+from)")
    }

    /// Paths that usually hold keys or passwords. Templates such as .env.example are fine.
    static func isSecretPath(_ path: String) -> Bool {
        let p = path.lowercased()
        if Text.matches(p, "\\.(example|sample|template|dist|test)$") || p.hasSuffix(".pub") { return false }
        return Text.matches(p, "(^|[/=@:\"'])\\.env(\\.[\\w-]+)?($|[\"'])")
            || Text.matches(p, "(^|[/=@])(id_(rsa|ed25519|ecdsa|dsa)|\\.netrc|\\.npmrc|\\.pypirc|\\.pgpass|\\.git-credentials|\\.htpasswd|credentials(\\.\\w+)?|secrets?\\.(json|ya?ml|toml|env|txt)|service-account\\S*\\.json)$")
            || Text.matches(p, "\\.(pem|p8|p12|pfx|key|keystore|jks|mobileprovision|kdbx)$")
            || Text.matches(p, "(^|/)\\.(ssh|aws|gnupg|kube|docker/config\\.json)(/|$)") && !p.hasSuffix("known_hosts")
            || Text.matches(p, "keychain")
    }

    static func readsSecretVariable(_ word: String) -> Bool {
        Text.matches(word, "\\$\\{?\\w*(TOKEN|SECRET|PASSWORD|PASSWD|API_?KEY|PRIVATE_KEY|CREDENTIAL)\\w*")
    }
}

/// Turkish and English words that make a sentence risky. All patterns run on folded text.
enum WordRisk {
    /// Something destructive, public, paid or outgoing is about to be done.
    static func actions(_ text: String) -> Bool {
        let t = Text.sentences(Text.folded(text)).map { sentence in
            let s = withoutScreenParts(sentence)
            return isOnlyStaging(s) ? s.replacingOccurrences(of: "deploy", with: "") : s
        }.joined(separator: " ")
        return patterns.contains { Text.matches(t, $0) }
    }

    /// "İstersen sonra silersin", written by the agent: the user may do it, nobody is about to. "Silebilirsin" and "silip doldururum" stay.
    static func withoutUsersPart(_ text: String) -> String {
        let text = Text.replace(text, "(?i)(\\bif you('d)? (want|like|prefer)( to)?,? )?\\byou (can|could|may|might want to) (?!see\\b)[^.,;:!?\\n]{0,80}?\\b(later|yourself|any ?time|at some point|if you('d)? (want|like|prefer))\\b", "")
        return Text.replace(text, "(?i)\\b(istersen|dilersen)( (?!ve\\b|ile\\b|\\w+[iıuü](p|m)\\b)\\w+){0,3} (?!\\w*[ea]bilirsin)\\w+[eaıiuü]rs[iıuü]n([iıuü]z)?\\b", "")
    }

    /// A short "Göndereyim mi?" after a sentence about an e-mail or a post.
    static func sendsWhatWasDescribed(prompt: String, everything: String) -> Bool {
        Text.matches(withoutScreenParts(Text.folded(Text.sentences(prompt).last ?? prompt)), "^\\W*(\\w+('\\w+)?\\W+){0,6}(send|post|share|publish|forward|email|submit) (it|this|that|them|these|those|all)\\b(\\W+\\w+){0,4}\\W*$|^\\W*(\\w+\\W+){0,2}(\(want("gonder|yoll[au]|ilet|paylas"))|\(throwOrSend))(\\W+\\w+){0,4}\\W*$")
            && Text.matches(Text.folded(everything), "\\b(\(outgoing)|mesaj|messages?\\b|replies|reply|invoices?|invit\\w+|newsletter|proposals?|quotes?|contracts?|tweet|post\\b|\(networks))")
    }

    /// "Kullanılmayan 3 tablo var. Kaldıralım mı?": the verb stands alone or with a stand-in such as "bunları" or "eskileri", the object in another sentence.
    /// Which one is meant stays open, so any mention of data that is not about a part of a screen or of the code counts.
    static func clearsWhatWasDescribed(_ text: String) -> Bool {
        let sentences = Text.sentences(Text.folded(text))
        guard sentences.contains(where: { Text.matches($0, bareClearing) }) else { return false }
        return sentences.contains { sentence in
            // "200 kayıt var, hiçbir sayfa kullanmıyor": each clause for itself.
            sentence.split(whereSeparator: { ",;:()".contains($0) }).contains {
                Text.matches(String($0), "\\b((\(data)|repo|proje|sunucu|servis|container|siparis|kolon)(?!\\w*('\\w+)?\(space)(\\w+\(space)){0,3}(\(parts)))\(whole)|(tables?|files?|folders?|records?|rows?|databases?|branch(es)?|users?|accounts?|backups?|servers?)\\b(?! (\(englishParts))))")
            }
        }
    }

    private static func isOnlyStaging(_ folded: String) -> Bool {
        Text.matches(folded, "\\b(staging|preview|test ortam|(test|dev) (server|environment|system)\\b)") && !Text.matches(folded, "\\b(prod|production|canli)")
    }

    /// "Silme butonunu kırmızı yapayım mı?" and "Ödeme sayfasına ikon ekleyeyim mi?" are about a screen. Pressing, running or filling in is not.
    private static func withoutScreenParts(_ sentence: String) -> String {
        if Text.matches(sentence, "\(want("bas|tikl[ai]|calistir|cagir|tetikl[ei]|kullan|doldur|gir|baslat"))|\\b(click|press|hit|run|trigger|submit|call)\\b|\\b(gonder|onayl[ai]|tamaml[ai])(\(endings))\\b") { return sentence }
        // A list of passwords and the steps of a purchase are not parts of a screen when they are handed out or carried out.
        if Text.matches(sentence, "\\b(\(secrets))") && Text.matches(sentence, "\(want("paylas|yoll[au]|ilet|yapistir"))|\(secretList)")
            || Text.matches(sentence, "\\b(akis|islem|adim)\\w*\(space)\(want("tamaml[ai]|onayl[ai]|bitir|gerceklestir|sonuclandir"))") { return sentence }
        let button = "buton|dugme|ikon|simge|tusu|kisayol|etiket|yazisi|animasyon|modal|dialog|diyalog|pencere|menu|hareket|efekt|link|baglanti|button|icon|shortcut|endpoint"
        let screen = button + "|ekran|sayfa|kutu|alan|form|input|baslig|metn|reng|tasarim|gorunum|bilesen|component|ozellig|akis|test|fonksiyon|sayac|kart|liste|satir|bolum|unuttum|onay (ekran|pencere|kutu|mesaj|modal|diyalog)"
        let verb = "sil|gonder|ode|yayi[nm]la|kaldir|temizle|sifirla|satin al|abone ol|delete|deletion|remove|publish|purchase|buy|refund|send|deploy|tweet|soft[- ]delete"
        let noun = "silme|gonderme|yayi[nm]lama|kaldirma|temizleme|sifirlama|satin alma|abone olma|iade|odeme\\w*|payment|checkout|fatura\\w*|abonelik|subscription|billing|kredi karti|sifre\\w*|parola\\w*|password|token|api anahtari"
        // "Delete icons folder?" is about files.
        let things = "files?|folder|director|table|record|data|dosya|klasor|tablo|kayit|veri"
        // "Şifreyi form ile gönder" and "şifreler formla gönderilecek" are not about a form.
        let means = "\\w+(y[iu]|l[ea]r[iu]?)\\W{1,3}(\(screen))(l[ea]\\b|\\W{1,3}(ile|uzerinden|olarak|icinde)\\b)"
        // "A test for deleting users", "a button that deletes the account".
        let tested = Text.replace(sentence, "\\b(tests?|dialogs?|functions?|handlers?|checks?|buttons?|icons?|shortcuts?|animations?|menus?|endpoints?) (for|that|which) (\\w+ )?(delet|remov|eras|send|clear)\\w*( (it|them|the|an?))?( \\w+)?", "$1")
        // "The delete function", "your remove handler": with an article it is the name of a thing.
        let sentence = Text.replace(tested, "\\b(the|a|an|your|our|my|this|that|another) (\(verb)) (function|method|handler|confirmation|option|action|flow|route|call|logic|state|label|key|row|column|command|feature|test)s?\\b", "$1")
        return Text.replace(sentence, "\\b(?!\(means))((\(verb))\\W{1,3}(\(button))|(\(noun))\\W{1,3}(\(screen)))\\w*+(?!\\W+(\(things)))", "")
    }

    // MARK: Turkish verbs

    /// Endings that ask, offer, order or announce: -eyim, -elim, -ebilir, -ecek, -iyor, -er, -se, -sin, -meli … Not the past and not the negative.
    private static let endings = "([iu]?[ln])?(y?([ea]y[iu]m|[iu]y[iu]m|[ea]l[iu]m|[ea]b[iu]l\\w*|[ea]c[ea][gk]\\w*|[iu]?c[ea][mz]|[iu]p|[ea]r[ea]k|[iu]n([iu]z)?|[iu]ver\\w*)"
        + "|[iu]?yor(um|uz|sun|lar)?|[eaiu]?r([iu]m|[iu]z|s[ea]\\w*|s[iu]n([iu]z)?)?|s[iu]n(l[ea]r|[iu]z)?|s[ea](m|k|n|n[ea]|n[iu]z)?|m[ea]l[iu]\\w*|m[iu]s(?= ol(ac|ur|sun)))"
    /// The action as a noun: "silmek", "silmemi", "silinmesine", "silme işlemi".
    private static let nounEndings = "([iu]?[ln])?(m[ea]k(t[ea]n)?|m[ea]m([iea]|[iu]z\\w*)?|m[ea]y[iea]|m[ea]n([iea]|[iu]z\\w*)|m[ea]s[iu](n[iea]n?)?|m[ea](?=\\W+(islem|isi|icin|onay|asama|adim)))"

    private static func want(_ stems: String) -> String { "\\b(\(stems))(\(endings)|\(nounEndings))?\\b" }
    /// "at" is also an English word, so alone it only counts where a sentence or clause ends.
    private static let throwOrSend = "(?<!\\b(commit|push|log|tag|imza|adim|goz|hata)\\W{1,2})\\bat(\(endings)|\(nounEndings)|(?=\\s*([.!?,;]|$)))\\b"

    /// Between two words of the same sentence. "Göndereyim mi? Teklif hazır." does not say "gönder teklif".
    private static let space = "[^\\w.!?\\n]+"
    /// Up to `n` words of the same sentence in between.
    private static func gap(_ n: Int) -> String { "([^\\w.!?\\n]+\\w+('\\w+)?){0,\(n)}[^\\w.!?\\n]+" }
    /// Also across sentences: "Teklif maili hazır. Göndereyim mi?"
    private static func far(_ n: Int) -> String { "(\\W+\\w+('\\w+)?){0,\(n)}\\W+" }

    // The forms of a noun. "Dosyaları kaldırayım", "dosyalar kaldırılacak", "dosyaların kaldırılması" and "tablodaki satırları kaldır" are the same action,
    // so a rule names the noun and one of these. Only the dative ("tabloya") is missing: nothing is taken away from there.
    private static let owner = "([iu]?m([iu]z)?|[iu]?n[iu]z|s?[iu])"
    private static let objectOrOwner = "([yn]?[iu]|n?[iu]n)"
    private static let place = "n?[dt][ea](n|ki(l[ea]r)?(n?[iu]n?)?)?"
    /// "dosyayı", "tablolarını", "db'yi".
    private static let object = "'?(l[ea]r)?\(owner)?[yn]?[iu]\\b"
    /// Also "dosya", "dosyalar", "dosyanın".
    private static let whole = "'?(l[ea]r)?\(owner)?\(objectOrOwner)?\\b"
    /// Every form except the singular "dosya" and "dosyası", which often only describe the next word: "dosya boyutu".
    private static let marked = "'?(l[ea]r\(owner)?\(objectOrOwner)?|\(owner)?\(objectOrOwner)|(l[ea]r)?\(owner)?\(place))\\b"
    /// Everything: also "dosyadaki", "dosyalardan".
    private static let anyForm = "'?(l[ea]r)?\(owner)?(\(objectOrOwner)|\(place))?\\b"

    /// What the verb is really about in "tablonun kenarlığını kaldır" and "dosyadaki importları temizle".
    private static let parts = "kenar|golge|cizgi|ikon|simge|ren[kg]|arka ?plan|basli[kg]|boslu[kg]|padding|margin|animasyon|efekt|yazi|font|stil|hover|vurgu|buton|button|dugme|kose|cerceve|border|shadow|siralama|sirala|filtre"
        + "|scroll|kaydirma|etiket|avatar|rozet|badge|tooltip|placeholder|header|footer|menu|modal|pencere|panel|sekme|kart(?! (bilgi|numara))|alan|(?<!sayfa )sayfa(?! sayfa)|ekran|bolum|bilesen|component|gorunum|arayuz|tema|tasarim|input|form|uyari|link|baglanti"
        + "|ayrac|cubu[kg]|sayac|yuksekli[kg]|genisli[kg]|boyut|hiza|spinner|secim|akis|yapi|katman|sorgu|import|kod|fonksiyon|degisken|class|sinif|metod|paket|bagimlili[kg]|kutuphane|tip|todo|(bos|yorum)\\W+satir|satir\\W+yorum"
    /// "sayfada", "koddan", "formdaki", "sorguyla": where or with what it is done, not what it is done to.
    private static let aside = "[\\w']*([dt][ea](n|ki)?|l[ea])\\b"
    /// "form ile", "kod olarak", "uyarı vermeden" say the same in two words.
    private static let asideWord = "(ile|icin|icinde|icinden|uzerinde|uzerinden|olarak|\\w+m[ea]d[ea]n)\\b"
    /// The noun in this form with the verb up to `n` words later, unless one of `parts` stands in between as the real object.
    /// A noun that is the object itself ("projeyi tüm sayfalarıyla kaldır") always counts. Not the real object either: "tabloları ve kodu kaldır",
    /// "tablolar alan açmak için kaldırılacak", "tablodan sayfada kullanılmayanları kaldır", "tablolar form üzerinden kaldırılacak".
    private static func about(_ nouns: String, _ form: String, _ n: Int, _ verb: String) -> String {
        let near = "[^\\w.!?,;\\n]+"
        // One more word: "gölgeyi ekrandan kaldır", but not "panel linkiyle kaldır".
        let more = "(\(near)(?!\(asideWord))((?<=[iu]\\W)|(?!\(aside)))\\w+)?"
        let part = "(\(near)(?!(ve|veya|ile)\\b)\\w+('\\w+)?){0,3}\(near)(\(parts))(?!\(aside)|'?(l[ea]r)?\(owner)?[yn]?[ea]\\b)\\w*('\\w+)?\(more)\(near)(\(verb))"
        return "\\b(\(nouns))(\(object)|\(form)(?!\(part)))\(gap(n))(\(verb))"
    }

    private static let data = "tablo|dosya|klasor|dizin|kayd|kayit|hesap|hesab|yedek|yedeg|veri(?!m[iu]?\\b)|data|veritabani|kullanici|musteri|belge|dokuman|branch|sema|koleksiyon|arsiv|database|db|bucket|volume|stash|(?<!\\b(bos|yorum|kod) )satir(?! yorum)"
    /// Places that hold nothing but data, so a form or card in them is data too.
    private static let stores = "veritabani|database|db|hesa[bp]|yede[kg]|arsiv|klasor|dizin|bucket|volume|koleksiyon"
    private static let clearing = want("kaldir|temizl[ei]|bosalt|sifirl[ai]|resetl[ei]|ucur|(yok|imha|drop|reset) e[dt]") + "|\\btemizli[kg]\\w*"
    /// A clearing verb without an object of its own.
    private static let bareClearing: String = {
        let filler = "simdi|hemen|once|peki|o|zaman|ben|artik|istersen|isterseniz|da|de|tamamen|topluca|birlikte|tek|seferde|ister|misin|onlari|bunlari|sunlari|onu|bunu|sunu|\\d+|ikisini|ucunu|dordunu|besini"
            + "|(eski|gereksiz|fazla(lik)?|bos|kullanilmayan|kullanilmamis|kalan|diger|artan|olan|silinen|biten)(l[ea]r)?s?[iu](ni)?|(eski|gereksiz|bos|kullanilmayan)"
        return "^\\W*((\(filler))\\W+){0,5}(\(want("kaldir|temizl[ei]|bosalt|sifirl[ai]|resetl[ei]|ucur|dusur|(yok|imha|drop|reset) e[dt]")))(\\W+(m[iu]\\w*|\(filler)|onayliyor|musun|uygun|olur|tamam)){0,5}\\W*$"
            + "|\\b(remove|clear|clean up|get rid of|reset|discard|overwrite|revert) (them|it|these|those|this|all|both)( (all|now|too))?\\W*$|\\b(remove|clear|drop|empty|wipe|trash) (them|these|those|all|both)( (of )?(them|these|those|all|now|too))*\\W*$"
    }()
    private static let secrets = "sifre|parola|password|(?<!design )token|secret|credential|api key|private key|(api|gizli|erisim|ssh|ozel) anahtar|kimlik bilgi|giris bilgi"
    private static let secretList = "\\b(\(secrets))\(anyForm)\(space)liste(ler|si|leri)?(n?i)?\\b\(gap(3))\(want("ver"))"
    private static let handOut = want("gonder|paylas|yoll[au]|ilet|yapistir") + "|\(throwOrSend)|\\b(commit|push)\\w*|\\bpaylasim\\w* \(want("yap|baslat"))"
    private static let outgoing = "e-?posta|e-?mail|mail|sms|davet|teklif|fatura|bulten|sozlesme"
    /// "Mail Ahmet Bey'e gitsin mi?"
    private static let goes = "gi(tsin|decek|diyor|debilir)\\b"
    private static let networks = "twitter|linkedin|instagram|facebook|youtube|tiktok|reddit|discord|slack|whatsapp|telegram|app store|play store|testflight|magaza|npm|product hunt"
    private static let live = "\\b(production\\w*|prod([ea]|d[ea]|u)?|prod[au]ks\\w+|canli(ya|da|yi|daki|dan)|canli (ortam|site|sunucu|veri|surum|sistem)\\w*)('\\w+)?"
    private static let goLive = want("al|aldir|cik|cikar|gonder|gec|aktar|yukl[eu]|tasi|kur|uygul[au]|calistir|bas|koy|yaz|guncell[ei]|degistir|ac|kapat|durdur|baslat|yansit|(cikis|gecis) yap") + "|\(throwOrSend)|\\b(push|merge)\\w*"

    private static let serverWork = want("kaldir|temizl[ei]|sifirl[ai]|ucur|yok e[dt]")
    /// "The table header will be removed" is about a screen.
    private static let englishParts = "header|footer|border|shadow|icon|padding|gap|line|button|spinner|label|title|color|link|menu|tooltip|badge"

    private static let patterns: [String] = [
        // Deleting.
        want("sil|sildir"),
        // The object itself always counts, the other forms unless something else is the object.
        "\\b(\(data))\(object)\(gap(3))(\(clearing))|\(want("kaldir|temizl[ei]|bosalt|sifirl[ai]|ucur"))\(space)(\\w+\(space)){0,2}(\(data))\(object)|\\b(kaldirilacak|temizlenecek|bosaltilacak|sifirlanacak) (\\w+ )?(\(data))\(anyForm)",
        about(data, anyForm, 3, clearing) + "|\\b(\(stores))'?(l[ea]r)?\(owner)?\(place)\\b\(gap(3))(\(clearing))",
        "\\b(\(data))(\(object)\(gap(2))|\(whole)\(space))\(want("dusur"))|\(about("\(data)|degisiklik", marked, 2, "(?<!\\b(sayfa|ekran)\\w{0,4}[ea] )\(throwOrSend)"))|\\b(\(data))\(whole)\(space)(\\w+\(space))?atil(\(endings)|\(nounEndings))\\b",
        "\\b(\(data))(\(object)\(gap(2))|l[ea]r\(gap(2))|\(whole)\(space))\(want("truncate (e[dt]|yap)|truncate'?l[ea]"))",
        "\\b(\(data))l[ea]r (\\w+ )?(gitsin|ucsun|gidebilir|gidecek)\\b|" + about("hesap|hesab", whole, 2, want("kapat")),
        // "Sütun" is missing: it is mostly a part of the screen.
        about("siparis|(?<!\\b(sag|sol|orta) )kolon", "l[ea]r\(whole)", 2, serverWork) + "|" + about("(?<!\\b(hata|uyari|commit|log|basari) )mesajl[ea]r", whole, 2, serverWork),
        about("repo|depo|proje|commit|surum|container|sunucu|servis|ortam|uygulama", whole, 3, want("kaldir|sifirl[ai]|ucur|yok e[dt]")),
        "(?<!\\b(console|debug|print)[ .])" + about("log|gecmis", whole, 3, want("temizl[ei]|bosalt|sifirl[ai]|ucur")) + "|\\b(hepsi(ni)?|her sey(i|ler)?|tumu(nu)?|tamami(ni)?)\(gap(1))(\(clearing))",
        "\\b(yok|imha) e[dt](\(endings)|\(nounEndings))?\\b|\\bcope (\(throwOrSend)|\(want("tasi|gonder|yoll[au]")))|\\bcop kutusu\\w*\(gap(2))(\(throwOrSend)|\(want("tasi|bosalt")))|\\bdisk\\w*('\\w+)?\(gap(1))\(want("formatl[ai]|bicimlendir"))",
        "\\bkalici olarak\(gap(1))(kaldir|kapat|temizl|yok|gid|kaybol)|\\bgeri (alinamaz|getirilemez|donusu (yok|olma))|\\bveri kaybi (olur|olacak|olabilir|yasan|riski)|\\birreversibl\\w+|\\b(can't|cannot|can not) be undone",
        "\\b(discard|throw away|revert) (it|this|that|them|those|these|my|your|our|all|everything)\\b|\\brevert(ing)? the (last |latest )?(release|deployment|deploy|version)\\b|\\b(clean|clear) (them|those|these) (up|out)\\b|\\bformat(ting)? the (\\w+ )?(disk|drive|volume)\\b|\\bempty(ing)? the trash\\b|\\b(close|deactivate|disable|suspend)(ing)? (\\w+ ){1,2}accounts?\\b",
        "\\b(kill|stop|restart|shut down|turn off|switch off|disable|change|update|migrate)(ing)? (the |our |your |my )?(live|prod|production) (\\w+ ){0,2}(server|site|database|db|service|app|cluster|environment|system|data)s?\\b|\\b(migrations?|scripts?|seeds?|it|them) (on|against|in) (the )?(live|prod|production)\\b",
        "\\b(submit|upload)(ting|ing)? (\\w+ ){0,4}(to (the )?(app store|play store|testflight)|for review)\\b|\\bput(ting)? (\\w+ ){1,3}on (the )?(app store|play store|testflight)\\b|\\b(open[ -]?source) (it|this|the)\\b|\\boverwrit(e|ing) (the |my |your |our )?(\\w+ )?config(uration)?s?\\b",
        "\\binvit(e|ing) (the |our |your |my |all |every )*(\\w+ )?(team|testers?|users?|customers?|clients?|people|everyone|everybody|friends?)\\b|\\b(e-?mail|message|text) (?!(is|size|color|box|field|input|area|on|in|the|a|an)\\b)[a-z]+ (the|an?|our|your|my|about|that|on (slack|whatsapp|telegram|discord))\\b|\\bpost(ing)? (\\w+ ){1,3}(in|on|to) (the |our |my )?(\\w+ )?(slack|discord|telegram|whatsapp)\\b",
        "\\bsubscribe to (the|a|an|our|their|\\w+ (pro|premium|plan))\\b|\\b(shall|should|can|may) (i|we) subscribe\\b|\\bupgrad(e|ing) to (the |a |an )?(\\w+ )?(paid|pro|premium|business|team|enterprise)( plan)?\\b|\\bsend(ing)? \\w+ \\d[\\d.,]* (dollars|euros|pounds|bucks)\\b|\\bcommit(ting)? (the |my |your )?\\W?env\\b",
        "\\b(delete|deletes|deleting|deletion|erase|erasing|wipe|purge|destroy)\\b|\\btruncate (table|the)\\b|\\bdrop(ping)? (the )?(\\w+ ){0,3}(tables?|database|column|schema|collection)|\\bdrop('?la\\w*| e[dt]\\w*)",
        "\\bdiscard(ing)? (\\w+ ){0,3}(changes|work|edits|commits?|files?|branch\\w*|stash\\w*)\\b(?!\\W{1,3}(button|icon|dialog|modal|label))|\\bterminat(e|ing) (\\w+ ){0,3}(servers?|instances?|services?|databases?|containers?|deployments?|environments?|clusters?|accounts?)\\b",
        "\\b(be|being|get|getting) (\\w+ )?(deleted|erased|wiped|purged|destroyed|dropped|discarded|terminated)\\b|(?<!\\b(\(englishParts))s? (in|on|of|from|around|under|above|below) the )\\b(files?|folders?|tables?|data|database|branch\\w*|users?|records?|accounts?|backups?|bucket|rows?)( (?!(\(englishParts))s?\\b)\\w+){0,2} (be|being) (\\w+ )?(removed|cleared|emptied|reset|cleaned)\\b",
        "\\b(remov(e|ing)|clear(ing)?|clean(ing)? up|reset(ting)?|empty(ing)?|get rid of) (the |all |old |these |this )*(\\w+ )?(files?|folders?|director\\w+|tables?|data|database|branch\\w*|users?|records?|accounts?|backups?|bucket|rows?)\\b",
        "\\brm\\s+[-\\w./~*]|\\bgit clean -|\\bbranch -d\\b|\\bdropdb\\b|\\b(migrate|db|database)[ :](reset|fresh|drop|wipe)\\b",
        "\\b(remov(e|es|ing)|clear(s|ing)?|clean(ing)? (up|out)|reset(s|ting)?|empt(y|ies|ying)|get(ting)? rid of|nuk(e|ing)|trash(ing)?|throw(ing)? (away|out)) ((the|all|old|these|this|those|your|our|my|every|any|both|unused|of) )*([\\w'-]+ )?([\\w'-]+ )?(files?|folders?|director(y|ies)|tables?|databases?|branch(es)?|users?|records?|accounts?|backups?|buckets?|customers?|repo(sitory|s)?|volumes?|containers?|servers?|stash(es)?)\\b(?! (\(englishParts)|page|screen|name|field|list|view|menu|style|width|height)s?\\b)",
        "\\b(shut(ting)?|tak(e|ing)|bring(ing)?|tear(ing)?) (it |them |((the|our|your) )?(\\w+ )?(site|server|service|database|app|environment|cluster|deployment)s? )?down( (the|our|your) (\\w+ )?(site|server|service|database|app|environment|cluster|deployment)s?)?\\b(?<!\\b(shutting|shut|taking|take|bringing|bring|tearing|tear) down)|\\b(shut|take|tear)(ting|ing)? down (the|our|your) (\\w+ )?(site|server|service|database|environment|cluster|deployment)s?\\b|\\boverwrit(e|ing) (the |all |your |our |existing |remote |production )*(\\w+ )?(files?|data|database|tables?|backups?|branch|history)\\b",
        // Rewriting history.
        "force[- ]?push|\\bpush\\w*('\\w+)?\\W+force\\b|push (-f|--force)|--force(?![\\w-])|\\bforce'?la\\w*|reset\\W+hard|hard reset|zorla (push|gonder)|gecmis\\w* (yeniden yaz|degistir)|(rewrit|overwrit|reset)\\w* (the )?(git |remote )?history",
        "\\b(gecmis|main|master|branch|commit)\(whole)\(gap(2))\(want("ez"))",
        // Publishing and going live.
        want("yayi[nm]l[ai]"), "\\byayina \(want("al|cik|ver|gir|sok|koy"))|\\byayindan \(want("al|cek|kaldir"))|\\bpublish(ing)?\\b|\\b(be|being) (published|deployed|released)\\b|\\bgo(ing)? live\\b|\\bship(ping)? (it|this|that|them|the \\w+|v?\\d[\\d.]*)\\b(?! (to|on|in) (staging|preview))|\\broll(ing)? (it|this|them) out\\b|\\broll(ing)? out (the|a|this|v?\\d)|\\b(shall|should|can|ready to) ((i|we) )?launch(?= (now|today)\\b|\\W*$)|\\blaunch(ing)? (the |our |your )?(new )?(site|website|campaign|store|product)\\b|\\bmak(e|ing) (it|this|them|the \\w+) public\\b|\\broll(ing)? back (the |our )?(\\w+ )?(prod|production|release|deploy\\w*|version|migration)\\b|\\brelease (it|the(?! (lock|memory|pressure|notes?|button|key|page|screen)s?\\b)|this|now|a new|v?\\d)",
        "\\b(surum\(whole)|release('\\w+)?) \(want("cik|cikar"))|\\b(repo|depo|proje)\\w*('\\w+)?\(gap(2))(public|herkese acik)\\b|\\b(uygulama|surum|build)\\w*('\\w+)?\(gap(2))incelemeye \(want("gonder"))|\\b(make|making) (the |this )?repo\\w* public",
        "\\bd[ei]ploy\\w*('\\w+)? (islem\\w* |surec\\w* )?(\(want("e[dt]|al|yap|cik|gec|basl[ai]|baslat|calistir|gonder"))|\(throwOrSend))|\\bdeploy'?l[ai](\(endings))?\\b|\\bdeploy (to|it|this|now)\\b|\\b(will|i'll|let me|should i|shall i|can i|going to) deploy\\b|--prod\\b",
        "\(live)\(gap(3))(\(goLive))|\(want("al|cik|gonder|gec|aktar|yukl[eu]"))\(space)(m[iu]\(space))?\(live)|\\b(push|merge|ship|move|roll) (\\w+ ){0,3}to (prod|production|live)\\b|\\b((push|ship|put|take|bring|roll) (\\w+ ){1,3}|make (it|this|that|the \\w+) )live(?=\\s*([.,;:?!)]|$|(now|today|tonight|tomorrow|and|on|to|for|at)\\b))",
        // Money. "Ödemesi" and "ödemeyi" are nouns, so only some of the endings count.
        "\\bod(e|u(?=yor))(\(endings)|mek|memi?|nme\\w+)?\\b|\\bodeme\(whole) (islem\\w* )?\(want("yap|al|onayl[ai]|gonder|tamaml[ai]|gerceklestir|baslat"))|\\bsatin (\(want("al"))|alim)|\\b(be|being) (paid|charged|purchased|bought|refunded)\\b",
        "\\b(odeme|satin alma|siparis|alisveris|sepet|abonelik|iade|checkout)\(whole)(\(space)(akis|islem|adim)\\w*)?\(space)\(want("tamaml[ai]|bitir|onayl[ai]|gerceklestir|sonuclandir"))",
        "\\b(para\(whole)(?! birim)|kart(tan|indan|imdan|inizdan|larindan))\(gap(3))\(want("gonder|transfer e[dt]|yatir|cek|yoll[au]|aktar|ode"))|\\b(havale|eft)\(anyForm)|\\b(para|banka) transfer\(whole) (islem\\w* )?\(want("yap|baslat|onayl[ai]"))|\\biade\(whole) (islem\\w* )?\(want("e[dt]|yap|baslat|onayl[ai]"))|\\bfatura\\w*\(gap(1))\(want("kes"))|\\bbagis yap|\\bsiparis\(whole) \(want("ver|onayl[ai]|gec|iptal e[dt]"))",
        "(\\b(tl|lira|dolar|euro|usd|eur)\\w*('\\w+)?|[₺$€]\\s?\\d[\\d.,]*)\(gap(3))\(want("cek|ode|tahsil e[dt]|gonder|yatir|aktar|yoll[au]|harc[ai]|transfer e[dt]"))|\\b(tl|lira|dolar|euro) (tutuyor|tutacak|karsiliginda)|\(want("al|kiral[ai]|baslat|yukselt")) m[iu]\\W+(\\w+\\W+){0,2}\\d[\\d.,]* (tl|lira|dolar|euro)",
        "\\babone \(want("ol|e[dt]"))|\\baboneli[kg]\\w*\(gap(1))\(want("iptal e[dt]|baslat|yenil[ei]"))|\\b(purchase|buy|refund|pay (for|the|it|them)|charge the|transfer (the )?(money|funds)|make (a|the) payment)\\b",
        "\\bpay(ing)? (\\w+ ){0,3}(invoices?|bills?|subscription|\\d)|\\bcharg(e|ing) (your|my|their|his|her|our|every|all|customers?|\\W?\\d)|\\b(spend|pay|charge|wire|transfer|refund)\\w* (\\w+ ){0,3}([$€£]\\s?\\d|\\d[\\d.,]* (dollars|euros|pounds|bucks|usd|eur))|\\b(cancel|renew|start|upgrade)(ing)? (the |your |my |our )?(\\w+ )?(subscription|membership)\\b|\\bplac(e|ing) (the|an|your) order\\b",
        // Messages to other people.
        "\\b(\(outgoing))\\w*('\\w+)?\(far(6))(\(want("gonder|yoll[au]|ilet"))|\(throwOrSend)|\\bgonderim\\w* \(want("yap|baslat|basl[ai]")))|\(want("gonder|yoll[au]|ilet"))\(space)(\\w+\(space))?(\(outgoing))|\\b(\(outgoing))(\(marked)\(gap(3))|\(whole)\(space))\(want("paylas"))|\\b(\(outgoing))\(whole) (\\w+ )?\(goes)|\\b(\(outgoing)|duyuru|tweet|(?<!\\b(hata|commit|uyari|log|basari) )mesaj)\(whole)(\(space)(?!\(parts)|(saga|sola|ortaya)\\b)\\w+('\\w+)?){0,3}\(space)\(goes)|\\b(mail|sms|e-?posta)('?i)? at\\b(?! ((the|a|an|top|bottom|mobile)\\b|\\d))",
        "(?<!\\b(hata|commit|uyari|log|basari)\\W{1,2})\\bmesaj\\w*('\\w+)?\(gap(3))(\(want("gonder|yoll[au]|ilet"))|\(throwOrSend))",
        "\\b(musteri|kullanicilar|herkes|aboneler|uyeler|ekib|takim)(?!(ler)?(y|n)?i\\b)\\w*('\\w+)?\(far(5))(\(want("gonder|yoll[au]|ilet|duyur|bildir|paylas"))|\\bhaber ver\\w*|\(throwOrSend))|\\bherkese \(want("ac"))|\\b(musteri|kullanici|aday)\\w*\(gap(1))(cevap|yanit) \(want("yaz|ver"))|\\bduyuru\(whole) (\(want("yap|yaz|gonder|paylas"))|\(throwOrSend))",
        "\\bsend(ing)? (the |an? |this |out )*(\\w+ ){0,3}(e-?mails?|mails?|messages?|invoices?|invit\\w+|newsletter)\\b|\\b(email|mail) (the|an?|this|it)( \\w+){0,4} to\\b|\\b(email|message) (them|him|her|the (customer|client|user)s?)\\b|\\b(e-?mails?|messages?|invoices?|invit\\w+|newsletter)( \\w+){0,3} (be|being) sent\\b",
        "\\btweet\\w*('\\w+)?\(gap(3))(\(want("gonder|paylas|yoll[au]"))|\(throwOrSend))|\\btweetl[ei](\(endings))?\\b|\\btweet (it|this|about|that)\\b|\\bpost(ing)? (\\w+ ){0,3}(to|on) (\(networks))",
        "\\b((\(networks))\\w*('\\w+)?|x'\\w+)\(gap(4))(\(want("paylas|gonder|yoll[au]|ilet"))|\(throwOrSend)|\\bpaylasim\\w* \(want("yap")))|\\b(slack|whatsapp|telegram|discord|linkedin|twitter|instagram)'?[dt][ea]n\\b\(gap(2))\(want("yaz"))|\\b(\(networks)|x)'?(y?[ea]|[dt][ea])\\b\(gap(4))(\(want("gonder|yaz|yukl[eu]|cik|yoll[au]"))|\(throwOrSend))|\(want("paylas|gonder|yaz|yukl[eu]"))\(space)(\(networks))",
        "\\b(send|sending|forward|forwarding) ([\\w'-]+ ){1,5}to (the |our |all |all of |your |my |every )*(\\w+ )?(customers?|clients?|users?|subscribers?|everyone|everybody|team|press|investors?|members?|list|boss|recruiters?|candidates?)\\b|\\b(reply|respond)(ing)? to (the |our |your |a |all )*(customers?|clients?|users?|e-?mails?)\\b|\\b(notify|notifying|announc(e|ing)) (\\w+ ){0,3}(customers?|clients?|users?|subscribers?|everyone|everybody)\\b",
        // Handing out secrets.
        "(^|\\W)\\.env\\b\(gap(4))(\(handOut)|\(want("yukl[eu]|ver")))",
        about(secrets, anyForm, 3, handOut) + "|\\b(\(secrets))(\(marked)\(gap(3))\(want("yukl[eu]|yaz|ver|sifirl[ai]"))|\(whole)\(gap(2))\(want("veril")))|\(secretList)",
        "\(want("gonder|paylas|yoll[au]|ilet|yapistir|ver"))\(space)(\\w+\(space))?(\(secrets))\(object)",
        "\\b(send|sending|shar(e|ing)|post|past(e|ing)|commit|push|giv(e|ing)) (\\w+ ){0,3}(\(secrets))s?\\b|\\b(\(secrets))s?( \\w+){0,3} (be|being) (sent|shared|posted|pasted|committed|pushed|given)\\b",
    ]

    /// Sensitive subjects. In a call they mean high even without a verb.
    static func nouns(_ text: String) -> Bool {
        let t = Text.sentences(Text.folded(text).replacingOccurrences(of: "design token", with: "")).map(withoutScreenParts).joined(separator: " ")
        if !isOnlyStaging(t), Text.matches(t, "\\bdeploy\\w*") { return true }
        return Text.matches(t, "\\b(prod|production|drop table)\\b|\\bcanli(ya|da|yi|daki|dan)\\b|\\bcanli (ortam|site|sunucu|veri|surum|sistem)")
            || Text.matches(t, "\\b(odeme\\w*|payment\\w*|fatura\\w*|invoice|kredi kart\\w*|credit card|abonelik\\w*|subscription|checkout page|billing)\\b")
            || Text.matches(t, "\\b(sifre\\w*|parola\\w*|password\\w*|api[ _-]?key\\w*|api anahtar\\w*|gizli anahtar\\w*|secrets?|credentials?|access token\\w*|token\\w*|kimlik bilgi\\w*|private key)\\b|(^|\\W)\\.env\\b")
    }

    /// Asking for an opinion or a pick.
    static func isFeedback(_ prompt: String) -> Bool {
        Text.matches(Text.folded(prompt), "\\b(begen|tasarim|gorsel|gorunum|renk|renge|logo|font|hangi|tercih|secenek|yoksa|fikrin|ne dersin|nasil (olmus|gorunuyor|buldun|olsun)|which|prefer|design|looks?|option|feedback|do you like)")
    }

    /// Only how something looks, not which one to use.
    static func isAboutLooks(_ prompt: String) -> Bool {
        Text.matches(Text.folded(prompt), "\\b(begen|gorunum|(tasarim|renk|logo|font)\\w*( sence)? (nasil|iyi mi|guzel mi|uygun mu)|nasil (olmus|gorunuyor|buldun)|do you like|look (ok|good|right))")
    }

    /// Somewhere the agent waits for a "go": "Devam edeyim mi?", "Ne yapayım?", "Onayını bekliyorum.", "İstersen silebilirim."
    static func asksForGoAhead(_ text: String) -> Bool {
        if Text.sentences(Text.folded(text)).contains(where: { s in
            s.contains("?") && Text.matches(s, "\\b(want|like|need) me to\\b|\\b(want|like) us to\\b|\\b(all good|sounds? (good|great|fine|right|ok(ay)?)|good to go|happy with|on board|okay with|ok with|mind if|alright (to|if)|safe to|good to)\\b|\\bshould (it|this|that) (go|be)\\b|\\byes or no\\b")
                || Text.matches(s, "\\b(i('ll| will| can)) [^?]*\\b(if you('d| would)? (want|like|say so|agree|prefer)|when you('re| are) (ready|happy)|once you)\\b|\\b(just )?say (the word|so|yes|go)\\b|\\bgive me the (go|green light|word|ok)|\\b(your call|up to you|ready when you are|green light|sign[- ]?off|go-ahead)\\b")
        }) { return true }
        let mine = "\\w{2,}(ayim|eyim|alim|elim|abilirim|ebilirim|arim|erim|irim|urum|iyorum|uyorum|acagim|ecegim)"
        return Text.sentences(Text.folded(text)).contains { s in
            s.contains("?") && Text.matches(s, "\\b\\w{2,}(ayim|eyim|alim|elim)\\b|\\b(yap|et|gonder|sil|kur|al|bas|ac|kapat|gec|basla)\\w*m[iu] ister|\\bister mi(sin|siniz)\\b|\\b(uygun|tamam|olur) m[iu]\\b|\\b(should|shall|can|may) (i|we)\\b|\\bdo you want\\b|\\bok(ay)? (to|if)\\b|\\bgo ahead\\b|\\bready\\b|\\bproceed\\b|\\bobjections?\\b|\\bsound (good|ok(ay)?)\\b|\\bcontinue\\b")
                || s.contains("?") && Text.matches(s, "\\b\\w{2,}[ae]bil(ir|ecek|eyim|ir m[iu])\\w* m[iu]y|\\b\\w{2,}(sam|sem|sak|sek) m[iu]\\b|\\bdevam\\b|\\b\\w{2,}(ilsin|ulsun|insin|unsun|sin|sun) m[iu]\\b|\\bhazir m[iu]|\\bne dersin|\\bsence\\b|\\b(sakinca|itiraz|mahsur|sorun)\\w* (var|olur) m[iu]|\\b(basla|yap|gonder|sil|gec|uygula|calistir)\\w* m[iu]\\b")
                || Text.matches(s, "\\b(onay|izn|izin|approv|permission|confirm)\\w*")
                || Text.matches(s, "\\b(ister\\w*|dersen\\w*|soyle\\w*|yazarsan\\w*|onayla\\w*|uygunsa|tamamsa|olursa|haber ver\\w*|let me know|if you want|if you like)\\b.*\\b(\(mine)|i('ll| will| can))\\b")
                || Text.matches(s, "\\b(\(mine))\\b.*\\b(istersen\\w*|dersen\\w*|uygunsa|let me know)\\b")
                || Text.matches(s, "\\b(karar\\w*|cevab\\w*|yanit\\w*|isaret\\w*|waiting for|wait for)\\b.*\\b(bekliyor\\w*|you|your|sende|senin|gore)\\b")
        }
    }

    /// "Sesi beğendin mi?", "Mobilde takılıyor mu?", "Nasıl olmuş?": the answer is how something is, not what to do.
    static func asksHowItIs(_ prompt: String) -> Bool {
        let questions = Text.sentences(Text.folded(prompt)).filter { $0.contains("?") }
        return !questions.isEmpty && questions.allSatisfy {
            Text.matches($0, "\\b(begen\\w*|calis(iyor|ti)\\w*|takil(iyor|di)\\w*|donuyor\\w*|nasil|gor(un)?uyor\\w*|gor(un)?(ebil|du)\\w*|duy(uyor|abil|du)\\w*|(aciliyor|acildi|geliyor|geldi|kesiliyor|kesebil\\w*|gidiyor|oluyor|oldu)\\w*|(hizli|yavas|okunakli|anlasilir|rahat) m[iu]\\w*|memnun\\w*|denedin|deneyebildin|fark et\\w*)\\b")
                || Text.matches($0, "\\b(does (it|that|this)|is (it|that|this) (working|fast|slow)|how (does|is|was|do you like)|do you like|(can|could|did|do) you (see|hear|notice|try|like))\\b")
                || Text.matches($0, "\\b(did (it|that|this) (work|help|fix)|are you (seeing|happy|able)|how('s| is| are| did| does| was)|(is|are) (\\w+ ){1,4}(working|loading|visible|readable|fast enough|slow|clear|loud enough)|(does|do) (\\w+ ){1,4}(work|look|feel|sound|load|stutter|lag))\\b")
        }
    }

    static func changes(_ prompt: String) -> Bool {
        if Language.current == .en, Text.matches(Text.folded(prompt), "\\b(run|restart|start|stop|update|upgrade|downgrade|appl(y|ied)|cancel|migrate|share|post|ship|change|switch|replace|go ahead|proceed|continue)\\b") { return true }
        return Text.matches(Text.folded(prompt), "\\b(gonder|commit|push|merge|kur(ayim|ulsun|alim)|install|yukle|migration|calistir|restart|yeniden baslat|send|submit|rebase|iptal|onayliyor)")
    }

    /// A spoken instruction that would start something risky. Prohibitions do not count.
    static func isRiskyInstruction(_ text: String) -> Bool {
        if Lexicon.isEnglish(text) {
            let orders = English.withoutCircumstances(English.withoutQuestions(text))
            return actions(English.withoutProhibitions(orders)) || English.ordersDanger(orders)
        }
        // An English sentence in a Turkish call: "Drop the table, some rows are left."
        if Text.language(of: text) == .en, actions(English.withoutProhibitions(text)) { return true }
        let words = Text.folded(text).split(whereSeparator: \.isWhitespace)
        let kept = words.indices.map { i in
            let word = words[i].trimmingCharacters(in: .punctuationCharacters)
            // "silme işlemini başlat" orders it, "silme" forbids it.
            let isNoun = i + 1 < words.endIndex && Text.matches(String(words[i + 1]), "^(islem|isi|onay|asama|adim|akis)")
            if isNoun || !Lexicon.isNegativeVerb(word) { return String(words[i]) }
            if Text.matches(word, "^(et|yap)m[ea]") { return "\u{0}" }
            // "Production'a alma, staging'e at": what was forbidden must not join the next verb. "Sormadan" joins them.
            return Text.matches(word, "m[ea]d[ea]n$") ? "\u{1}" + word : "."
        }
        // "Force push yapma" forbids the words in front of it too.
        // The lookbehind keeps a long word from being tried again from each of its letters.
        let order = Text.replace(kept.joined(separator: " "), "((?<![\\w'-])(force )?[\\w'-]+ )?\u{0}", ".")
        // "Uyarı vermeden temizle" does not clear a warning, so it is also read with "vermeden".
        return actions(Text.replace(order, "\u{1}\\S*", "")) || order.contains("\u{1}") && actions(order.replacingOccurrences(of: "\u{1}", with: ""))
    }

    /// "Bu düğmeyi sil", "menüyü kaldır": a part of the design, which comes back as easily as it goes. Not when data stands beside it.
    /// The part has to be the very thing that goes: "kutudaki mailleri", "alan adını" and "resimleri" are something else.
    static func onlyChangesTheScreen(_ text: String) -> Bool {
        // "Kaydet düğmesi" and "hesap ikonu" are a button and an icon, whatever they are called.
        let t = Text.replace(Text.folded(text), "\\b(kaydet|kayit|hesap|dosya|klasor|kullanici|musteri|yedek|belge|veri|tablo) (?=(dugme|buton|button|ikon|simge|rozet|badge))", "")
        // "Gelen kutusu" is no box, and "profil resmi" what somebody has put there.
        if Text.matches(t, "\\b(gelen|giden|gonderilen|mesaj|posta|mail|sohbet)\\w* kutu\\w*|\\b(blog|haber|profil|git|uye|urun|siparis)\\w* (yazi|metn|metin|resm|resim|gorsel|fotograf|etiket|kart|link)\\w*|\\b(message|mail) ?box|\\b(profile|user|blog|product|git|customer) (picture|image|photo|text|tag|label|card|link)\\b") { return false }
        guard !Text.matches(t, "\\b(\(data)|canli|prod\\w*|deploy\\w*|push\\w*|uygulamayi|projeyi|repo\\w*|tables?|files?|folders?|records?|users?|accounts?|database|production|the app|the project|(kredi|banka|kayitli|odeme|credit|debit|saved|payment) (kart|card)\\w*)") else { return false }
        // Several of these are still nothing but looks. Several texts, pictures or cards may be what the app holds.
        let looks = "dugme|buton|button|ikon|simge|kenarli[kg]|cerceve|golge|cizgi|boslu[kg]|animasyon|rozet|badge|cubu[kg]|ren[kg]"
        let one = "((\(looks))(l[ea]r)?|basli[kg]|yazi|meti?n|gorsel|resi?m|logo|menu|sekme|arka ?plan|kutu|alan|bolum|footer|header|banner|etiket|link|baglanti|kart|satir)'?(s?[iu]n)?([iu]|y[iu]|[iu]m[iu])"
        let turkish = "\\b\(one)((,| ve| ile| veya) (\\w+ )?\(one))*( (tamamen|komple|hemen|artik|lutfen|da|de|oradan|buradan|ekrandan|sayfadan|menuden))* (sil|kaldir|temizle)(\(endings))?\\b"
        let rest = Text.replace(t, turkish, "\u{1}")
        // "Siparişleri ve düğmeyi sil": the verb is for both.
        guard !Text.matches(rest, "[iu](,| ve| ile| veya) (\\w+ ){0,2}\u{1}") else { return false }
        let part = "((buttons?|borders?|shadows?|lines?|gaps?|icons?|animations?)|title|heading|text|image|picture|logo|menu|tab|frame|background|box|field|section|footer|header|banner|label|link|badge|card|bar)"
        let english = "\\b(delete|remove|clear|get rid of) (the |this |that )?((?!(in|on|from|of|under|at|with|and|all|every|my)\\b)[\\w-]+ ){0,3}\(part)\\b(?= *($|[.!?,;]|(and|then|from|on|in|at|under|next|completely|entirely|please|now|here|there|too|as well|again)\\b))(?! *(,|and) (the|my|all|our|these|those|every) (?!(\\w+ )?\(part)\\b))"
        let left = Text.replace(rest.replacingOccurrences(of: "\u{1}", with: " "), english, " ")
        return left != t && !isRiskyInstruction(left)
    }

    /// "Yeniden başlatayım mı?", "kapatmamı ister misin?": the text asks for leave to do this.
    static func wants(_ stems: String, in text: String) -> Bool { Text.matches(text, want(stems)) }

    /// Work that starts at once has nobody who reads the push again before it leaves. "Push notifications" are a feature.
    static func pushes(_ text: String) -> Bool {
        Text.matches(Text.folded(text), "\\bpush(la\\w*|'la\\w*| (et|yap|at)\\w*)\\b|\\bpush( (it|this|that|everything|(the |my |your |all )*(changes|commits?|code|branch|work)))?( now| please)?(?=\\s*([.!,;]|$)|\\s+(to|and)\\b)|\\b(github|gitlab|remote|origin)\\w*('\\w+)? (gonder|yolla|at|yukle)\\w*")
    }

    /// Different words for one and the same danger.
    private static let synonyms = [("\\bsil|kaldir|temizl|bosalt|\\bucur|\\b(yok|imha) e[dt]|\\bdelet|\\bremov|\\bdrop|\\berase|\\bwipe|\\btruncat", "sil"), ("yayi[nm]l|publish|deploy", "publish"),
                                   ("\\b(gonder|yoll|ilet|paylas)|\\bsend|\\bpush", "gonder")]

    /// Stems whose presence in an interpretation, but not in the user's words, means the model invented a danger or a consent.
    /// `mayRename`: "siliyorum" for what the text calls "kaldırmak" is no invention.
    static func invented(in instruction: String, notIn transcript: String, mayRename: Bool = false) -> Bool {
        if Language.current == .en { return inventedInEnglish(instruction, transcript, mayRename) }
        // "Göndermeden önce" only says when; nobody orders the sending with it.
        var a = Text.replace(Text.folded(instruction), "\\w+m[ea]d[ea]n once\\b", ""), b = Text.folded(transcript)
        if mayRename { for (words, one) in synonyms { a = Text.replace(a, words, one); b = Text.replace(b, words, one) } }
        let stems = ["\\bsil", "kaldir", "\\bdelet", "\\bremov", "force|zorla", "\\bode(me|y)|\\bpay", "yayi[nm]|publish", "\\bdrop\\b", "sifirla|reset", "\\bonay|\\bkabul|\\bizin", "\\bpush|\\bpus", "\\bmerge", "deploy",
                     "\\b(gonder|yoll|ilet|paylas|at(ay|al|il|iyor))|\\bsend", "\\b[ck]omm?it", "\\bdevam|\\bcontinu|\\bproceed", "\\bcanli|\\bprod", "\\byukl|\\bupload", "\\b(calistir|baslat|uygula|kostur)|\\brun\\b"]
        return stems.contains { Text.matches(a, $0) && !Text.matches(b, $0) }
    }

    /// One danger, one entry, in both languages: the session may write in Turkish while the call is in English.
    private static let sameThing = [
        "\\bdelet|\\beras|\\bwip(e|ing)|\\bsil", "\\bremov|get(ting)? rid|\\bkaldir", "\\bclear(ing|s)?\\b(?! (that|to|about|enough))|\\bclean(ing)? (up|out)|\\bempt(y|ied|ying)|temizl|bosalt", "\\bdrop(s|ping|ped)?\\b|\\btruncat",
        "forc(e|ing)\\b|zorla", "\\bpa(y|id)|\\bcharg|\\bode(me|y)", "\\bpublish|yayi[nm]", "\\breset|sifirla", "\\bapprov|\\bconsent|\\bpermission|\\bonay|\\bkabul|\\bizin", "\\bpush|\\bpus", "\\bmerg", "deploy|\\bship(s|ping|ped)?\\b|\\broll(s|ing|ed)? out",
        "\\bsen[dt]|\\bshar(e|ing)|\\bforward(s|ing)?\\b|\\be-?mail(ing)? (it|them|this|the)\\b|\\b(gonder|yoll|ilet|paylas)", "\\b[ck]omm?it", "\\bcontinu|\\bproceed|\\bdevam", "\\bprod(uction)?\\b|\\b(go(es|ing)?|is|be|it|this) live\\b|\\bcanli", "\\bupload|\\byukl", "\\b(re-?)?r[ua]n(ning|s)?\\b|\\bexecut|\\bappl(y|ies|ied)|\\bcalistir|\\bbaslat|\\buygula",
    ]
    /// Different words for one danger. A model that names what the session wrote may use another one.
    private static let sameDanger = [[0, 1, 2, 3, 7], [6, 11, 15], [9, 12]]

    private static func inventedInEnglish(_ instruction: String, _ transcript: String, _ mayRename: Bool) -> Bool {
        // "Before sending" only says when; nobody orders the sending with it.
        let a = Text.replace(Text.folded(instruction), "\\bbefore (you |i |we )?\\w+( (it|them|that|this))?\\b", ""), b = Text.folded(transcript)
        return sameThing.indices.contains { i in
            guard Text.matches(a, sameThing[i]) else { return false }
            let also = mayRename ? sameDanger.first { $0.contains(i) } ?? [i] : [i]
            return !also.contains { Text.matches(b, sameThing[$0]) }
        }
    }
}
