import EraVoice
import Foundation

/// Which fields hold something that nobody is told and that nothing is typed into without a question: passwords, cards, PINs and codes that work once.
enum SecretField {
    /// In every form that Turkish gives them, also inside a name such as "newPassword".
    private static let parts = ["password", "passwd", "passcode", "passphrase", "sifre", "parola"]
    /// Whole words, after `words`.
    private static let names = "\\b(pwd|cvv2?|cvc2?|csc|cvn|t?otp|2fa|mfa"
        // The pin on a map has a name and a colour.
        + "|pin(i|in|ini|iniz|inizi)?(?! (adi|ismi|basligi|rengi|notu|aciklama\\w*|name|title|label|colou?r|note|description|location)\\b)|pin ?(kod\\w*|code|no|number)"
        + "|kart(i|in|iniz|inizin)? ?(uzerindeki )?(numara\\w*|no|nr|num)|(card|cc) ?(number|num|no|nr|csc|cvv|cvc)|cc ?exp\\w*"
        + "|(guvenlik|dogrulama|onay|aktivasyon|sms|giris|kurtarma|tek kullanimlik) ?kod\\w*|(haneli|basamakli) (\\w+ )?kod\\w*|(gelen|gonderilen|gonderdigimiz|yolladigimiz) (\\w+ )?kod\\w*"
        + "|(security|verification|confirmation|activation|recovery|backup|login|sms|auth\\w*|one ?time) ?codes?|digit (\\w+ )?code|code (that )?(we|you) (\\w+ )?(sent|got|received))\\b"

    /// Lower case, without the marks of Turkish letters, and "cardNumber" and "card_number" are two words.
    private static func words(_ s: String) -> String {
        s.replacingOccurrences(of: "(?<=\\p{Ll})(?=\\p{Lu})", with: " ", options: .regularExpression)
            .lowercased(with: Locale(identifier: "tr_TR")).replacingOccurrences(of: "\u{131}", with: "i").folding(options: .diacriticInsensitive, locale: nil)
            .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }
    private static func matches(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }

    /// By one of its names: the label, what stands in it while it is empty, or what the program calls it.
    static func isNamed(_ s: String) -> Bool {
        let w = words(s)
        return parts.contains(where: w.contains) || matches(w, names) || matches(s.trimmingCharacters(in: .whitespaces), "^[\\dxX•*#·_]{4}([ -][\\dxX•*#·_]{4}){3}$")
    }

    /// The number of a card is one wherever it stands.
    static func isCard(_ value: String?) -> Bool {
        let digits = (value ?? "").filter { $0 != " " && $0 != "-" }.map { $0.isASCII ? $0.wholeNumberValue ?? -1 : -1 }
        guard 13...19 ~= digits.count, digits.allSatisfy({ $0 >= 0 }), 2...6 ~= digits[0] else { return false }
        return digits.reversed().enumerated().reduce(0) { $0 + ($1.offset % 2 == 0 ? $1.element : ($1.element * 2 - ($1.element > 4 ? 9 : 0))) } % 10 == 0
    }

    /// Fields without a name of their own are named by the text before them, and the boxes for one digit each by what stands before the first.
    struct Order {
        private var isLed = false
        /// Asked for each thing in reading order.
        mutating func isSecret(_ kind: ScreenElement.Kind, _ label: String) -> Bool {
            if kind == .field, !SecretField.matches(SecretField.words(label), "[a-z]") || SecretField.matches(SecretField.words(label), "^(digit|character|hane|rakam|basamak|karakter) \\d+( (of )?\\d+)?$") { return isLed }
            isLed = kind == .text && SecretField.isNamed(label)
            return false
        }
    }
}
