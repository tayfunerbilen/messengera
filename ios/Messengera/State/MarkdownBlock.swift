import EraCore
import Foundation

/// One paragraph, heading, item, table or block of code of a Markdown file. Unlike `AgentText`, which keeps what the user approves as it was written, this is for
/// reading: lines flow together and the marks are gone.
struct MarkdownBlock: Identifiable, Sendable, Equatable {
    enum Kind: Sendable, Equatable { case heading(Int), paragraph, code, rule, table(Table) }
    enum Marker: Sendable, Equatable { case bullet, number(Int), box(isDone: Bool) }

    struct Table: Sendable, Equatable {
        enum Side: Sendable { case leading, center, trailing }
        var columns: [Side]
        /// The first one is the head. Every row has a cell for each column.
        var rows: [[AttributedString]]

        /// Without rows of pictures that are not shown. An empty head is how many write a table without one.
        var shown: [(isHead: Bool, cells: [AttributedString])] {
            rows.enumerated().filter { !$0.element.allSatisfy { $0.characters.allSatisfy(\.isWhitespace) } }.map { ($0.offset == 0, $0.element) }
        }
    }

    let id: Int
    var kind: Kind
    var text = AttributedString()
    /// Of the lists around it.
    var depth = 0
    /// Only the first block of an item has one.
    var marker: Marker?
    /// Of the quotes around it.
    var quotes = 0
    /// Where a link within the file leads to, such as `#what-it-does`.
    var anchor: String?

    /// Nil: this is no Markdown that can be read.
    static func all(in text: String) -> [MarkdownBlock]? {
        let (front, body) = frontMatter(text)
        guard let parsed = try? AttributedString(markdown: body, options: .init(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)) else { return nil }
        var reader = Reader()
        if let front { reader.out.append(MarkdownBlock(id: 0, kind: .code, text: CodeText.styled(front, .hash))) }
        // The parts of one block stand next to each other.
        var parts: [Part] = [], intent: PresentationIntent?
        for run in parsed.runs {
            if !parts.isEmpty, run.presentationIntent != intent { reader.add(parts, intent); parts = [] }
            intent = run.presentationIntent
            parts.append(Part(text: String(parsed[run.range].characters), style: run.inlinePresentationIntent ?? [], link: run.link, isPicture: run.imageURL != nil))
        }
        if !parts.isEmpty { reader.add(parts, intent) }
        return reader.out
    }

    /// Long ones take a moment, so the screen does not wait for them.
    @concurrent static func read(_ text: String) async -> [MarkdownBlock]? { all(in: text) }

    static func isMarkdown(_ ending: String) -> Bool { ["md", "markdown", "mdown", "mkd", "mdx"].contains(ending.lowercased()) }

    /// Notes and skills begin with values between two lines of dashes.
    private static func frontMatter(_ text: String) -> (front: String?, body: String) {
        let text = String(text.trimmingPrefix("\u{FEFF}")).replacing("\r\n", with: "\n")
        guard text.hasPrefix("---\n"), let m = text.prefixMatch(of: /---\n((?:[^\n]*\n)*?)---[ \t]*(?:\n|$)/), m.1.prefixMatch(of: /[\w\-]+:/) != nil else { return (nil, text) }
        return (m.1.trimmingCharacters(in: .newlines), String(text[m.range.upperBound...]))
    }

    /// As GitHub names a heading.
    static func anchor(of heading: String) -> String {
        String(heading.lowercased().compactMap { $0 == " " ? "-" : $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : nil })
    }

    struct Part { var text: String; var style: InlinePresentationIntent; var link: URL?; var isPicture = false }
}

private struct Reader {
    var out: [MarkdownBlock] = []
    private var items: Set<Int> = [], anchors: [String: Int] = [:]
    /// Of the table that is being read: what it is, and the row that the last cell was in.
    private var table: Int?, row: Int?

    mutating func add(_ parts: [MarkdownBlock.Part], _ intent: PresentationIntent?) {
        let around = intent?.components ?? []
        // The innermost comes first.
        guard let inner = around.first else {
            // HTML between the paragraphs: what it says, without its tags.
            let words = Self.words(parts.map(\.text).joined())
            if !words.isEmpty { append(.paragraph, AttributedString(words)) }
            return
        }
        var block = MarkdownBlock(id: out.count, kind: .paragraph)
        for c in around {
            switch c.kind {
            case .orderedList, .unorderedList: block.depth += 1
            case .blockQuote: block.quotes += 1
            default: break
            }
        }
        if let i = around.firstIndex(where: { if case .listItem = $0.kind { true } else { false } }), items.insert(around[i].identity).inserted,
           case .listItem(let n) = around[i].kind {
            block.marker = around.dropFirst(i + 1).first?.kind == .orderedList ? .number(n) : .bullet
        }
        var parts = parts
        switch inner.kind {
        case .header(let level):
            block.kind = .heading(level)
            let name = MarkdownBlock.anchor(of: parts.map(\.text).joined()), n = anchors[name, default: 0]
            anchors[name] = n + 1
            block.anchor = n == 0 ? name : "\(name)-\(n)"
        case .codeBlock(let language):
            block.kind = .code
            let code = parts.map(\.text).joined().trimmingSuffix(while: \.isNewline)
            block.text = CodeText.styled(code, language.flatMap(CodeText.language) ?? CodeText.guess(code), limit: 20_000)
            out.append(block)
            return
        case .thematicBreak:
            block.kind = .rule
            out.append(block)
            return
        case .tableCell(let column):
            cell(parts, column, around, block)
            return
        default:
            if block.marker != nil, let first = parts.first?.text, let m = first.prefixMatch(of: /\[([ xX])\]\s+/) {
                block.marker = .box(isDone: m.1 != " ")
                parts[0].text = String(first[m.range.upperBound...])
            }
        }
        block.text = Self.styled(parts)
        // Only a tag, or a picture without words.
        if !block.text.characters.allSatisfy(\.isWhitespace) || block.marker != nil { out.append(block) }
    }

    private mutating func append(_ kind: MarkdownBlock.Kind, _ text: AttributedString) { out.append(MarkdownBlock(id: out.count, kind: kind, text: text)) }

    /// Empty cells are left out by the parser, so every one is put where it says it belongs.
    private mutating func cell(_ parts: [MarkdownBlock.Part], _ column: Int, _ around: [PresentationIntent.IntentType], _ block: MarkdownBlock) {
        guard around.count > 2, case .table(let columns) = around[2].kind else { return }
        if table != around[2].identity {
            (table, row) = (around[2].identity, nil)
            var block = block
            block.kind = .table(.init(columns: columns.map { $0.alignment == .center ? .center : $0.alignment == .right ? .trailing : .leading }, rows: [[AttributedString](repeating: .init(), count: columns.count)]))
            out.append(block)
        }
        guard let last = out.indices.last, case .table(var t) = out[last].kind, t.columns.indices.contains(column) else { return }
        // The head has the number 0.
        let n = if case .tableRow(let n) = around[1].kind { n } else { 0 }
        while t.rows.count <= n { t.rows.append([AttributedString](repeating: .init(), count: t.columns.count)) }
        t.rows[n][column] = Self.styled(parts)
        out[last].kind = .table(t)
    }

    // MARK: Within a block

    private static func styled(_ parts: [MarkdownBlock.Part]) -> AttributedString {
        var out = AttributedString()
        for p in parts {
            if p.style.contains(.inlineHTML) {
                if p.text.wholeMatch(of: /<br\s*\/?>/.ignoresCase()) != nil { out += AttributedString("\n") }
                else if let words = pictureWords(p.text) { out += picture(words) }
                // `Array<String>` outside of code looks like a tag.
                else if !isTag(p.text) { out += AttributedString(p.text) }
                continue
            }
            var a = AttributedString(p.style.contains(.lineBreak) ? "\n" : p.text)
            let style = p.style.intersection([.emphasized, .stronglyEmphasized, .code, .strikethrough])
            if !style.isEmpty { a.inlinePresentationIntent = style }
            // Files next to this one are on the Mac and cannot be opened here.
            if let url = p.link, ["http", "https", "mailto"].contains(url.scheme?.lowercased()) || url.relativeString.hasPrefix("#") { a.link = url }
            a = AgentText.coloured(a)
            // Pictures are not fetched: whoever keeps them would learn who reads the file, and when.
            out += p.isPicture ? picture(p.text) : a
        }
        return out
    }

    private static func picture(_ words: String) -> AttributedString {
        var a = AttributedString(words)
        a.foregroundColor = .meta
        return a
    }

    private static func pictureWords(_ tag: String) -> String? { tag.firstMatch(of: /(?s)^<img\s.*?\balt="([^"]*)"/.ignoresCase()).map { String($0.1) } }

    private static let tags: Set<Substring> = [
        "a", "abbr", "b", "blockquote", "br", "center", "code", "dd", "del", "details", "div", "dl", "dt", "em", "figcaption", "figure", "font", "h1", "h2", "h3", "h4", "h5", "h6", "hr", "i", "img", "ins",
        "kbd", "li", "mark", "ol", "p", "picture", "pre", "s", "samp", "small", "source", "span", "strong", "sub", "summary", "sup", "svg", "table", "tbody", "td", "tfoot", "th", "thead", "tr", "u", "ul", "video",
    ]

    private static func isTag(_ text: String) -> Bool {
        text.hasPrefix("<!--") || text.prefixMatch(of: /<\/?([A-Za-z][A-Za-z0-9]*)/).map { tags.contains(Substring($0.1.lowercased())) } == true
    }

    private static func words(_ html: String) -> String {
        html.replacing(/(?s)<!--.*?-->/, with: "").replacing(/<[^<>]+>/) { pictureWords(String($0.0)) ?? (isTag(String($0.0)) ? "" : String($0.0)) }
            .replacing("&nbsp;", with: " ").replacing("&lt;", with: "<").replacing("&gt;", with: ">").replacing("&amp;", with: "&")
            .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

private extension String {
    func trimmingSuffix(while isEnd: (Character) -> Bool) -> String { String(self[..<(lastIndex { !isEnd($0) }.map(index(after:)) ?? startIndex)]) }
}
