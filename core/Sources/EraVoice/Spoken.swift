import EraCore
import Foundation

/// What a session has written, short enough to be said in passing. All of it stands in the chat.
public enum Spoken {
    static let longest = 220

    /// The first one or two sentences without code, tables and folders. Nil when nothing is left that a voice can say.
    public static func short(_ written: String) -> String? {
        var t = Text.replace(written, "(?s)```.*?(```|$)", " ")
        t = Text.replace(t, "(?m)^\\s*\\|.*$", " ")
        // Links are left to `speakable`, which keeps their site.
        t = Text.replace(t, "(?<![\\w:/.])~?(?:/?[\\w.@-]+)?(?:/[\\w.@-]+)+/([\\w.@-]+)", "$1")
        // A heading says less than what stands below it.
        let body = Text.replace(t, "(?m)^\\s*#{1,6}\\s.*$", " ")
        t = Text.speakable(body.contains(where: \.isLetter) ? body : t, limit: 2_000)
        var kept: [String] = []
        for sentence in Text.sentences(t).filter({ $0.contains(where: \.isLetter) }).prefix(2) {
            guard kept.isEmpty || kept.joined().count + sentence.count <= longest else { break }
            kept.append(sentence)
        }
        guard let first = kept.first else { return nil }
        if first.count > longest {
            let words = first.prefix(longest).split(separator: " ").dropLast()
            return words.isEmpty ? String(first.prefix(longest)) + "…" : words.joined(separator: " ") + "…"
        }
        return kept.joined(separator: " ")
    }
}
