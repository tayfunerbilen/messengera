import EraCore
import Foundation

/// Strict yes or no to a question that the service itself just asked. The whole phrase has to match; one extra word makes it `.other`.
public enum YesNo: Sendable, Equatable {
    case yes, no, other

    /// `about` is the text that was read back. It lets "evet, commit at" pass when the read-back is about a commit.
    public static func match(_ phrase: String, about readBack: String = "") -> YesNo {
        let words = Text.words(phrase)
        guard !words.isEmpty, words.count <= 8, !phrase.contains("?") else { return .other }
        let text = words.joined(separator: " ")
        // "Evet, gönder" is no plain yes to a deletion.
        let sends = readBack.isEmpty || Text.matches(Text.folded(readBack), "\\b(gonder|ilet|yoll|paylas|at(iyor|ma)|push|yayi)")
        if wholeMatch(text, core: yesCore, extras: (sends ? yesExtras : yesExtras.filter { !$0.hasPrefix("gonder") }) + verbs(in: words, about: readBack)) { return .yes }
        if wholeMatch(text, core: noCore, extras: noExtras + prohibitions(in: words, about: readBack)) { return .no }
        return .other
    }

    /// Fits on a button that approves: it says yes first and forbids nothing after it.
    public static func isYesLabel(_ label: String) -> Bool { Text.words(label).first == "evet" && !Lexicon.hasNegation(label) }

    private static let yesCore = [
        "evet", "onayliyorum", "onayladim", "onay veriyorum", "onay verdim", "onay", "kabul ediyorum", "kabul", "olur", "tamam", "tamamdir",
        "aynen oyle", "aynen", "kesinlikle", "elbette", "tabii ki", "tabii", "tabi ki", "tabi", "dogru", "izin veriyorum", "yes", "okey", "okay", "ok",
    ]
    private static let yesExtras = ["lutfen", "gonder", "gonderebilirsin", "yap", "yapabilirsin", "devam et", "devam", "hadi", "abi", "hocam", "sagol", "tesekkurler", "tesekkur ederim"]
    private static let noCore = ["hayir", "yok", "olmaz", "onaylamiyorum", "istemiyorum", "vazgectim", "vazgec", "iptal et", "iptal", "gerek yok", "yanlis", "dogru degil", "reddediyorum", "izin vermiyorum", "no", "cancel"]
    private static let noExtras = ["sakin", "lutfen", "abi", "hocam", "sagol", "tesekkurler", "tesekkur ederim"]

    /// Bare imperatives whose stem is in the read-back. Prohibitions ("silme") never qualify.
    private static func verbs(in words: [String], about readBack: String) -> [String] {
        let known = Text.words(readBack)
        let imperatives: Set<String> = ["sil", "at", "ac", "al", "calistir", "baslat", "basla", "ilet", "kaydet", "yukle", "kur", "et", "uygula", "guncelle", "kapat"]
        let isAboutDoing = !Lexicon.hasNegation(readBack)
        return words.filter { w in
            guard isAboutDoing else { return false }
            if imperatives.contains(w) { return known.contains { $0.hasPrefix(w == "et" ? "ed" : w) || $0.hasPrefix(w) } }
            return ["commit", "push", "merge", "deploy"].contains(w) && known.contains { $0.hasPrefix(w) }
        }
    }

    /// "Hayır, sakın silme" about a deletion. About anything else it is more than a no.
    private static func prohibitions(in words: [String], about readBack: String) -> [String] {
        guard !Lexicon.hasNegation(readBack) else { return [] }
        let known = Text.words(readBack)
        return words.filter { w in
            guard w.count >= 4, w.hasSuffix("me") || w.hasSuffix("ma"), Lexicon.isNegativeVerb(w) else { return false }
            let stem = String(w.dropLast(2)), soft = stem.hasSuffix("t") ? stem.dropLast() + "d" : stem
            return known.contains { $0.hasPrefix(stem) || $0.hasPrefix(soft) }
        }
    }

    /// `text` is made only of core and extra phrases, with at least one core phrase.
    private static func wholeMatch(_ text: String, core: [String], extras: [String]) -> Bool {
        let any = (core + extras).sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern).joined(separator: "|")
        let need = core.map(NSRegularExpression.escapedPattern).joined(separator: "|")
        return Text.matches(text, "^(?:(?:\(any))(?: |$))+$") && Text.matches(text, "(?:^| )(?:\(need))(?: |$)")
    }
}

/// Finds an option without the model when the answer is nothing but its number or its name.
enum ChoiceMatcher {
    private static let ordinals: [[String]] = [
        ["birinci", "birincisi", "birinciyi", "ilk", "ilki", "ilkini", "1", "bir"],
        ["ikinci", "ikincisi", "ikinciyi", "2", "iki"],
        ["ucuncu", "ucuncusu", "ucuncuyu", "3", "uc"],
        ["dorduncu", "dorduncusu", "dorduncuyu", "4", "dort"],
        ["besinci", "besincisi", "besinciyi", "5", "bes"],
        ["altinci", "altincisi", "altinciyi", "6", "alti"],
    ]
    private static let cardinals: Set<String> = ["bir", "iki", "uc", "dort", "bes", "alti", "1", "2", "3", "4", "5", "6"]
    private static let fillers: Set<String> = [
        "secenek", "secenegi", "numara", "numarali", "olsun", "olan", "olani", "sec", "seciyorum", "istiyorum", "lutfen", "yap", "yapalim", "diyorum",
    ]

    /// Zero-based index, only when nothing else was said.
    static func exact(_ text: String, choices: [Choice]) -> Int? {
        let said = Text.words(text)
        let byLabel = choices.indices.filter { Text.words(choices[$0].label) == said }
        if byLabel.count == 1 { return byLabel[0] }
        let core = said.filter { !fillers.contains($0) }
        guard !core.isEmpty else { return nil }
        let trimmedLabel = choices.indices.filter { Text.words(choices[$0].label).filter { !fillers.contains($0) } == core }
        if trimmedLabel.count == 1 { return trimmedLabel[0] }
        guard core.count == 1, let i = ordinals.firstIndex(where: { $0.contains(core[0]) }) else { return nil }
        if cardinals.contains(core[0]), hasNumbers(choices) {
            let named = choices.indices.filter { Text.words(choices[$0].label).contains { w in cardinals.contains(w) && ordinals[i].contains(w) } }
            return named.count == 1 ? named[0] : nil
        }
        return choices.indices.contains(i) ? i : nil
    }

    private static func hasNumbers(_ choices: [Choice]) -> Bool { choices.contains { Text.words($0.label).contains { $0.first?.isNumber == true || cardinals.contains($0) } } }

    /// "Üç" to "3 sütun, 2 sütun, 4 sütun" means a number of columns, but it could be the third option.
    static func isPlaceOrNumber(_ text: String, choices: [Choice]) -> Bool {
        let core = Text.words(text).filter { !fillers.contains($0) }
        guard core.count == 1, cardinals.contains(core[0]), hasNumbers(choices), let place = ordinals.firstIndex(where: { $0.contains(core[0]) }) else { return false }
        return choices.indices.contains(place) && exact(text, choices: choices) != place
    }

    /// Options named by an ordinal word anywhere in the text. "2 numaralı görsel" is about an image, not an option.
    static func ordinalsMentioned(_ text: String) -> Set<Int> {
        let words = Text.words(text)
        var out: Set<Int> = []
        for (i, w) in words.enumerated() {
            guard let n = ordinals.firstIndex(where: { $0.contains(w) }), !["bir", "iki", "uc", "dort", "bes", "alti", "ilk"].contains(w) else { continue }
            if imageFollows(words, after: i) { continue }
            out.insert(n)
        }
        return out
    }

    /// Image number the user talks about: "2 numaralı görsel", "ikinci resim", "iki numarada".
    static func imageNumber(_ text: String) -> Int? {
        let words = Text.words(text)
        for (i, w) in words.enumerated() {
            guard let n = ordinals.firstIndex(where: { $0.contains(w) }) else { continue }
            if imageFollows(words, after: i) || (i + 1 < words.count && words[i + 1].hasPrefix("numara")) { return n + 1 }
        }
        return nil
    }

    private static func imageFollows(_ words: [String], after i: Int) -> Bool {
        words.dropFirst(i + 1).prefix(2).contains { Text.matches($0, "^(gorsel|resim|resm|foto|ekran)") }
    }
}
