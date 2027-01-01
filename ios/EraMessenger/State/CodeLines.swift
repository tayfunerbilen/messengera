import SwiftUI

/// A file of code, line by line, so that a long one is only drawn as far as it is seen.
struct CodeLines: Sendable {
    /// Behind them the text keeps its own colour.
    private static let coloured = 300_000
    /// A file made by a machine has all in one line, and no screen can draw that.
    private static let longest = 3_000
    let lines: [AttributedString]
    /// Places that the longest line takes. Some signs take two.
    let columns: Int

    @concurrent static func read(_ text: String, file: String) async -> CodeLines {
        CodeLines(text.replacing("\r\n", with: "\n"), CodeText.languageOfFile(file) ?? .plain)
    }

    init(_ text: String, _ language: CodeText.Language) {
        var out: [AttributedString] = [], line = AttributedString(), length = 0, columns = 0, widest = 0
        let all = CodeText.styled(text, language, limit: Self.coloured)
        for run in all.runs {
            for (i, piece) in String(all[run.range].characters).split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                if i > 0 { out.append(line); line = AttributedString(); length = 0; widest = max(widest, columns); columns = 0 }
                guard length < Self.longest, !piece.isEmpty else { continue }
                let isCut = piece.count > Self.longest - length
                // A tab would be as wide as the system likes.
                let shown = (isCut ? piece.prefix(Self.longest - length) + " …" : String(piece)).replacing("\t", with: "    ")
                columns += shown.utf8.count == shown.count ? shown.count : shown.reduce(0) { $0 + ($1.unicodeScalars.first!.value < 0x1100 ? 1 : 2) }
                var a = AttributedString(shown)
                a.foregroundColor = run.foregroundColor
                line += a
                length += isCut ? Self.longest : piece.count
            }
        }
        // The last line of a file usually ends too, and then none follows.
        if !line.characters.isEmpty || out.isEmpty { out.append(line) }
        lines = out
        self.columns = max(widest, columns)
    }
}

extension CodeText {
    /// Some are known by their whole name.
    static func languageOfFile(_ path: String) -> Language? {
        switch path.ending {
        case "": language(path.name.trimmingCharacters(in: .punctuationCharacters))
        case "xcstrings", "webmanifest", "resolved", "ipynb", "geojson": .json
        case "xcconfig", "conf", "cfg", "properties", "gitignore", "dockerignore", "editorconfig", "env", "example", "lock", "tf": .hash
        case "astro", "svelte", "xsd", "storyboard", "xib", "entitlements", "xcscheme", "svg": .markup
        case "mts", "cts", "sass", "gradle", "metal", "glsl", "swiftinterface", "sol", "zig", "lua": .code
        case let e: language(e)
        }
    }
}
