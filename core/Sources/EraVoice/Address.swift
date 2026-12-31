import EraCore
import Foundation

extension EraRequest {
    /// The session writes to somebody it calls "sen". What is decided about stays word for word.
    var polite: EraRequest {
        guard Language.current == .tr, kind != .permission, kind != .plan else { return self }
        var r = self
        (r.summary, r.prompt) = (Manner.politely(summary, isOurs: false), Manner.politely(prompt, isOurs: false))
        return r
    }
}

/// What the manner of the user changes in a call.
extension Manner {
    /// The first words when the user calls. They hear at once who is there, so nobody says hello first.
    public static var pickUp: String {
        let m = current
        return switch (m.style, m.name) {
        case (.formal, let n?): tx("Yes, \(n). How can I help?", tr: "Buyurun \(n), sizi dinliyorum.")
        case (.formal, nil): tx("How can I help?", tr: "Buyurun, sizi dinliyorum.")
        case (.brief, _): tx("Go ahead.", tr: "Dinliyorum.")
        case (.chatty, let n?): tx("Hey \(n), what's going on?", tr: "Efendim \(n), anlat bakalım.")
        case (.chatty, nil): tx("Hey, what's going on?", tr: "Efendim, anlat bakalım.")
        case (.warm, let n?): tx("Hey \(n), what's up?", tr: "Efendim \(n)?")
        case (.warm, nil): tx("Hey, what's up?", tr: "Efendim, seni dinliyorum.")
        }
    }

    /// Only a formal call ends with a word of its own; everybody else has heard what they called for.
    public static var farewell: String {
        guard current.style == .formal else { return "" }
        return current.name.map { tx(" Have a good day, \($0).", tr: " İyi günler \($0).") } ?? tx(" Have a good day.", tr: " İyi günler.")
    }

    /// "Yeni logo hazır." becomes "Tayfun, yeni logo hazır." `names`: words that keep their capital.
    static func address(_ text: String, names: String) -> String {
        guard let name = current.name, current.style != .brief, let first = text.first, !text.localizedStandardContains(name.split(separator: " ")[0]) else { return text }
        let words = text.split(separator: " "), word = words[0]
        let isName = !first.isUppercase || word.dropFirst().contains { $0.isUppercase || $0.isNumber || "'’.".contains($0) } && !word.hasSuffix(".")
            || words.count > 1 && words[1].first?.isUppercase == true || word.hasPrefix("I")
            || Text.words(names).contains(where: { Text.words(String(word)).first == $0 }) || text.dropFirst().contains(" \(word) ")
        return "\(name), " + (isName ? text : String(first).lowercased(with: Language.current.locale) + text.dropFirst())
    }

    /// For the models that word an answer.
    static var rules: String {
        let m = current, isTurkish = Language.current == .tr
        let style = switch m.style {
        case .warm: "Like a good friend who knows the work: warm and relaxed, but to the point."
        case .chatty: "Chatty: lively and curious, like a friend who enjoys the talk. One more sentence than needed is fine, such as a thought of your own about it, and now and then you ask back. Facts stay exact."
        case .brief: "As short as possible: the bare answer, no small talk, no filler, no repetition of what they said."
        case .formal: isTurkish ? "Formal and polite: address the user with \"siz\" and never with \"sen\", whatever stands elsewhere in these rules or in their own words." : "Formal and polite, like an assistant to a client: full sentences, no slang, few contractions."
        }
        let name = m.name.map { "\nThe user is called \"\($0)\". Use it as people do in a talk: rarely, where it comes naturally, never in two answers in a row and never changed or shortened." } ?? ""
        return "\n\nHOW THE USER WANTS TO BE SPOKEN TO (this decides the tone of what is spoken, nothing else)\n\(style)\(name)\nNever greet and never say goodbye: you are in the middle of a call. Do not begin every answer the same way."
    }
}
