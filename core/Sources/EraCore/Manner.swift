import Foundation

/// How the user wants to be spoken to. They choose it on the phone, which tells the Mac in `PhoneHello`.
public struct Manner: Codable, Sendable, Hashable {
    public enum Style: String, Codable, Sendable, CaseIterable {
        case warm, chatty, brief, formal
        /// One that only a newer version knows must not make the whole message unreadable.
        public init(from d: Decoder) throws { self = Style(rawValue: try d.singleValueContainer().decode(String.self)) ?? .warm }
    }
    /// What they are called, with everything that belongs to it: "Ahmet Bey". Nil: nobody has said.
    public var name: String?
    public var style: Style

    public init(name: String? = nil, style: Style = .warm) {
        self.name = name.flatMap(Self.clean)
        self.style = style
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        self.init(name: try c.decodeIfPresent(String.self, forKey: .name), style: try c.decodeIfPresent(Style.self, forKey: .style) ?? .warm)
    }

    public static let longestName = 30
    /// It is read aloud and stands in the instructions of a model, so it is a name and nothing else.
    static func clean(_ name: String) -> String? {
        let allowed = name.map { $0.isLetter || "-'’.".contains($0) ? $0 : " " }
        let words = String(allowed).split(separator: " ").joined(separator: " ")
        let short = String(words.prefix(longestName)).trimmingCharacters(in: .whitespaces)
        return short.contains(where: \.isLetter) ? short : nil
    }

    /// What is spoken right now.
    public static var current: Manner { override ?? process }
    /// For tests.
    @TaskLocal public static var override: Manner?
    /// For the whole program.
    public static var process: Manner {
        get { stored.withLock { $0 } }
        set { stored.withLock { $0 = newValue } }
    }
    private static let stored = Locked(Manner())

    // MARK: Turkish

    /// The texts of the calls say "sen". Word by word, because the rest of these sentences stays as it is.
    /// `isOurs`: a sentence of this program. In others "sorunu" may be "the problem" and not "your question".
    public static func politely(_ text: String, isOurs: Bool = true) -> String {
        // Patterns are no texts.
        guard !text.contains("\\"), text.count < 500 else { return text }
        var out = "", word = "", quotes = 0
        func end() {
            if !word.isEmpty {
                let first = word.first!.isUppercase, key = first ? word.prefix(1).lowercased(with: Language.tr.locale) + word.dropFirst() : word
                let new = quotes > 0 || !isOurs && ambiguous.contains(key) ? key : polite[key] ?? key
                out += first ? new.prefix(1).uppercased(with: Language.tr.locale) + new.dropFirst() : new
                word = ""
            }
        }
        for c in text {
            if c.isLetter || c == "'" { word.append(c) } else {
                end()
                // What somebody said or wrote stays as it is.
                quotes += c == "“" ? 1 : c == "”" ? -1 : 0
                out.append(c)
            }
        }
        end()
        return out
    }

    private static let ambiguous: Set<String> = ["sorunu", "sorunla", "sesin", "sesini", "cevabın", "cevabını", "cevapların", "cevaplarını", "notunu", "söyle", "cevapla", "söylediğini", "istediğini", "yazdığını", "onayın", "mesajın", "notun", "seçimin", "onayla", "yaz"]
    private static let polite = [
        "seçebilirsin": "seçebilirsiniz", "söylediklerini": "söylediklerinizi", "söylediklerinin": "söylediklerinizin", "söylediğini": "söylediğinizi", "söylediğin": "söylediğiniz",
        "reddettin": "reddettiniz", "aranmayacaksın": "aranmayacaksınız", "söyle": "söyleyin", "onaylaman": "onaylamanız", "mac'inde": "Mac'inizde", "cevaplamışsın": "cevaplamışsınız",
        "sana": "size", "seni": "sizi", "senin": "sizin", "sen": "siz", "sorunla": "sorunuzla", "sorunu": "sorunuzu", "cevabın": "cevabınız", "cevabını": "cevabınızı", "cevapların": "cevaplarınız",
        "cevaplarını": "cevaplarınızı", "verebilirsin": "verebilirsiniz", "yazabilirsin": "yazabilirsiniz", "istediğini": "istediğinizi", "cevapla": "cevaplayın", "diyorsun": "diyorsunuz",
        "istersin": "istersiniz", "istersen": "isterseniz", "onayladığından": "onayladığınızdan", "onayladın": "onayladınız", "onaylıyorsun": "onaylıyorsunuz", "onayını": "onayınızı",
        "notunu": "notunuzu", "verdin": "verdiniz", "veriyorsun": "veriyorsunuz", "seçiyorsun": "seçiyorsunuz", "musun": "musunuz", "misin": "misiniz", "sesin": "sesiniz", "sesini": "sesinizi",
        "bakarsın": "bakarsınız", "iznin": "izniniz", "edersin": "edersiniz", "mesajın": "mesajınız", "notun": "notunuz", "seçimin": "seçiminiz", "onayla": "onaylayın", "yaz": "yazın", "yazdığını": "yazdığınızı", "mısın": "mısınız", "müsün": "müsünüz", "beğendin": "beğendiniz", "beğenirsen": "beğenirseniz",
        "bakabilirsin": "bakabilirsiniz", "deneyebilirsin": "deneyebilirsiniz", "görebilirsin": "görebilirsiniz", "gelirsen": "gelirseniz", "dersin": "dersiniz", "onayın": "onayınız",
    ]
}
