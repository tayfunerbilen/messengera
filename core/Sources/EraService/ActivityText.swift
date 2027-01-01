import EraCore
import Foundation

/// The line that says what Claude does. The plugin cuts it and makes it from Claude's own description; here it only has to be safe to show.
enum ActivityText {
    static let maxLength = 80
    static var now: String { tx("Right now: ", tr: "Şu an: ") }

    /// Nil when nothing is known: then the phone shows no line.
    static func clean(_ text: String?, tool: String?) -> String? {
        let line = (text ?? "").components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return tool.map(general) }
        let words = String(line.dropFirst(inEveryLanguage(now).first(where: line.hasPrefix)?.count ?? 0))
        // What had to be blacked out says too little to be shown with holes in it.
        guard isPlain(words), Redactor.redact(line) == line else { return tool.map(general) ?? tx("Working", tr: "Çalışıyor") }
        return RequestTexts.cut(line, maxLength)
    }

    /// Secrets are never shown. What had to be blacked out is left out with its whole line.
    static func clean(_ steps: [ActivityStep]?) -> [ActivityStep]? {
        guard let steps, !steps.isEmpty else { return nil }
        return steps.suffix(60).map { step in
            var s = step
            s.text = safe(s.text) ?? general("")
            s.object = s.object.flatMap(safe)
            return s
        }
    }

    static func clean(_ tasks: [SessionTask]?, now: Millis) -> [SessionTask]? {
        guard let tasks, !tasks.isEmpty else { return nil }
        return tasks.suffix(20).map { task in
            var t = task
            t.text = safe(t.text) ?? tx("Background task", tr: "Arka plan işi")
            t.now = t.now.flatMap(safe)
            t.since = t.since.map { min($0, now) }
            return t
        }
    }

    private static func safe(_ t: String) -> String? { Redactor.redact(t) == t ? RequestTexts.cut(t, maxLength) : nil }

    /// As the voice of a call says it. Nil: it would tell nothing.
    static func spoken(_ text: String?) -> String? {
        guard let text else { return nil }
        let words = String(text.dropFirst(inEveryLanguage(now).first(where: text.hasPrefix)?.count ?? 0)).trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty, !words.hasSuffix("…"), !inEveryLanguage(tx("Thinking", tr: "Düşünüyor")).contains(words) else { return nil }
        func isGeneral(_ tool: String) -> Bool { inEveryLanguage(general(tool)).contains(words) }
        if isGeneral("") || inEveryLanguage(tx("Working", tr: "Çalışıyor")).contains(words) { return nil }
        if isGeneral("Agent") { return tx("My helpers are working on it.", tr: "Yardımcılarım bunun üzerinde çalışıyor.") }
        let isOurs = ["Read", "Edit", "WebSearch", "Bash"].contains(where: isGeneral)
        // These speak of Claude, and now Claude speaks.
        return isOurs ? tx("I'm \(words.prefix(1).lowercased() + words.dropFirst()).", tr: words + "um.") : now + words + (words.last.map { ".!?".contains($0) } == true ? "" : ".")
    }

    static func general(_ tool: String) -> String {
        switch tool {
        case "Read", "Grep", "Glob", "LSP": tx("Looking at files", tr: "Dosyalara bakıyor")
        case "Edit", "Write", "NotebookEdit": tx("Editing files", tr: "Dosyaları düzenliyor")
        case "WebSearch", "WebFetch": web
        case "Agent", "Task": tx("Helpers are working", tr: "Yardımcıları çalışıyor")
        case "Bash": tx("Running a command", tr: "Komut çalıştırıyor")
        default: tool.lowercased().contains("browser") || tool.lowercased().contains("chrome") ? web : tx("Using a tool", tr: "Bir araç kullanıyor")
        }
    }

    private static var web: String { tx("Searching the web", tr: "İnternette araştırıyor") }

    // MARK: Plain words, and nothing else. The same rule as in plugin/hooks/activity.ts.

    private static func matches(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }

    /// Commands have no end, so it is not enough to look for them: the words have to look like a sentence of the user's language.
    static func isPlain(_ words: String) -> Bool {
        // Not by the rules of Turkish: "Install" would get a Turkish letter.
        let line = words.replacingOccurrences(of: "İ", with: "i").lowercased()
        guard !matches(line, technical), !matches(line, secret) else { return false }
        if matches(line, turkish), !matches(line, program) { return true }
        return Language.current == .en && matches(words, english) && !matches(words, key) && !matches(line, tool) && !matches(line, keyWords)
    }

    /// "Run the tests", "Looking at files", "Thinking": a word with a capital, as no command begins, or one with -ing. After it only words. A capital
    /// alone says little, so a single word needs its -ing too.
    private static let english = #"^(?:[A-Z][a-z]+(?= )|[A-Za-z][a-z]+ing\b)[,:]?(?: +[("'“‘]?[\p{L}\d][\p{L}\d'’.-]*+[)"”,:]*+)*+…?$"#
    /// Letters and digits mixed in one long word, or a word that is longer than any.
    private static let key = #"(?=[\w-]*[A-Za-z])(?=[\w-]*\d[\w-]*\d)[\w-]{12,}|[^ ]{25,}"#
    private static let keyWords = #"passcode|\b(api|private|access|secret|ssh|signing) keys?\b"#
    /// Of the programs below only those that are no words of English: "Find what makes the tests fail" is a sentence.
    private static let tool = #"\b(git|npm|npx|pnpm|yarn|deno|pip\d?|xcodebuild|xcrun|simctl|cmake|kubectl|terraform|psql|mysql|sqlite\d?|redis-cli|mongo|curl|wget|ssh|scp|rsync|sudo|su|rm|mv|cp|ls|cd|sed|awk|grep|killall|pkill|chmod|chown|mkdir|rmdir|env|zsh|sh|osascript|launchctl|codesign|openssl|gh|aws|gcloud|localhost)\b"#

    /// A Turkish letter, or a longer word with an ending that English and commands do not have.
    private static let turkish = #"[çğıöşüâîû]|\b[a-z]{3,}(ler|leri|lere|lerin|lerini|larini|yor|mek|mak|meyi|mayi)\b|\b(test|dosya|sonu[cç]|paket|sayfa|ekran|kod|sunucu)(ler|lar|u|yu|i|yi|a|ya)\b"#
    /// Signs of commands, an option, a file name, a name in code.
    private static let technical = #"[/\\~$`=|<>{}@_*;&]|(^|\s)-+\w|(^|\s)\.\w|\w\.[a-z]\w{0,9}\b|\d(\.\d+){3}|:\d"#
    private static let program = #"\b(git|npm|npx|pnpm|yarn|bun|deno|node|python\d?|pip\d?|ruby|gem|cargo|go|java|swift|xcodebuild|xcrun|simctl|make|cmake|docker|kubectl|helm|terraform|brew|apt|psql|mysql|sqlite\d?|redis-cli|mongo|curl|wget|ssh|scp|rsync|sudo|su|rm|mv|cp|ls|cd|cat|sed|awk|grep|find|kill|killall|pkill|chmod|chown|mkdir|rmdir|touch|echo|export|env|bash|zsh|sh|osascript|launchctl|defaults|codesign|openssl|claude|gh|aws|gcloud|vercel|railway)\b"#
    private static let secret = #"parola|[sş]ifre|anahtar|token|jeton|secret|password|passphrase|gizli|\bpin\b|kimlik bilgi|credential"#
}
