import Foundation

/// The line that says what Claude does. The plugin cuts it and makes it from Claude's own description; here it only has to be safe to show.
enum ActivityText {
    static let maxLength = 80

    /// Nil when nothing is known: then the phone shows no line.
    static func clean(_ text: String?, tool: String?) -> String? {
        let line = (text ?? "").components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        // What had to be blacked out says too little to be shown with holes in it.
        guard !line.isEmpty, Redactor.redact(line) == line else { return tool.map(general) ?? (line.isEmpty ? nil : "Çalışıyor") }
        return RequestTexts.cut(line, maxLength)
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
}
