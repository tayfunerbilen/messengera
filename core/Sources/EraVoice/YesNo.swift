import EraCore
import Foundation

/// Strict yes or no to a question that the service itself just asked. The whole phrase has to match; one extra word makes it `.other`.
public enum YesNo: Sendable, Equatable {
    case yes, no, other

    /// `about` is the text that was read back. It lets "evet, commit at" pass when the read-back is about a commit.
    public static func match(_ phrase: String, about readBack: String = "") -> YesNo {
        if Lexicon.isEnglish(phrase) { return English.match(phrase, about: readBack) }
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
    public static func isYesLabel(_ label: String) -> Bool {
        let first = Text.words(label).first
        return (first == "evet" || first == "yes" && Language.current == .en) && !Lexicon.hasNegation(label)
    }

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
    private static let turkishOrdinals: [[String]] = [
        ["birinci", "birincisi", "birinciyi", "ilk", "ilki", "ilkini", "1", "bir"],
        ["ikinci", "ikincisi", "ikinciyi", "2", "iki"],
        ["ucuncu", "ucuncusu", "ucuncuyu", "3", "uc"],
        ["dorduncu", "dorduncusu", "dorduncuyu", "4", "dort"],
        ["besinci", "besincisi", "besinciyi", "5", "bes"],
        ["altinci", "altincisi", "altinciyi", "6", "alti"],
    ]
    /// In an English call the Turkish numbers still count; none of them is an English word.
    private static let englishOrdinals: [[String]] = [["first", "1st", "one"], ["second", "2nd", "two"], ["third", "3rd", "three"], ["fourth", "4th", "four"], ["fifth", "5th", "five"], ["sixth", "6th", "six"]]
    private static let allOrdinals = zip(turkishOrdinals, englishOrdinals).map { $0 + $1 }
    private static var ordinals: [[String]] { Language.current == .en ? allOrdinals : turkishOrdinals }
    private static let turkishCardinals: Set<String> = ["bir", "iki", "uc", "dort", "bes", "alti", "1", "2", "3", "4", "5", "6"]
    private static let allCardinals = turkishCardinals.union(["one", "two", "three", "four", "five", "six"])
    private static var cardinals: Set<String> { Language.current == .en ? allCardinals : turkishCardinals }
    private static let englishFillers: Set<String> = [
        "the", "option", "choice", "number", "a", "i", "i'll", "i'd", "take", "pick", "choose", "want", "prefer", "select", "go", "going", "with", "for", "let's", "say", "please", "do", "use", "it's", "that", "that's", "would", "be", "like", "my", "is", "answer", "just", "um", "uh", "claude", "think", "we", "should",
    ]
    private static let turkishFillers: Set<String> = [
        "secenek", "secenegi", "numara", "numarali", "olsun", "olan", "olani", "sec", "seciyorum", "istiyorum", "lutfen", "yap", "yapalim", "diyorum",
    ]

    /// What is left when the words around the answer are gone. The "one" of "the second one" is no number.
    private static func core(_ words: [String]) -> [String] {
        guard Language.current == .en else { return words.filter { !turkishFillers.contains($0) } }
        let rest = words.filter { !englishFillers.contains($0) && !turkishFillers.contains($0) }
        return rest.count > 1 && rest.last == "one" && !["one", "two", "three"].contains(rest[rest.count - 2]) ? rest.dropLast() : rest
    }

    /// Zero-based index, only when nothing else was said.
    static func exact(_ text: String, choices: [Choice]) -> Int? {
        // "Don't take the second": the fillers must not hide it.
        if Lexicon.isEnglish(text), text.contains("?") { return nil }
        let said = Text.words(text)
        let byLabel = choices.indices.filter { Text.words(choices[$0].label) == said }
        if byLabel.count == 1 { return byLabel[0] }
        let core = core(said)
        guard !core.isEmpty else { return nil }
        let trimmedLabel = choices.indices.filter { self.core(Text.words(choices[$0].label)) == core }
        if trimmedLabel.count == 1 { return trimmedLabel[0] }
        if Language.current == .en, core == ["last"], choices.count > 1 { return choices.count - 1 }
        guard core.count == 1, let i = ordinals.firstIndex(where: { $0.contains(core[0]) }) else { return nil }
        if cardinals.contains(core[0]), hasNumbers(choices) {
            let named = choices.indices.filter { Text.words(choices[$0].label).contains { w in cardinals.contains(w) && ordinals[i].contains(w) } }
            return named.count == 1 ? named[0] : nil
        }
        if Language.current == .en, !answersWithAPlace(text, core[0]) { return nil }
        return choices.indices.contains(i) ? i : nil
    }

    /// Not "just a second", "that one", "I want one", "you go first" and a "First," that only begins.
    private static func answersWithAPlace(_ text: String, _ word: String) -> Bool {
        let words = Text.words(text)
        guard let i = words.firstIndex(of: word) else { return false }
        let before = i > 0 ? words[i - 1] : ""
        return switch word {
        case "one": ["", "number", "option", "choice", "um", "uh", "it's", "is", "please", "claude"].contains(before)
        case "first": !["go", "going", "do", "say"].contains(before) && !Text.trimmed(text).hasSuffix(",")
        case "second": !["a", "just"].contains(before)
        default: true
        }
    }

    private static func hasNumbers(_ choices: [Choice]) -> Bool { choices.contains { Text.words($0.label).contains { $0.first?.isNumber == true || cardinals.contains($0) } } }

    /// "Üç" to "3 sütun, 2 sütun, 4 sütun" means a number of columns, but it could be the third option.
    static func isPlaceOrNumber(_ text: String, choices: [Choice]) -> Bool {
        let core = core(Text.words(text))
        guard core.count == 1, cardinals.contains(core[0]), hasNumbers(choices), let place = ordinals.firstIndex(where: { $0.contains(core[0]) }) else { return false }
        return choices.indices.contains(place) && exact(text, choices: choices) != place
    }

    /// Options named by an ordinal word anywhere in the text. "2 numaralı görsel" is about an image, not an option.
    static func ordinalsMentioned(_ text: String) -> Set<Int> {
        let words = Text.words(text)
        var out: Set<Int> = []
        for (i, w) in words.enumerated() {
            guard let n = ordinals.firstIndex(where: { $0.contains(w) }), !["bir", "iki", "uc", "dort", "bes", "alti", "ilk"].contains(w) else { continue }
            if Language.current == .en, !isPlace(words, at: i) { continue }
            if imageFollows(words, after: i) { continue }
            out.insert(n)
        }
        return out
    }

    /// "First, open the page", "give me a second" and "one of them" name no option. "The first", "second option" and "option two" do.
    private static func isPlace(_ words: [String], at i: Int) -> Bool {
        let before = i > 0 ? words[i - 1] : "", after = i + 1 < words.count ? words[i + 1] : ""
        if ["option", "choice", "number"].contains(before) { return true }
        return switch words[i] {
        case "one", "two", "three", "four", "five", "six": false
        case "first": ["the", "that"].contains(before) && !["time", "thing", "place"].contains(after) || ["one", "option", "choice"].contains(after)
        case "second": !["a", "one", "1", "each", "per", "every", "any", "split", "half", "this"].contains(before) && !["time", "thing"].contains(after)
        default: true
        }
    }

    /// Image number the user talks about: "2 numaralı görsel", "ikinci resim", "iki numarada".
    static func imageNumber(_ text: String) -> Int? {
        let words = Text.words(text)
        for (i, w) in words.enumerated() {
            guard let n = ordinals.firstIndex(where: { $0.contains(w) }) else { continue }
            if Language.current == .en {
                // "Image 2", "photo number two".
                if words[..<i].suffix(2).contains(where: isImage), i == 1 || isImage(words[i - 1]) || words[i - 1] == "number" { return n + 1 }
                if w == "one" || w == "second" && !isPlace(words, at: i) { continue }
            }
            if imageFollows(words, after: i) || (i + 1 < words.count && words[i + 1].hasPrefix("numara")) { return n + 1 }
        }
        return nil
    }

    private static func imageFollows(_ words: [String], after i: Int) -> Bool {
        words.dropFirst(i + 1).prefix(2).contains { Text.matches($0, "^(gorsel|resim|resm|foto|ekran)") || isImage($0) }
            || Language.current == .en && i > 0 && words[..<i].suffix(2).contains(where: isImage)
    }
    private static func isImage(_ word: String) -> Bool { Language.current == .en && Text.matches(word, "^(image|photo|picture|pic|screenshot|screen)s?$") }
}
