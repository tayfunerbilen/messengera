import EraCore
import SwiftUI

/// Gives code its colours. Not one character is added, left out or moved: the user approves what stands there.
struct CodeText {
    enum Language { case shell, json, diff, markup, sql, hash, code, plain }
    enum Kind { case keyword, string, number, name, comment, added, removed }

    /// Behind it the text keeps its own colour, so that a long file does not hold up the chat.
    private static let limit = 6_000

    static func styled(_ text: String, _ language: Language, limit: Int = limit) -> AttributedString {
        guard language != .plain else { return AttributedString(text) }
        let end = text.index(text.startIndex, offsetBy: limit, limitedBy: text.endIndex) ?? text.endIndex
        var scanner = CodeText(Array(text[..<end]), language)
        scanner.scan()
        return scanner.out + AttributedString(text[end...])
    }

    /// Lines next to each other that went, came or stayed.
    struct Change { var kind: Kind?; var text: AttributedString }

    /// `- ` and `+ ` before the lines of a change, behind them the colours of the code.
    static func changes(_ text: String, _ language: Language, limit: Int = limit) -> [Change] {
        var groups: [(kind: Kind?, lines: [Substring])] = [], left = limit
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let kind: Kind? = line.hasPrefix("- ") || line == "-" ? .removed : line.hasPrefix("+ ") || line == "+" ? .added : nil
            if let last = groups.indices.last, groups[last].kind == kind { groups[last].lines.append(line) } else { groups.append((kind, [line])) }
        }
        return groups.map { kind, lines in
            // The marks would be read as part of the code.
            let marks = lines.map { l in kind != nil || l.hasPrefix("  ") ? l.prefix(2) : "" }
            let code = zip(lines, marks).map { $0.dropFirst($1.count) }.joined(separator: "\n")
            var rest = left > 0 ? styled(code, language, limit: left) : AttributedString(code), out = AttributedString()
            left -= code.count
            for (i, mark) in marks.enumerated() {
                var m = AttributedString(String(mark))
                m.foregroundColor = kind?.color
                out += m
                let end = rest.characters.firstIndex(of: "\n")
                out += rest[rest.startIndex..<(end ?? rest.endIndex)]
                if let end { rest = AttributedString(rest[rest.index(afterCharacter: end)...]) }
                if i < marks.count - 1 { out += AttributedString("\n") }
            }
            return Change(kind: kind, text: out)
        }
    }

    /// The same in one piece.
    private static func changed(_ text: String, _ language: Language) -> AttributedString {
        let all = changes(text, language)
        return all.enumerated().reduce(into: AttributedString()) { out, c in
            var t = c.element.text
            if let kind = c.element.kind { t.backgroundColor = kind.color.opacity(0.12) }
            out += t
            if c.offset < all.count - 1 { out += AttributedString("\n") }
        }
    }

    /// What a permission is about.
    static func styled(_ detail: String, of request: EraRequest) -> AttributedString {
        let tool = request.toolName ?? ""
        let head = detail.prefix { !$0.isNewline }, rest = String(detail[head.endIndex...])
        switch tool {
        case "Bash", "Monitor": return styled(detail, .shell)
        case "Edit", "MultiEdit": return AttributedString(head) + changed(rest, language((String(head) as NSString).pathExtension) ?? .plain)
        case "Write": return AttributedString(head) + styled(rest, language((String(head) as NSString).pathExtension) ?? .plain)
        case let t where t.hasPrefix("mcp__"): return styled(detail, .json)
        default: return AttributedString(detail)
        }
    }

    /// By the name behind the fence, or the ending of a file. Nil: not known.
    static func language(_ name: String) -> Language? {
        switch name.lowercased() {
        case "bash", "sh", "zsh", "shell", "fish", "console", "terminal": .shell
        case "json", "jsonc", "json5", "jsonl": .json
        case "diff", "patch": .diff
        case "html", "htm", "xml", "svg", "vue", "plist": .markup
        case "sql", "psql", "mysql", "sqlite": .sql
        case "py", "python", "rb", "ruby", "yaml", "yml", "toml", "ini", "env", "dockerfile", "makefile", "r", "perl", "pl", "elixir", "ex": .hash
        case "swift", "js", "jsx", "ts", "tsx", "javascript", "typescript", "mjs", "cjs", "java", "kotlin", "kt", "c", "h", "cpp", "hpp", "cs", "csharp", "m", "mm", "objc",
             "go", "rust", "rs", "php", "dart", "scala", "css", "scss", "less", "graphql", "proto", "prisma": .code
        case "text", "txt", "plaintext", "md", "markdown", "log", "output": .plain
        default: nil
        }
    }

    /// Of a block without a name. Tables, trees and logs stay as they are.
    static func guess(_ text: String) -> Language {
        let start = text.drop(while: \.isWhitespace)
        if start.hasPrefix("diff --git") || start.hasPrefix("@@ ") || start.hasPrefix("--- a/") { return .diff }
        if start.hasPrefix("#!") || start.hasPrefix("$ ") || commands.contains(String(start.prefix { !$0.isWhitespace })) { return .shell }
        if let c = start.first, c == "{" || c == "[", text.contains("\":") || text.contains("\" :") { return .json }
        if start.hasPrefix("</") || start.hasPrefix("<!") || start.hasPrefix("<html") || start.hasPrefix("<div") { return .markup }
        return ["=> ", "();", ") {", "import ", "function ", "const ", "let ", "func "].contains(where: text.contains) ? .code : .plain
    }

    private static let commands: Set<String> = [
        "npm", "npx", "pnpm", "yarn", "bun", "node", "git", "gh", "cd", "ls", "rm", "cp", "mv", "mkdir", "cat", "echo", "curl", "wget", "docker", "brew", "pip", "pip3", "python", "python3", "swift",
        "xcodebuild", "xcrun", "sudo", "chmod", "export", "source", "ssh", "scp", "make", "cargo", "go", "claude", "ffmpeg", "grep", "find", "sed", "open", "kill", "php", "composer",
    ]
    private static let shellWords: Set<String> = ["if", "then", "else", "elif", "fi", "for", "while", "until", "do", "done", "case", "esac", "in", "function", "return", "export", "local", "set"]
    /// After these a command follows.
    private static let leading: Set<String> = ["if", "then", "else", "elif", "while", "until", "do", "sudo", "time", "exec"]
    private static let codeWords: Set<String> = [
        "abstract", "actor", "and", "any", "as", "async", "await", "bool", "boolean", "break", "case", "catch", "char", "class", "const", "continue", "def", "default", "defer", "del", "delete", "do",
        "double", "elif", "else", "end", "enum", "except", "export", "extends", "extension", "false", "final", "finally", "float", "fn", "for", "foreach", "from", "fun", "func", "function", "global",
        "go", "guard", "if", "impl", "implements", "import", "in", "init", "inout", "instanceof", "int", "interface", "internal", "is", "lambda", "lazy", "let", "long", "match", "mod", "mut", "namespace",
        "new", "nil", "None", "not", "null", "nullptr", "of", "or", "override", "package", "pass", "private", "protected", "protocol", "pub", "public", "raise", "readonly", "repeat", "require", "return",
        "self", "Self", "static", "string", "struct", "super", "switch", "this", "throw", "throws", "trait", "true", "try", "type", "typealias", "typeof", "undefined", "unsigned", "use", "using", "val",
        "var", "void", "where", "while", "with", "yield", "True", "False",
    ]
    private static let sqlWords: Set<String> = [
        "add", "all", "alter", "and", "as", "asc", "begin", "between", "by", "cascade", "case", "column", "commit", "constraint", "create", "cross", "database", "default", "delete", "desc", "distinct",
        "drop", "else", "end", "exists", "foreign", "from", "full", "group", "having", "if", "in", "index", "inner", "insert", "into", "is", "join", "key", "left", "like", "limit", "not", "null",
        "offset", "on", "or", "order", "outer", "primary", "references", "returning", "right", "rollback", "select", "set", "table", "then", "truncate", "union", "unique", "update", "using", "values",
        "view", "when", "where", "with",
    ]

    // MARK: One pass over the characters

    private let text: [Character]
    private let language: Language
    private var out = AttributedString()
    private var i = 0
    /// Where the part without a colour begins.
    private var done = 0

    private init(_ text: [Character], _ language: Language) { self.text = text; self.language = language }

    private mutating func scan() {
        switch language {
        case .diff: diff()
        case .markup: markup()
        default: code()
        }
        flush(to: text.count)
    }

    private mutating func flush(to end: Int) {
        if done < end { out += AttributedString(String(text[done..<end])) }
        done = end
    }

    private mutating func mark(_ from: Int, _ to: Int, _ kind: Kind) {
        flush(to: from)
        var a = AttributedString(String(text[from..<to]))
        a.foregroundColor = kind.color
        out += a
        (done, i) = (to, to)
    }

    private func at(_ k: Int) -> Character? { text.indices.contains(k) ? text[k] : nil }
    private func starts(_ s: String, at k: Int) -> Bool { text[k...].starts(with: s) }
    private func lineEnd(_ k: Int) -> Int { text[k...].firstIndex(where: \.isNewline) ?? text.count }

    private func find(_ s: String, from k: Int) -> Int? {
        var k = k
        while k < text.count { if text[k] == s.first, starts(s, at: k) { return k + s.count }; k += 1 }
        return nil
    }

    private mutating func diff() {
        while i < text.count {
            let end = lineEnd(i)
            switch text[i] {
            case "+": mark(i, end, .added)
            case "-": mark(i, end, .removed)
            case "@": mark(i, end, .name)
            default: break
            }
            i = end + 1
        }
    }

    private mutating func markup() {
        while i < text.count {
            guard text[i] == "<" else { i += 1; continue }
            if starts("<!--", at: i) { mark(i, find("-->", from: i) ?? text.count, .comment); continue }
            var k = i + 1
            while let c = at(k), c.isLetter || c.isNumber || "/!?-:_".contains(c) { k += 1 }
            guard k > i + 1 else { i += 1; continue }
            mark(i, k, .keyword)
            while let c = at(i), c != ">" {
                if c == "\"" || c == "'", let end = string(at: i, spansLines: true) { mark(i, end, .string) }
                else if c.isLetter { let end = word(at: i); mark(i, end, .name) }
                else { i += 1 }
            }
            if at(i) == ">" { mark(i, i + 1, .keyword) }
        }
    }

    private mutating func code() {
        var isCommand = true
        while i < text.count {
            let c = text[i], before = at(i - 1)
            if let end = comment(at: i, before) { mark(i, end, .comment); continue }
            if c == "\"" || c == "'" || c == "`", language != .json || c == "\"",
               // Not the apostrophe within a word.
               language == .shell || c != "'" || before.map({ $0.isLetter || $0.isNumber }) != true || wordLength(before: i) <= 2 && language == .hash,
               !(language == .shell && c == "`"), let end = string(at: i, spansLines: language == .shell || c == "`") {
                mark(i, end, language == .json && isKey(end) ? .name : .string)
                isCommand = false
                continue
            }
            if language == .shell {
                if c == "$", let end = variable(at: i) { mark(i, end, .number); isCommand = false; continue }
                if c.isNewline { isCommand = at(i - 1) != "\\" || isCommand; i += 1; continue }
                if "|&;(`".contains(c) { isCommand = true; i += 1; continue }
                if c.isWhitespace || c == "\\" { i += 1; continue }
                shellWord(&isCommand)
                continue
            }
            if c.isASCII, c.isNumber, before.map({ $0.isLetter || $0.isNumber || $0 == "_" }) != true {
                var k = i
                while let d = at(k), d.isLetter || d.isNumber || d == "_" || d == "." && at(k + 1)?.isNumber == true { k += 1 }
                mark(i, k, .number)
            } else if c.isLetter || c == "_" {
                let end = word(at: i), w = String(text[i..<end])
                if before != ".", isKeyword(w) { mark(i, end, .keyword) }
                else if language == .hash, at(end) == ":", at(end + 1)?.isWhitespace != false, isFirstInLine(i) { mark(i, end, .name) }
                else if language != .json, language != .sql, w.first?.isUppercase == true || at(end) == "(" { mark(i, end, .name) }
                else { i = end }
            } else {
                i += 1
            }
        }
    }

    private mutating func shellWord(_ isCommand: inout Bool) {
        var k = i
        while let c = at(k), !c.isWhitespace, !"|&;()\"'`$<>".contains(c) { k += c == "\\" ? 2 : 1 }
        k = min(max(k, i + 1), text.count)
        let w = String(text[i..<k])
        if isCommand, Self.shellWords.contains(w) {
            mark(i, k, .keyword)
            isCommand = Self.leading.contains(w)
        } else if isCommand, let eq = w.firstIndex(of: "="), w[..<eq].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }), eq != w.startIndex {
            mark(i, i + w.distance(from: w.startIndex, to: eq), .number)
            i = k
        } else if isCommand, w != "$", !"<>)!{}[".contains(w.first ?? " ") {
            mark(i, k, .name)
            isCommand = Self.leading.contains(w)
        } else if w.first == "-", w.count > 1 {
            mark(i, k, .number)
        } else {
            i = k
        }
    }

    private func comment(at k: Int, _ before: Character?) -> Int? {
        switch language {
        case .shell, .hash: text[k] == "#" && before?.isWhitespace != false ? lineEnd(k) : nil
        case .sql where starts("--", at: k): lineEnd(k)
        case .code, .json, .sql:
            if text[k] != "/" { nil }
            else if starts("/*", at: k) { find("*/", from: k + 2) ?? text.count }
            // Not the address behind "https:".
            else if language != .sql, starts("//", at: k), before != ":" { lineEnd(k) }
            else { nil }
        default: nil
        }
    }

    /// Nil: it does not end, so it is something else.
    private func string(at start: Int, spansLines: Bool) -> Int? {
        let q = text[start]
        if q != "`", at(start + 1) == q, at(start + 2) == q { return find(String(repeating: q, count: 3), from: start + 3) }
        var k = start + 1
        while let c = at(k) {
            if c == q { return k + 1 }
            if c.isNewline, !spansLines { return nil }
            // Between single quotes of a shell it is an ordinary character.
            k += c == "\\" && !(language == .shell && q == "'") ? 2 : 1
        }
        return nil
    }

    private func variable(at start: Int) -> Int? {
        if at(start + 1) == "{" { return find("}", from: start) }
        var k = start + 1
        while let c = at(k), c.isLetter || c.isNumber || c == "_" { k += 1 }
        return k > start + 1 ? k : nil
    }

    private func word(at start: Int) -> Int {
        var k = start
        while let c = at(k), c.isLetter || c.isNumber || c == "_" { k += 1 }
        return k
    }

    private func wordLength(before k: Int) -> Int { text[..<k].reversed().prefix { $0.isLetter || $0.isNumber }.count }
    private func isKey(_ k: Int) -> Bool { text[k...].first { !$0.isWhitespace } == ":" }
    private func isFirstInLine(_ k: Int) -> Bool { text[..<k].reversed().prefix { !$0.isNewline }.allSatisfy { $0.isWhitespace || $0 == "-" } }

    private func isKeyword(_ w: String) -> Bool {
        switch language {
        case .json: ["true", "false", "null"].contains(w)
        case .sql: Self.sqlWords.contains(w.lowercased())
        default: Self.codeWords.contains(w)
        }
    }
}

extension CodeText.Kind {
    var color: Color {
        switch self {
        case .keyword: .codeKeyword
        case .string, .added: .codeString
        case .number: .codeNumber
        case .name: .codeName
        case .comment: .meta
        case .removed: .danger
        }
    }
}
