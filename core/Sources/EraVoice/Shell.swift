import Foundation

/// A small shell reader: enough to find every command that would really run, including chained, quoted and nested ones.
/// It never runs anything. When it cannot follow the text it says so (`isUnclear`) and the caller assumes more risk.
struct ShellCommand: Hashable {
    /// Program and arguments after wrappers such as sudo, env, npx and `sh -c` were removed. The program is a bare name.
    var words: [String]
    var assignments: [String] = []
    /// Files written by > or >>.
    var writes: [String] = []
    var heredoc: String = ""
    /// `xargs` adds arguments that nobody can see here.
    var hasMoreArguments = false
    var receivesPipe = false
    var isElevated = false
    var isRemote = false

    var program: String { words.first ?? "" }
    var arguments: [String] { Array(words.dropFirst()) }
    /// First argument that is not an option.
    var subcommand: String { arguments.first { !$0.hasPrefix("-") } ?? "" }
    func has(_ options: String...) -> Bool { arguments.contains { options.contains($0) } }
    /// Short options may be bundled: -xfd.
    func hasShort(_ letter: Character) -> Bool {
        arguments.contains { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.dropFirst().contains(letter) }
    }
}

struct ShellScript {
    var commands: [ShellCommand] = []
    var isUnclear = false

    init(_ text: String) { self.init(text, depth: 0) }

    private init(_ text: String, depth: Int) {
        guard depth < 6 else { isUnclear = true; return }
        var reader = Reader(chars: Array(text))
        reader.read()
        isUnclear = reader.isUnclear
        for raw in reader.commands { add(raw, depth: depth) }
        for nested in reader.nested { merge(ShellScript(nested, depth: depth + 1)) }
    }

    private mutating func merge(_ other: ShellScript, change: (inout ShellCommand) -> Void = { _ in }) {
        for var c in other.commands { change(&c); commands.append(c) }
        if other.isUnclear { isUnclear = true }
    }

    private static let keywords: Set<String> = ["if", "then", "elif", "else", "while", "until", "do", "!", "coproc", "{", "}", "fi", "done", "esac"]
    private static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "fish"]

    /// Removes wrappers until the program that does the work is first.
    private mutating func add(_ raw: ShellCommand, depth: Int) {
        var c = raw
        var steps = 0
        while let first = c.words.first {
            steps += 1
            guard steps < 20 else { isUnclear = true; break }
            if Self.keywords.contains(first) { c.words.removeFirst(); continue }
            if Text.matches(first, "^[A-Za-z_][A-Za-z0-9_]*\\+?=") { c.assignments.append(c.words.removeFirst()); continue }
            let name = first.split(separator: "/").last.map(String.init) ?? first
            c.words[0] = name
            switch name {
            case "sudo", "doas":
                c.isElevated = true
                Self.dropWrapper(&c, optionsWithValue: ["-u", "-g", "-h", "-p", "-C", "-U"])
            case "function": c.words.removeFirst(min(2, c.words.count))
            case "env":
                guard c.words.count > 1 else { return finish(c) }
                if let i = c.words.firstIndex(of: "-S") { return merge(ShellScript(c.words.dropFirst(i + 1).joined(separator: " "), depth: depth + 1)) }
                Self.dropWrapper(&c, optionsWithValue: ["-u", "-C"])
            case "command" where c.has("-v", "-V"): c.words[0] = "which"
            case "watch": Self.dropWrapper(&c, optionsWithValue: ["-n"])
            case "nohup", "command", "builtin", "exec", "caffeinate", "setsid", "stdbuf", "ionice", "chronic", "time", "arch", "unbuffer", "busybox":
                Self.dropWrapper(&c, optionsWithValue: [])
            case "nice": Self.dropWrapper(&c, optionsWithValue: ["-n"])
            case "timeout", "gtimeout", "flock":
                // One plain argument first: the time or the lock file.
                Self.dropWrapper(&c, optionsWithValue: ["-s", "-k", "-w"])
                if !c.words.isEmpty { c.words.removeFirst() }
            case "xargs", "parallel": Self.dropWrapper(&c, optionsWithValue: ["-I", "-n", "-P", "-L", "-d", "-s", "-E", "-j"]); c.hasMoreArguments = true
            case "npx", "bunx", "uvx", "pipx": Self.dropWrapper(&c, optionsWithValue: ["-p", "--package"])
            case "pnpm", "yarn", "bun", "npm", "uv", "poetry", "bundle", "mise":
                guard c.words.count > 2, ["exec", "dlx", "x"].contains(c.words[1]) || (["uv", "poetry"].contains(name) && c.words[1] == "run") else { return finish(c) }
                c.words.removeFirst()
                Self.dropWrapper(&c, optionsWithValue: [])
            case "eval":
                if c.arguments.first?.hasPrefix("$") == true { return finish(Self.unknownCode) }
                return merge(ShellScript(c.arguments.joined(separator: " "), depth: depth + 1)) { $0.isElevated = $0.isElevated || c.isElevated }
            case "su" where c.has("-c"), "trap":
                // The code is one argument: su app -c 'code', trap 'code' EXIT.
                let code = name == "trap" ? c.subcommand : c.words.dropFirst(c.words.firstIndex(of: "-c")! + 1).first ?? ""
                finish(c)
                return merge(ShellScript(code, depth: depth + 1)) { $0.isElevated = $0.isElevated || name == "su" }
            case "ssh":
                // ssh [options] host command…
                var rest = c.arguments
                while let a = rest.first, a.hasPrefix("-") { rest.removeFirst(["-p", "-i", "-l", "-o", "-F", "-J", "-L", "-R", "-D"].contains(a) ? min(2, rest.count) : 1) }
                finish(c)
                if rest.count > 1 {
                    merge(ShellScript(rest.dropFirst().joined(separator: " "), depth: depth + 1)) { $0.isRemote = true }
                }
                if !c.heredoc.isEmpty { merge(ShellScript(c.heredoc, depth: depth + 1)) { $0.isRemote = true } }
                return
            case "docker", "podman", "kubectl", "docker-compose", "nerdctl", "oc":
                guard let i = c.words.firstIndex(of: "exec") else { return finish(c) }
                var rest = Array(c.words.dropFirst(i + 1))
                if let dashes = rest.firstIndex(of: "--") { rest = Array(rest.dropFirst(dashes + 1)) } else {
                    while let a = rest.first, a.hasPrefix("-") { rest.removeFirst(["-e", "-u", "-w", "-n", "-c"].contains(a) ? min(2, rest.count) : 1) }
                    rest = Array(rest.dropFirst())
                }
                guard !rest.isEmpty else { return finish(c) }
                c.words = rest
            case "find", "fd":
                finish(c)
                for flag in ["-exec", "-execdir", "-ok", "-okdir", "-x", "-X", "--exec", "--exec-batch"] {
                    if let i = c.words.firstIndex(of: flag) {
                        var inner = c
                        inner.words = Array(c.words.dropFirst(i + 1).prefix { $0 != ";" && $0 != "+" })
                        add(inner, depth: depth + 1)
                    }
                }
                return
            case let shell where Self.shells.contains(shell):
                if let i = c.words.firstIndex(where: { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("c") }), i + 1 < c.words.count {
                    if c.words[i + 1].hasPrefix("$") { return finish(Self.unknownCode) }
                    return merge(ShellScript(c.words[i + 1], depth: depth + 1)) { $0.isElevated = $0.isElevated || c.isElevated }
                }
                finish(c)
                if !c.heredoc.isEmpty { merge(ShellScript(c.heredoc, depth: depth + 1)) }
                return
            default: return finish(c)
            }
        }
        finish(c)
        // `sudo -s <<EOF`: the wrapper itself opens a shell.
        if c.words.isEmpty, !c.heredoc.isEmpty { merge(ShellScript(c.heredoc, depth: depth + 1)) { $0.isElevated = true } }
    }

    /// `sh -c "$(curl …)"`: what runs is not in the text.
    private static let unknownCode = ShellCommand(words: ["sh", "$(…)"])

    private mutating func finish(_ c: ShellCommand) {
        if !c.words.isEmpty || !c.assignments.isEmpty || !c.writes.isEmpty { commands.append(c) }
    }

    private static func dropWrapper(_ c: inout ShellCommand, optionsWithValue: Set<String>) {
        c.words.removeFirst()
        while let a = c.words.first, a.hasPrefix("-") {
            c.words.removeFirst(optionsWithValue.contains(a) ? min(2, c.words.count) : 1)
            if a == "--" { break }
        }
    }

    /// Splits text into raw commands and collects the text of substitutions.
    private struct Reader {
        let chars: [Character]
        var i = 0
        var commands: [ShellCommand] = []
        var nested: [String] = []
        var isUnclear = false

        private var current = ShellCommand(words: [])
        private var word = ""
        private var hasWord = false
        private enum Target { case word, write, read, heredoc, hereString }
        private var target = Target.word
        private var heredocs: [(command: Int?, end: String)] = []

        init(chars: [Character]) { self.chars = chars }

        private func peek(_ offset: Int = 0) -> Character? { i + offset < chars.count ? chars[i + offset] : nil }

        mutating func read() {
            while let c = peek() {
                switch c {
                case "\\":
                    i += 1
                    if let n = peek() { if n != "\n" { append(n) }; i += 1 }
                case "'":
                    i += 1
                    hasWord = true
                    while let n = peek(), n != "'" { word.append(n); i += 1 }
                    if peek() == nil { isUnclear = true }
                    i += 1
                case "\"": readDoubleQuoted()
                case "`": readBackticks()
                case "$" where peek(1) == "'" || peek(1) == "\"": i += 1
                case "$" where peek(1) == "(": readSubstitution(open: 2)
                case "<" where peek(1) == "(", ">" where peek(1) == "(": readSubstitution(open: 2)
                case "#" where !hasWord:
                    while let n = peek(), n != "\n" { i += 1; _ = n }
                case " ", "\t", "\r": endWord(); i += 1
                case "\n":
                    endCommand(pipes: false)
                    i += 1
                    readHeredocs()
                case ";", "(", ")": endCommand(pipes: false); i += 1
                case "|":
                    let isOr = peek(1) == "|"
                    endCommand(pipes: !isOr)
                    i += (isOr || peek(1) == "&") ? 2 : 1
                case "&" where peek(1) == ">":
                    endWord(); i += 1
                case "&": endCommand(pipes: false); i += peek(1) == "&" ? 2 : 1
                case ">":
                    if !word.isEmpty, word.allSatisfy(\.isNumber) { word = ""; hasWord = false } else { endWord() }
                    i += 1
                    if peek() == ">" || peek() == "|" { i += 1 }
                    if peek() == "&" {
                        // 2>&1 copies a stream, it writes no file.
                        i += 1
                        while let n = peek(), n.isNumber || n == "-" { i += 1; _ = n }
                    } else { target = .write }
                case "<":
                    endWord()
                    i += 1
                    if peek() == "<" {
                        i += 1
                        if peek() == "<" { i += 1; target = .hereString } else { if peek() == "-" { i += 1 }; target = .heredoc }
                    } else { target = .read }
                default: append(c); i += 1
                }
            }
            endCommand(pipes: false)
        }

        private mutating func append(_ c: Character) { word.append(c); hasWord = true }

        private mutating func endWord() {
            guard hasWord else { return }
            switch target {
            case .word: current.words.append(word)
            case .write: if word != "/dev/null" { current.writes.append(word) }
            case .read: current.words.append(word)
            case .hereString: current.words.append(word); current.heredoc += word
            case .heredoc: heredocs.append((nil, word))
            }
            word = ""; hasWord = false; target = .word
        }

        private mutating func endCommand(pipes: Bool) {
            endWord()
            target = .word
            if !current.words.isEmpty || !current.writes.isEmpty {
                commands.append(current)
                for k in heredocs.indices where heredocs[k].command == nil { heredocs[k].command = commands.count - 1 }
            }
            current = ShellCommand(words: [])
            current.receivesPipe = pipes
        }

        private mutating func readHeredocs() {
            for doc in heredocs {
                var body: [String] = [], closed = false
                while i < chars.count {
                    var line = ""
                    while let n = peek(), n != "\n" { line.append(n); i += 1 }
                    i += 1
                    if line.trimmingCharacters(in: .whitespaces) == doc.end { closed = true; break }
                    body.append(line)
                }
                if !closed { isUnclear = true }
                if let c = doc.command { commands[c].heredoc += body.joined(separator: "\n") }
            }
            heredocs = []
        }

        private mutating func readDoubleQuoted() {
            i += 1
            hasWord = true
            while let c = peek(), c != "\"" {
                if c == "\\", let n = peek(1) {
                    if "\"\\$`".contains(n) { word.append(n) } else if n != "\n" { word.append(c); word.append(n) }
                    i += 2
                } else if c == "$", peek(1) == "(" { readSubstitution(open: 2) } else if c == "`" { readBackticks() } else { word.append(c); i += 1 }
            }
            if peek() == nil { isUnclear = true }
            i += 1
        }

        private mutating func readBackticks() {
            i += 1
            hasWord = true
            var inner = ""
            while let c = peek(), c != "`" { inner.append(c); i += 1 }
            if peek() == nil { isUnclear = true }
            i += 1
            word += "$(…)"
            nested.append(inner)
        }

        private mutating func readSubstitution(open: Int) {
            i += open
            hasWord = true
            var depth = 1, inner = "", quote: Character?
            while let c = peek() {
                if c == "\\", let n = peek(1) { inner.append(c); inner.append(n); i += 2; continue }
                if let q = quote { if c == q { quote = nil } } else if c == "'" || c == "\"" { quote = c } else if c == "(" { depth += 1 } else if c == ")" {
                    depth -= 1
                    if depth == 0 { break }
                }
                inner.append(c)
                i += 1
            }
            if peek() == nil { isUnclear = true }
            i += 1
            word += "$(…)"
            // $((1 + 2)) is arithmetic.
            if !inner.hasPrefix("(") { nested.append(inner) }
        }
    }
}
