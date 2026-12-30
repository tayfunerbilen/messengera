import EraCore
import Foundation

/// The line that says what Claude does. The plugin cuts it and makes it from Claude's own description; here it only has to be safe to show.
enum ActivityText {
    static let maxLength = 80
    private static let now = "Şu an: "

    /// Nil when nothing is known: then the phone shows no line.
    static func clean(_ text: String?, tool: String?) -> String? {
        let line = (text ?? "").components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return tool.map(general) }
        let words = line.hasPrefix(now) ? String(line.dropFirst(now.count)) : line
        // What had to be blacked out says too little to be shown with holes in it.
        guard isPlain(words), Redactor.redact(line) == line else { return tool.map(general) ?? "Çalışıyor" }
        return RequestTexts.cut(line, maxLength)
    }

    /// Secrets are never shown. What had to be blacked out is left out with its whole line.
    static func clean(_ steps: [ActivityStep]?) -> [ActivityStep]? {
        guard let steps, !steps.isEmpty else { return nil }
        return steps.suffix(60).map { step in
            var s = step
            func safe(_ t: String) -> String? { Redactor.redact(t) == t ? RequestTexts.cut(t, maxLength) : nil }
            s.text = safe(s.text) ?? general("")
            s.object = s.object.flatMap(safe)
            return s
        }
    }

    static func general(_ tool: String) -> String {
        switch tool {
        case "Read", "Grep", "Glob", "LSP": "Dosyalara bakıyor"
        case "Edit", "Write", "NotebookEdit": "Dosyaları düzenliyor"
        case "WebSearch", "WebFetch": "İnternette araştırıyor"
        case "Agent", "Task": "Yardımcıları çalışıyor"
        case "Bash": "Komut çalıştırıyor"
        default: tool.lowercased().contains("browser") || tool.lowercased().contains("chrome") ? "İnternette araştırıyor" : "Bir araç kullanıyor"
        }
    }

    // MARK: Turkish words, and nothing else. The same rule as in plugin/hooks/activity.ts.

    private static func matches(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }

    /// Commands have no end, so it is not enough to look for them: the words have to look Turkish.
    static func isPlain(_ words: String) -> Bool {
        // Not by the rules of Turkish: "Install" would get a Turkish letter.
        let line = words.replacingOccurrences(of: "İ", with: "i").lowercased()
        return matches(line, turkish) && !matches(line, technical) && !matches(line, program) && !matches(line, secret)
    }

    /// A Turkish letter, or a longer word with an ending that English and commands do not have.
    private static let turkish = #"[çğıöşüâîû]|\b[a-z]{3,}(ler|leri|lere|lerin|lerini|larini|yor|mek|mak|meyi|mayi)\b|\b(test|dosya|sonu[cç]|paket|sayfa|ekran|kod|sunucu)(ler|lar|u|yu|i|yi|a|ya)\b"#
    /// Signs of commands, an option, a file name, a name in code.
    private static let technical = #"[/\\~$`=|<>{}@_*;&]|(^|\s)-+\w|(^|\s)\.\w|\w\.[a-z]\w{0,9}\b|\d(\.\d+){3}|:\d"#
    private static let program = #"\b(git|npm|npx|pnpm|yarn|bun|deno|node|python\d?|pip\d?|ruby|gem|cargo|go|java|swift|xcodebuild|xcrun|simctl|make|cmake|docker|kubectl|helm|terraform|brew|apt|psql|mysql|sqlite\d?|redis-cli|mongo|curl|wget|ssh|scp|rsync|sudo|su|rm|mv|cp|ls|cd|cat|sed|awk|grep|find|kill|killall|pkill|chmod|chown|mkdir|rmdir|touch|echo|export|env|bash|zsh|sh|osascript|launchctl|defaults|codesign|openssl|claude|gh|aws|gcloud|vercel|railway)\b"#
    private static let secret = #"parola|[sş]ifre|anahtar|token|jeton|secret|password|passphrase|gizli|\bpin\b|kimlik bilgi|credential"#
}
