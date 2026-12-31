import EraCore
import EraVoice
import Foundation

/// What the project looks like from above, and pieces of its files, for whoever answers a question during a call. Only files that git knows are opened.
enum ProjectReader {
    /// Characters.
    static let longestMap = 60_000
    private static let longestPiece = 12_000, longestOpened = 30_000, wholeFile = 14_000, largest = 400_000, longestLine = 400
    private static let code: Set<String> = ["swift", "ts", "tsx", "js", "jsx", "mjs", "py", "sh", "go", "rs", "kt", "java", "rb", "php", "cs", "c", "h", "cpp", "hpp", "m", "mm", "vue", "svelte", "dart", "ex", "scala", "lua", "sql"]
    private static let naming = try! NSRegularExpression(
        pattern: "^\\s*(?:(?:export|default|public|private|protected|internal|fileprivate|static|final|async|abstract|open|override|nonisolated|pub|@\\w+(?:\\([^)\\n]*\\))?)\\s+)*(?:func|fn|fun|class|struct|enum|protocol|actor|extension|interface|trait|impl|type|function|def|const|let|var|val|case|module)\\s+([A-Za-z_]\\w{3,})",
        options: .anchorsMatchLines)

    /// Nil: no git project.
    static func map(of root: String) async -> String? {
        guard let files = await Git.files(in: root) else { return nil }
        return await offPool {
            let open = files.filter { !isSecret($0) }
            let about = ["README.md", "CLAUDE.md"].compactMap { n in open.contains(n) ? text(n, in: root).map { "\(n):\n\(Redactor.redact($0).prefix(5000))" } : nil }
            return ([Redactor.redact(Git.listed(open))] + about).joined(separator: "\n\n")
        }
    }

    static func names(in root: String) async -> String? {
        guard let files = await Git.files(in: root) else { return nil }
        return await offPool { Redactor.redact(named(files.filter { !isSecret($0) }, in: root)) }
    }

    /// Of a very large project the names are left out, and then the files.
    private static func named(_ files: [String], in root: String) -> String {
        guard files.count <= 4000 else { return Git.listed(files, limit: longestMap) }
        // Tests repeat the names of what they test.
        let rows = files.filter { $0.range(of: "(^|/)[^/]*([Tt]ests?|__tests__|spec)/", options: .regularExpression) == nil }.map { f -> (String, [String]) in
            guard code.contains((f as NSString).pathExtension.lowercased()), let t = text(f, in: root) else { return (f, []) }
            var found: [String] = []
            for m in naming.matches(in: t, range: NSRange(t.startIndex..., in: t)) {
                guard let r = Range(m.range(at: 1), in: t) else { continue }
                let n = String(t[r])
                if !found.contains(n) { found.append(n) }
                if found.count == 25 { break }
            }
            return (f, found)
        }
        for most in [25, 12, 5, 0] {
            let all = rows.map { $0.1.isEmpty || most == 0 ? $0.0 : "\($0.0): \($0.1.prefix(most).joined(separator: " "))" }.joined(separator: "\n")
            if all.count <= longestMap { return all }
        }
        return Git.listed(files, limit: longestMap)
    }

    /// The lines around the words, with their numbers. Short files as a whole.
    static func open(_ wanted: [Wanted], in root: String) async -> [String] {
        guard !wanted.isEmpty, let files = await Git.files(in: root).map(Set.init) else { return [] }
        return await offPool {
            var length = 0
            return wanted.compactMap { w in
                guard files.contains(w.path), !isSecret(w.path), length < longestOpened, let t = text(w.path, in: root) else { return nil }
                // Before it is cut and numbered: half a key does not look like one any more.
                let clean = Redactor.redact(t)
                let piece = "\(root)/\(w.path):\n\(lines(of: clean, with: w.words, isNumbered: count(clean) == count(t)).prefix(longestOpened - length))"
                length += piece.count
                return piece
            }
        }
    }

    private static func count(_ text: String) -> Int { text.count { $0.isNewline } }

    static func lines(of text: String, with words: [String], isNumbered: Bool = true) -> String {
        let all = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var kept = Set<Int>()
        if text.count <= wholeFile { kept = Set(all.indices) } else {
            for w in words { for i in all.indices.filter({ all[$0].localizedCaseInsensitiveContains(w) }).prefix(6) { kept.formUnion(max(0, i - 8)..<min(all.count, i + 18)) } }
            if kept.isEmpty { kept = Set(0..<min(60, all.count)) }
        }
        var out = "", last = -1
        for i in kept.sorted() {
            if i != last + 1 { out += "[…]\n" }
            out += (isNumbered ? "\(i + 1) " : "") + (all[i].count > longestLine ? all[i].prefix(longestLine) + " […]" : all[i]) + "\n"
            last = i
            if out.count > longestPiece { return out + "[…]" }
        }
        return out
    }

    /// Nil: too large, no text, or a link that leads out of the project.
    private static func text(_ path: String, in root: String) -> String? {
        let base = URL(fileURLWithPath: root).resolvingSymlinksInPath().path + "/", file = URL(fileURLWithPath: root + "/" + path).resolvingSymlinksInPath().path
        guard file.hasPrefix(base), !isSecret(String(file.dropFirst(base.count))), let size = (try? FileManager.default.attributesOfItem(atPath: file))?[.size] as? Int, size <= largest else { return nil }
        return try? String(contentsOfFile: file, encoding: .utf8)
    }

    static func isSecret(_ path: String) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        return SecretFiles.names.contains { name in parts.contains { fnmatch(name, $0, FNM_CASEFOLD) == 0 } } || SecretFiles.folders.contains { parts.dropLast().contains($0) }
    }
}
