import EraCore

/// What is said about a message that did not get through, and what helps.
struct MessageFailure: Equatable, Sendable {
    var title: String
    var canResend: Bool

    init(_ m: ChatMessage) {
        // Before the others: the Mac also marks such a message as failed.
        if m.voice?.isUnclear == true || m.failure == .unclear { (title, canResend) = ("Ne dediğin anlaşılamadı.", false); return }
        (title, canResend) = switch m.failure {
        case .off: ("Bu sohbetin telefon bağlantısı kapalı.", false)
        case .expired: ("7 gün boyunca okunamadı.", true)
        case .file: ("Dosya Mac'e ulaşmadı.", true)
        case .tooLarge: (m.attachments.isEmpty ? "Mesaj çok uzun." : "Dosya çok büyük.", false)
        case .refused: ("Bu mesaj Claude'a verilemedi.", true)
        case .unclear, nil: ("Mesaj gönderilemedi.", true)
        }
    }
}
