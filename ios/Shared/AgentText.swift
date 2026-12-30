import Foundation

/// Agents write a little Markdown: headings, bullets, **bold**, `code`, code blocks and links are understood. Every other character stays visible, above all in
/// what the user approves: paths such as `src/**/*.o` or `__init__.py`, and where a link leads. The app gives it colours; notifications show it plain.
enum AgentText {
    static func parsed(_ text: String) -> AttributedString { joined(parts(text).map(\.text)) }

    /// Sentences, or one block of code.
    struct Part {
        var text: AttributedString
        var isCode = false
        /// As it stands behind the fence.
        var language = ""
    }

    static func joined(_ lines: [AttributedString]) -> AttributedString {
        lines.enumerated().reduce(into: AttributedString()) { $0 += $1.offset == 0 ? $1.element : AttributedString("\n") + $1.element }
    }

    static func parts(_ text: String) -> [Part] {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var out: [Part] = [], sentences: [AttributedString] = []
        var i = 0
        func endSentences() {
            if !sentences.isEmpty { out.append(Part(text: joined(sentences))) }
            sentences = []
        }
        while i < lines.count {
            guard let fence = Fence(lines[i]) else {
                sentences.append(line(lines[i]))
                i += 1
                continue
            }
            let end = lines[(i + 1)...].firstIndex(where: fence.isClosed) ?? lines.count
            let code = (fence.words.isEmpty ? [] : [fence.words]) + lines[(i + 1)..<end]
            if !code.isEmpty {
                endSentences()
                out.append(Part(text: block(code.joined(separator: "\n")), isCode: true, language: fence.language))
            }
            i = end + 1
        }
        endSentences()
        return out
    }

    /// Without the marks, for one line in a list.
    static func plain(_ text: String) -> String { String(parsed(text).characters) }

    /// Only the addresses are found.
    static func addresses(_ text: String) -> AttributedString { linked(text[...], []) }

    /// The first heading of a plan.
    static func firstHeading(_ text: String) -> String? {
        text.split(whereSeparator: \.isNewline).lazy.compactMap(heading).first.map { String(inline($0, []).characters) }
    }

    // MARK: Lines

    private struct Fence {
        let mark: Substring
        /// What stands behind the mark, unless it is only the name of a language.
        let words: Substring
        let language: String

        init?(_ line: Substring) {
            let line = line.drop(while: \.isWhitespace)
            guard let c = line.first, c == "`" || c == "~" else { return nil }
            mark = line.prefix { $0 == c }
            let rest = line[mark.endIndex...]
            guard mark.count >= 3, !rest.contains("`") else { return nil }
            words = rest.wholeMatch(of: /[\w+#.\-]*\s*/) == nil ? rest : ""
            language = words.isEmpty ? rest.trimmingCharacters(in: .whitespaces) : ""
        }

        func isClosed(by line: Substring) -> Bool {
            let end = line.trimmingCharacters(in: .whitespaces)
            return end.count >= mark.count && end.allSatisfy { $0 == mark.first }
        }
    }

    private static func heading(_ line: Substring) -> Substring? {
        start(of: line) == "#" ? line.wholeMatch(of: /\s{0,3}#{1,6}\s+(\S.*)/)?.1 : nil
    }

    /// Asked first, because a regex for every line of a long chat takes its time.
    private static func start(of line: Substring) -> Character? { line.first { !$0.isWhitespace } }

    private static func line(_ line: Substring) -> AttributedString {
        if let words = heading(line) { return inline(words, .stronglyEmphasized) }
        if let c = start(of: line), c == "-" || c == "*", let m = line.wholeMatch(of: /(\s*)[\-*]\s+(\S.*)/) { return AttributedString(m.1 + "• ") + inline(m.2, []) }
        return inline(line, [])
    }

    /// Tells a code block from `code` within a sentence.
    private static func block(_ code: String) -> AttributedString {
        var a = piece(code, .code)
        a.presentationIntent = PresentationIntent(.codeBlock(languageHint: nil), identity: 1)
        return a
    }

    // MARK: Within a line

    private static func inline(_ s: Substring, _ intent: InlinePresentationIntent) -> AttributedString {
        var out = AttributedString()
        var done = s.startIndex, i = s.startIndex
        while let mark = s[i...].firstIndex(where: { $0 == "`" || $0 == "*" || $0 == "[" }) {
            if let (link, end) = link(at: mark, in: s, intent) {
                out += linked(s[done..<mark], intent) + link
                (done, i) = (end, end)
            } else if let (words, end) = code(at: mark, in: s) {
                out += linked(s[done..<mark], intent)
                out += piece(words, intent.union(.code))
                (done, i) = (end, end)
            } else if let (words, end) = bold(at: mark, in: s) {
                out += linked(s[done..<mark], intent)
                out += inline(words, intent.union(.stronglyEmphasized))
                (done, i) = (end, end)
            } else {
                i = run(at: mark, in: s).endIndex
            }
        }
        return out + linked(s[done...], intent)
    }

    private static func run(at i: String.Index, in s: Substring) -> Substring { s[i...].prefix { $0 == s[i] } }

    /// It ends with as many marks as it began with.
    private static func code(at i: String.Index, in s: Substring) -> (words: Substring, end: String.Index)? {
        guard s[i] == "`" else { return nil }
        let open = run(at: i, in: s)
        var from = open.endIndex
        while let k = s[from...].firstIndex(of: "`") {
            let close = run(at: k, in: s)
            if close.count == open.count { return (s[open.endIndex..<k], close.endIndex) }
            from = close.endIndex
        }
        return nil
    }

    /// Only around words. In a path the same marks mean something else.
    private static func bold(at i: String.Index, in s: Substring) -> (words: Substring, end: String.Index)? {
        let open = run(at: i, in: s)
        guard open == "**", s[..<i].last.map({ $0.isWhitespace || "([\"'“‘«:—,;".contains($0) }) ?? true,
              let first = s[open.endIndex...].first, !first.isWhitespace, !"/\\.".contains(first) else { return nil }
        var from = open.endIndex
        while let k = s[from...].firstIndex(where: { $0 == "`" || $0 == "*" }) {
            if let (_, end) = code(at: k, in: s) { from = end; continue }
            let close = run(at: k, in: s), after = s[close.endIndex...]
            if close == "**", let last = s[..<k].last, !last.isWhitespace, !"/\\".contains(last), after.prefixMatch(of: /[\w\/\\]|\.\w/) == nil {
                return (s[open.endIndex..<k], close.endIndex)
            }
            from = close.endIndex
        }
        return nil
    }

    // MARK: Links

    /// `[words](address)`. The host follows in brackets unless the words name it, so that nothing leads elsewhere than it says.
    private static func link(at i: String.Index, in s: Substring, _ intent: InlinePresentationIntent) -> (AttributedString, end: String.Index)? {
        guard s[i] == "[", let m = s[i...].prefixMatch(of: /\[([^\[\]]+)\]\((https?:\/\/[^\s()]+)\)/),
              let url = URL(string: String(m.2)), let host = url.host(percentEncoded: false) else { return nil }
        let words = String(inline(m.1, []).characters), name = bare(host)
        let link = address(words[...], url, intent)
        return (bare(words).hasPrefix(name) ? link : link + piece(" (\(name))", intent), m.range.upperBound)
    }

    private static func bare(_ address: String) -> String {
        String(address.lowercased().trimmingPrefix(/https?:\/\//).trimmingPrefix("www."))
    }

    private static func linked(_ s: Substring, _ intent: InlinePresentationIntent) -> AttributedString {
        guard s.contains(".") else { return piece(s, intent) }
        // "example.com'a": the ending of a Turkish word is not part of the address.
        let text = String(s), plain = text.replacing(/['’]/, with: " ")
        var out = AttributedString()
        var done = text.startIndex
        for m in detector?.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) ?? [] {
            guard let url = m.url, let range = Range(m.range, in: text), isMeant(text[range], url) else { continue }
            out += piece(text[done..<range.lowerBound], intent) + address(text[range], url, intent)
            done = range.upperBound
        }
        return out + piece(text[done...], intent)
    }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// Many names of files look like addresses: README.md, app.sh, main.rs.
    private static func isMeant(_ words: Substring, _ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "mailto": true
        case "http", "https": words.contains("://") || words.lowercased().hasPrefix("www.") || ["com", "net", "org", "tr"].contains(url.host()?.split(separator: ".").last?.lowercased())
        default: false
        }
    }

    private static func address(_ words: Substring, _ url: URL, _ intent: InlinePresentationIntent) -> AttributedString {
        var a = piece(words, intent)
        a.link = url
        return a
    }

    private static func piece(_ s: String, _ intent: InlinePresentationIntent) -> AttributedString { piece(s[...], intent) }

    private static func piece(_ s: Substring, _ intent: InlinePresentationIntent) -> AttributedString {
        var a = AttributedString(s)
        if !intent.isEmpty { a.inlinePresentationIntent = intent }
        return a
    }
}
