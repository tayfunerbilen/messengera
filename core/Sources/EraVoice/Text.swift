import EraCore
import Foundation

/// Text helpers shared by the matchers. Everything that decides something works on `folded` text.
enum Text {
    /// Lower case with Turkish letters reduced to ASCII, so "SİLME", "silme" and a transcript without dots compare equal.
    static func folded(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count)
        for c in s.lowercased(with: Locale(identifier: "tr_TR")) {
            switch c {
            case "ı": out.append("i")
            case "ş": out.append("s")
            case "ğ": out.append("g")
            case "ç": out.append("c")
            case "ö": out.append("o")
            case "ü", "û": out.append("u")
            case "â": out.append("a")
            case "î": out.append("i")
            case "’", "‘", "`", "´": out.append("'")
            case "“", "”": out.append("\"")
            default: out.append(c)
            }
        }
        // Combining marks (a decomposed "ü") would otherwise survive.
        return out.folding(options: .diacriticInsensitive, locale: nil)
    }

    /// Folded words; an apostrophe suffix stays with its word: "main'e".
    static func words(_ s: String) -> [String] {
        folded(s).split { !($0.isLetter || $0.isNumber || $0 == "'") }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'")) }.filter { !$0.isEmpty }
    }

    /// Compiled once: a request is checked against a hundred patterns.
    private static let compiled = Compiled()
    private final class Compiled: @unchecked Sendable {
        private let cache = NSCache<NSString, NSRegularExpression>()
        subscript(_ pattern: String) -> NSRegularExpression? {
            if let r = cache.object(forKey: pattern as NSString) { return r }
            let r = try? NSRegularExpression(pattern: pattern)
            if let r { cache.setObject(r, forKey: pattern as NSString) }
            return r
        }
    }

    static func matches(_ s: String, _ pattern: String) -> Bool {
        let r = compiled[pattern]
        // A broken pattern never matches, which here could mean "harmless". Tests must catch it.
        assert(r != nil, "bad pattern: \(pattern)")
        return r?.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    static func replace(_ s: String, _ pattern: String, _ with: String) -> String {
        s.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
    }

    static func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Splits after . ! ? … when a space follows, so "v2.1" and "index.html" stay whole.
    static func sentences(_ s: String) -> [String] {
        var out: [String] = [], current = ""
        let chars = Array(s)
        for (i, c) in chars.enumerated() {
            if c == "\n" { out.append(current); current = ""; continue }
            current.append(c)
            let next = i + 1 < chars.count ? chars[i + 1] : " "
            // "1. madde" is not the end of a sentence.
            func isNumbering() -> Bool { c == "." && Text.matches(trimmed(current), "^\\d{1,2}\\.$") }
            // "Send it to Mr. Smith?" is one question.
            func isShort() -> Bool { c == "." && Language.current == .en && Text.matches(current.suffix(6).lowercased(), "(^|[\\s(])(mr|mrs|ms|dr|vs|e\\.g|i\\.e)\\.$") }
            if ".!?…".contains(c), next.isWhitespace, !isNumbering(), !isShort() { out.append(current); current = "" }
        }
        out.append(current)
        return out.map(trimmed).filter { !$0.isEmpty }
    }

    /// Removes what a voice cannot read: code blocks, markdown marks, long links.
    static func speakable(_ s: String, limit: Int = 600) -> String {
        var t = replace(s, "(?s)```.*?(```|$)", " ")
        t = replace(t, "!?\\[([^\\]]*)\\]\\([^)]*\\)", "$1")
        t = replace(t, "https?://(www\\.)?([^/\\s)]+)[^\\s)]*", "$2")
        t = replace(t, "(?m)^\\s*(#{1,6}|>|[-*•])\\s+", "")
        t = replace(t, "\\*\\*|__|`", "")
        t = replace(t, "(?m)([^.!?…:,;\\s])\\s*\\n+", "$1. ")
        t = trimmed(replace(t, "\\s+", " "))
        guard t.count > limit else { return t }
        // Whole sentences only; the rest is on the screen.
        var kept = ""
        for sentence in sentences(t) {
            if kept.count + sentence.count > limit { break }
            kept += (kept.isEmpty ? "" : " ") + sentence
        }
        return kept.isEmpty ? String(t.prefix(limit)) + "…" : kept
    }

    static func asSentence(_ s: String) -> String {
        let t = trimmed(s)
        guard let first = t.first, let last = t.last else { return "" }
        let head = String(first).uppercased(with: Language.current.locale) + t.dropFirst()
        return ".!?…".contains(last) ? head : head + "."
    }

    // MARK: Two languages

    private static let englishWords: Set<String> = [
        "the", "a", "and", "or", "to", "of", "it", "it's", "its", "is", "are", "was", "were", "be", "been", "will", "i", "i'll", "i'm", "i've", "i'd", "you", "you're", "your", "my", "we", "we're", "they", "them", "this", "that", "that's",
        "these", "those", "there", "here", "not", "no", "nope", "don't", "dont", "doesn't", "didn't", "won't", "can't", "yes", "yeah", "yep", "should", "shall", "would", "could", "do", "does", "did", "have", "has", "had", "for", "with", "from", "in",
        "by", "if", "when", "what", "which", "who", "how", "why", "please", "go", "ahead", "but", "so", "just", "now", "then", "up", "out", "let's", "want", "need", "like", "new", "old", "first", "after", "before", "delete", "deleting", "remove",
        "send", "make", "add", "change", "update", "check", "show", "hold", "wait", "never", "good", "great", "thanks", "thank", "sounds", "looks", "fine", "ready", "some", "his", "our", "their", "all", "ship", "right", "sorry",
    ]
    private static let turkishWords: Set<String> = [
        "evet", "hayir", "tamam", "ve", "bir", "bu", "su", "sunu", "bunu", "onu", "icin", "ama", "degil", "yok", "mi", "mu", "musun", "misin", "de", "da", "ile", "cok", "daha", "sonra", "olur", "olmaz", "olsun", "sil", "silme", "gonder", "gonderme",
        "yap", "yapma", "et", "etme", "kaldir", "temizle", "yayinla", "dur", "bekle", "vazgec", "iptal", "lutfen", "sakin", "hepsi", "hepsini", "simdi", "eski", "yeni", "nasil", "neden", "kac", "bana", "sana", "istiyorum", "hadi", "peki", "onay",
        "izin", "abi", "hocam", "sey", "kapat", "ekle", "devam", "aynen", "tabii", "kabul", "neresi", "hangi", "calistir", "commitle", "yukle", "kesinlikle", "elbette", "dogru", "vazgectim", "yanlis", "birak", "tabi",
    ]

    /// What a text is written in. Nil when it holds too little to tell, such as "Commit." The session, the chat and the call may each use another language.
    static func language(of s: String) -> Language? {
        var en = 0, tr = 0
        // Enough for any answer, and a long report shows it early.
        for raw in s.prefix(4000).split(whereSeparator: \.isWhitespace).prefix(300) {
            guard let w = words(String(raw)).first else { continue }
            if raw.contains(where: { "ığşİĞŞ".contains($0) }) || turkishWords.contains(w) && !englishWords.contains(w)
                || matches(w, "^\\w{2,40}([iu]yor(um|sun|uz|lar)?|[ae]y[iu]m|[ae]l[iu]m|[ae]c[ae]g[iu]m|[ae]c[ae]k|m[ae]y[iu]n|m[ae]s[iu]n|l[ae]r[iu])$") { tr += 1 } else if englishWords.contains(w) { en += 1 }
        }
        return en == tr ? nil : en > tr ? .en : .tr
    }

    static func withoutFinalMark(_ s: String) -> String {
        trimmed(s).trimmingCharacters(in: CharacterSet(charactersIn: ".!?… "))
    }
}

/// Words that keep a sentence from being a plain yes. What is said in English goes to `English`, by the same names.
enum Lexicon {
    /// In an English call Turkish words still mean what they mean: "Evet, silme" must not lose its "no".
    static func isEnglish(_ s: String) -> Bool { Language.current == .en && Text.language(of: s) != .tr }

    /// Cheap and generous: a wrong "yes" only makes somebody look for nothing.
    static func seemsToAsk(_ s: String) -> Bool {
        let t = Text.folded(s)
        return t.contains("?") || Text.matches(t, isEnglish(s) ? "\\b(what|which|why|how|where|when|who|check|look|see if|find|tell me|show|is there|are there)\\b"
            : "\\b(m[iu](yiz|yuz|sin|sun|yim|yum|ydi|ydu)?|ne|neler|neden|niye|nicin|nasil|nerede|nereye|nereden|hangi\\w*|kac\\w*|kim\\w*|bak\\w*|kontrol|incele\\w*|durum\\w*|goster\\w*|anlat\\w*|soyle\\w*|bul\\w*)\\b")
    }

    /// Turkish puts what is asked before the verb: "Mesajlar orada ne kadar süre" already says what the question is, a second before its end.
    static func asksAlready(_ s: String) -> Bool {
        guard Language.current == .tr, let last = Text.sentences(s).last, case let words = Text.words(Text.folded(last)), words.count >= 4 else { return false }
        guard let i = words.lastIndex(where: { isAsking($0) }) else { return false }
        // "ne", "hangi" and "kaç" need the word that follows.
        return i < words.count - 1 || Text.matches(words[i], "^(m[iu]\\w*|nasil|neden|nerede|nereden|nereye|kim\\w*)$")
    }
    private static func isAsking(_ word: String) -> Bool {
        Text.matches(word, "^(m[iu](yiz|yuz|sin|sun|yim|yum|ydi|ydu)?|ne|neler|neden|niye|nicin|nasil|nere(de|ye|den|si)|hangi\\w*|kac\\w*|kim(in|e|i|ler)?)$")
    }

    /// The words that somebody began to work on, and what has become of them. True: the end added nothing that changes the question.
    static func completes(_ whole: String, _ beginning: String) -> Bool {
        // The last word may have been cut off.
        let begun = Array(Text.words(Text.folded(beginning)).dropLast()), all = Text.words(Text.folded(whole))
        guard begun.count >= 3 else { return false }
        var at = 0, same = 0
        for w in begun {
            guard let i = all[at...].firstIndex(of: w), i - at <= 2 else { continue }
            (at, same) = (i + 1, same + 1)
        }
        let rest = all[at...]
        return same * 5 >= begun.count * 4 && rest.count <= 4 && !rest.dropFirst().contains {
            isAsking($0) && !$0.hasPrefix("m") || Text.matches($0, "^(ve|ama|yoksa|veya|ya|bir|bide|degil|yok|hic|once|sonra|\\w*(m[iu]yor|maz|mez|mad[iu]|med[iu]|mam[iu]s|mem[iu]s)\\w*)$")
        }
    }

    /// A question and nothing else: no order in the form of one ("Could you make it blue?"), no decision, nothing beside it.
    static func onlyAsks(_ s: String) -> Bool {
        let t = Text.folded(s), isEnglish = isEnglish(s)
        guard Text.words(s).count >= 3 else { return false }
        // Whatever stands beside the question may be work. When in doubt somebody reads it, which costs a second and loses nothing.
        let begin = isEnglish ? "^((and|so|okay|well|hey|wait|also) )*(what|which|why|how|where|when|who|is|are|does|do|did|has|have)\\b" : "\\b(anlat|soyle|ozetle|hatirlat)\\w*"
        let isAlone = t.split(whereSeparator: { ",;:.!?…".contains($0) }).map { Text.words(String($0)).joined(separator: " ") }.allSatisfy { part in
            part.isEmpty || Text.matches(part, begin) || !isEnglish && Text.words(part).contains(where: isAsking)
                || Text.matches(part, "^(peki|sey|ya|yani|simdi|bu arada|su an|acaba|pardon|bir sey soracagim|(sunu |bir seyi )?merak ettim|so|okay|well|hey|by the way|right now|one question)$")
        }
        guard isAlone else { return false }
        if isEnglish {
            return Text.matches(t, "\\b(what|which|why|how|where|when|who|is|are|does|do|did|has|have)\\b") && t.contains("?")
                && !Text.matches(t, "\\b(can|could|would|will|should|shall|let's|please|want|need|yes|no|okay|approve|go ahead|don't|and)\\b")
        }
        guard Text.words(t).contains(where: { isAsking($0) }) || Text.matches(t, "\\b(anlat|soyle|ozetle|hatirlat)\\w*") else { return false }
        let asksForWork = Text.matches(t, "\\b(?!(anlat|soyle|ozetle|hatirlat|bak)\\w*)\\w+[aeiu]r m[iu]s[iu]n|\\b\\w+[ae]l[iu]m\\b|\\b\\w+s[ae][kn]\\b")
        let orders = Completeness.orders.subtracting(["anlat", "soyle", "bak"])
        guard !Text.words(t).contains(where: { orders.contains($0) || Text.matches($0, "'l[ae]$") }) else { return false }
        return !asksForWork && !Text.matches(t, "\\b(evet|hayir|tamam|olur|devam|kabul|aynen|onay\\w*|olsun|lutfen|istiyor\\w*|isterim|lazim|gerek\\w*|bir de|bide|ayrica|sonra|yoksa)\\b") && !WordRisk.isRiskyInstruction(s)
    }

    private static let negative: Set<String> = [
        "hayir", "sakin", "degil", "yok", "olmaz", "istemiyorum", "istemem", "vazgec", "vazgectim", "iptal",
        "dur", "durdur", "bekle", "no", "not", "don't", "dont", "stop", "cancel", "asla", "reddet", "reddediyorum",
        "never", "nope", "nah", "wait",
    ]
    private static let conditional: Set<String> = [
        "ama", "fakat", "ancak", "lakin", "yalniz", "once", "oncesinde", "sonra", "yerine", "eger", "sartiyla", "kosuluyla",
        "haric", "disinda", "ayrica", "sadece", "but", "first", "instead", "unless", "if", "except", "only", "then",
    ]
    /// "geçerse", "alırsan", "bittiyse", "çalışıyorsa". Not "istersen", which is only polite.
    private static let ifVerb = "^(?!(ister|diler)sen)(\\w{2,}([aeiu]r|m[ae]z|yor|c[ae]k|[dt][iu]y)|var|yok)s[ae](m|n|k|n[iu]z|l[ae]r)?$"
    /// Nouns and particles that only look like a negated imperative.
    private static let notImperatives: Set<String> = [
        "deme", "neme", "tasima", "firma", "tema", "sema", "sistema", "drama", "krema", "problema", "karma", "islemeye",
        "tamam", "deneme", "uygulama", "gelistirme", "guncelleme", "derleme", "odeme", "duzenleme", "arama", "cekme",
    ]

    /// "silme", "göndermeyin", "yapmasın", "etmiyorum", "onaylamadım".
    static func isNegativeVerb(_ word: String) -> Bool {
        // "silmeme izin veriyorsun": a noun, not a prohibition.
        if notImperatives.contains(word) || word.hasSuffix("mama") || word.hasSuffix("meme") { return false }
        return Text.matches(word, "^[\\w']{2,}(ma|me)$")
            || Text.matches(word, "^\\w{2,}(mayin|meyin|mayiniz|meyiniz|masin|mesin|mayalim|meyelim|mayacak\\w*|meyecek\\w*|madan|meden)$")
            || Text.matches(word, "^\\w{2,}(miyor|muyor)(um|sun|uz|sunuz|lar)?$")
            || Text.matches(word, "^\\w{2,}(madim|medim|madin|medin|mamis|memis|mam|mem|maz|mez)$")
    }

    /// "Sorun yok" and "bekletmeyelim" say yes, although "yok" and "-meyelim" alone say no.
    private static func withoutIdioms(_ s: String) -> [String] {
        Text.words(Text.replace(Text.words(s).joined(separator: " "), "\\b(sorun|problem|sikinti|mahsur\\w*|sakinca\\w*) (yok(tur)?|degil)\\b|\\bfark etmez\\b|\\byok (bir |bi )?(sorun|problem|sikinti)\\b|\\b(niye|neden|nicin) olmasin\\b|\\b(bekletme(yelim|yin)?|beklemeyelim|uzatmayalim|(vakit|zaman) kaybetmeyelim)\\b", " "))
    }

    /// Also without words that only look like a condition or a prohibition: "az önce sorduğun", "silme işlemini onaylıyorum".
    private static func cleaned(_ s: String) -> [String] {
        // Before the punctuation goes: "Silme, işlemi durdur" stays a prohibition.
        let named = Text.replace(Text.folded(s), "\\b\\w{2,}m[ea] (?=(islem|isi\\b|isin|onayi|asama|adim|akis))", " ")
        // Impatience, not a prohibition: "Onayladım ya, bir daha sorma", "Merak etme, eminim", "Onaylıyorum, başka bir şey yok".
        let calm = Text.replace(withoutIdioms(named).joined(separator: " "),
                                "\\b(merak etme(yin)?|(bana )?sorma(yin)?|(hic )?(durma|bekleme(den)?|dusunmeden)|neyi anlamadin|baska (bir |bi )?(sey|soru\\w*|istegim|diyecegim) yok)\\b", " ")
        return Text.words(Text.replace(calm, "\\b(az|biraz) once\\b|\\bdaha once(?= (\\w+ )?\\w+[dt][iu]g\\w*)", " "))
    }

    static func hasNegation(_ s: String) -> Bool {
        if isEnglish(s) { return English.hasNegation(s) }
        return cleaned(s).contains { negative.contains($0) || isNegativeVerb($0) }
    }

    /// Something is forbidden, as opposed to a plain "no": "production'a değil", "sakın", "silme".
    static func hasProhibition(_ s: String) -> Bool {
        if isEnglish(s) { return English.hasProhibition(s) }
        return cleaned(s).contains {
            // "göndermeden önce" only sets an order.
            ["sakin", "degil", "asla", "not", "don't"].contains($0) || isNegativeVerb($0) && !$0.hasSuffix("madan") && !$0.hasSuffix("meden")
        }
    }

    static func hasCondition(_ s: String) -> Bool {
        if isEnglish(s) { return English.hasCondition(s) }
        let words = cleaned(s)
        return words.contains { conditional.contains($0) || Text.matches($0, ifVerb) }
            || Text.matches(" " + words.joined(separator: " ") + " ", " bir de | yalnizca ")
    }

    /// "Evet, gönder ama önce…" changes what was asked; "evet, gönder, bir de…" only adds to it.
    static func changesTheAction(_ s: String) -> Bool {
        if isEnglish(s) { return English.changesTheAction(s) }
        let additions: Set<String> = ["ayrica", "sonra", "then"]
        let words = cleaned(s)
        return hasNegation(s) || words.contains { !additions.contains($0) && conditional.contains($0) || Text.matches($0, ifVerb) }
            || words.contains("yalnizca")
    }

    /// A part is left as it is, or everything waits: "yayınlama beklesin", "evet, yarın sil". Not when that was the question.
    static func postpones(_ s: String, _ asked: String) -> Bool {
        if isEnglish(s) { return English.postpones(s, asked) }
        let known = Text.words(asked)
        return Text.words(s).contains { w in
            Text.matches(w, "^(kalsin|dursun|beklesin|kalabilir|durabilir|bekleyebilir|yarin|haftaya|birazdan|aksama|geceye|sabaha|sonraya)$") && !known.contains { $0.hasPrefix(w.prefix(3)) }
        }
    }

    /// "Hayır, …", "Yok, …", "eskisi kalsın": a correction, not one more wish.
    static func takesBack(_ s: String) -> Bool {
        if isEnglish(s) { return English.takesBack(s) }
        return ["hayir", "yok", "yanlis", "dur", "vazgec", "vazgectim"].contains(Text.words(s).first) || postpones(s, "")
    }

    /// "İkisini de", "hepsini onaylıyorum". The answer is read back, so it may be generous.
    static func meansAll(_ s: String) -> Bool {
        if isEnglish(s) { return English.meansAll(s) }
        return !s.contains("?") && Text.matches(Text.words(s).joined(separator: " "), "\\b(ikisi(ni|ne)?|hepsi(ni|ne)?|tumu(nu|ne)?|tamami(ni|na)|her (ikisi(ni|ne)?|sey(i|e))|(onu|digerini|oburunu|gerisini|kalanini) da|digerini de)\\b")
            && !hasProhibition(s)
    }

    /// "İzleyip haber vereceğim", "Bakıp dönerim": the next word is theirs. Not "Ali'ye ben haber veririm" and not "kahve yapıp dönerim".
    static func promises(_ s: String) -> Bool {
        if isEnglish(s) { return English.promises(s) }
        guard !s.contains("?") else { return false }
        return Text.sentences(s).contains { sentence in
            let words = Text.words(sentence), ending = "(ecegim|acagim|yecegim|yacagim|irim|erim|arim|rim|eyim|ayim|yeyim|yayim)"
            return words.indices.contains { i in
                let isNews = i > 0 && Text.matches(words[i - 1], "^(haber|cevap|donus|bilgi)$") && Text.matches(words[i], "^(ver|yap)\(ending)$")
                guard isNews || Text.matches(words[i], "^(don|yaz|soyle|ilet|bildir)\(ending)$") else { return false }
                let before = words[..<(isNews ? i - 1 : i)].filter { $0 != "ben" }
                let toYou = before.contains { ["sana", "size"].contains($0) }
                let looks = before.contains { Text.matches($0, "^(izley|bak|deney|test|kontrol|incele(y)?|oku(y)?|dusun|gor|dinley|goz)([iu]p|[iu]nc[ea])?$") }
                // Somebody else gets the news.
                if !toYou, let last = before.last, Text.matches(last, "[ea]$"), !Text.matches(last, "^(sonra|daha|hemen|simdi|ayrica|yarina|aksama|haftaya|\\w+[iu]nc[ea])$") { return false }
                return toYou || looks || isNews && before.allSatisfy { Text.matches($0, "^(tamam\\w*|peki|olur|evet|sonra|daha|simdi|birazdan|hemen|yarin|aksam|bugun|ok|o|zaman)$") }
            }
        }
    }

    /// "Sonra bakarım", "Şimdi deneyeceğim": together with a wish to end the call the same promise.
    static func willLook(_ s: String) -> Bool {
        if isEnglish(s) { return English.willLook(s) }
        return !s.contains("?") && Text.words(s).contains { Text.matches($0, "^(izle|bak|dene|incele|oku|dinle|dusun)(y?[ea]cagim|y?[ea]cegim|r[iu]m|[ae]r[iu]m|y?[ea]y[iu]m)$") }
    }

    /// Written in the chat: nothing in it is work for Claude.
    static func isOnlyPromise(_ s: String) -> Bool {
        if isEnglish(s) { return English.isOnlyPromise(s) }
        let rest = Text.replace(s.trimmingCharacters(in: .whitespacesAndNewlines), "(?i)^(tamamdır|tamam|peki|olur|evet|ok)\\b[,.!]?\\s*", "")
        return Text.words(rest).count <= 6 && !rest.contains(",") && Text.sentences(rest).count == 1 && promises(rest)
    }

    /// "Bir saniye, okuyorum": they stay on the line and want quiet.
    static func asksToWait(_ s: String) -> Bool {
        if isEnglish(s) { return English.asksToWait(s) }
        let words = Text.words(s)
        return !s.contains("?") && words.count <= 7 && Text.matches(words.joined(separator: " "), "\\b((bir|iki|bi|1|2) (saniye|sn|dakika|dk)|bekle|dur|okuyorum|bakiyorum|dusunuyorum|inceliyorum|izliyorum)\\b")
    }

    /// Whisper's near miss of the one word that matters here: "Olaylıyorum". One wrong letter at its beginning, none missing or added, so that no "-ma-" can hide in it.
    static func isAlmostYes(_ word: String) -> Bool {
        let yes = Array("onayliyorum"), said = Array(word)
        guard said.count == yes.count, said != yes, said.suffix(7) == yes.suffix(7) else { return false }
        return zip(said, yes).filter { $0 != $1 }.count == 1
    }

    /// "Evet", "Var", "Evet, bir şey daha var": more is coming.
    static func announcesMore(_ s: String) -> Bool {
        if isEnglish(s) { return English.announcesMore(s) }
        let words = Text.words(s)
        return !s.contains("?") && (words.contains("evet") || words.contains("var")) && words.allSatisfy(["evet", "var", "bir", "bi", "sey", "daha", "abi", "hocam"].contains)
    }

    /// "Ne dedin?", "Pardon, duyamadım", "Bir daha söyler misin?"
    static func missedIt(_ s: String) -> Bool {
        if isEnglish(s) { return English.missedIt(s) }
        return Text.matches(Text.words(s).joined(separator: " "), "^(pardon |efendim |ne )*(efendim|ne dedin|duyamadim|duymadim|dinleyemedim|kacirdim|(tekrar|bir daha|yeniden) (soyle|soyler misin|et|eder misin|oku|okur musun))$")
    }

    /// "Kullanıcı sesin net geldiğini söyledi": a report about the user where their own message belongs.
    static func reportsAboutTheUser(_ s: String) -> Bool {
        if isEnglish(s) { return English.reportsAboutTheUser(s) }
        return Text.sentences(s).contains { Text.matches(Text.folded($0), "\\bkullanici(nin)?\\b.*\\b(soyl[ue]\\w*|sord\\w*|soruy\\w*|sorusu\\w*|ist(edi|iyor)\\w*|belirt\\w*|bekliyor\\w*|diyor|dedi)\\b") }
    }

    static func endsWithMore(_ s: String) -> Bool {
        if isEnglish(s) { return English.endsWithMore(s) }
        return Text.matches(Text.words(s).joined(separator: " "), "\\b(sey|konu|is|soru|istegim|diyecegim) daha (var|soyleyecegim|diyecegim|isteyecegim)$")
    }

    private static let affirmative = "^(evet|olur|tamam\\w*|onay\\w*|kabul|aynen|tabii|tabi|elbette|kesinlikle|peki|uygun\\w*|dogru|ok|okey|okay|yes|yep|sure|"
        + "guzel\\w*|harika\\w*|super\\w*|mukemmel\\w*|iyi\\w*|sahane|begen\\w*|hos\\w*|devam|gonder\\w*|yap|basla\\w*|gecebilirsin|edebilirsin|yapabilirsin)$"

    /// The transcript contains at least one word that can carry consent.
    static func hasAffirmation(_ s: String) -> Bool {
        if isEnglish(s) { return English.hasAffirmation(s) }
        return Text.words(s).contains { Text.matches($0, affirmative) } || withoutIdioms(s) != Text.words(s)
    }

    /// Right after a read-back people also say yes with its own verb: "Sil gitsin", "Silebilirsin", "Hallet".
    static func confirms(_ s: String, _ readBack: String) -> Bool {
        if isEnglish(s) { return English.confirms(s, readBack) }
        let known = Text.words(readBack)
        // "Olsun" alone is a yes, "mavi olsun" is a wish.
        return hasAffirmation(s) || Text.words(s).contains(where: isAlmostYes) || Text.words(s).first == "olsun" || Text.words(s).contains { word in
            if Text.matches(word, "^(eminim|hallet|halledebilirsin|gitsin)$") { return true }
            // başla → başlıyorum, et → ediyorum
            let verb = Text.replace(word, "y?[ae]bilirsin(iz)?$", "")
            let stem = ["et": "ed", "git": "gid"][verb] ?? (verb.count > 3 ? Text.replace(verb, "[aeiu]$", "") : verb)
            return stem.count > 1 && known.contains { $0 == word || Text.matches($0, "^\(NSRegularExpression.escapedPattern(for: stem))\\w?(yor\\w*|m[ae]m[ae]|m[ae]k|[iu]p)$") }
        }
    }

    /// English only: its yes stands apart from the verb, so more can hide behind it. See `English`.
    static func givesNoLeave(_ s: String, _ asked: String, isGrave: Bool) -> Bool { isEnglish(s) && English.givesNoLeave(s, asked, isGrave: isGrave) }
    static func withoutReasons(_ s: String, _ asked: String) -> String { isEnglish(s) ? English.withoutReasons(s, asked) : s }
    static func fromTheYesOn(_ s: String) -> String { isEnglish(s) ? English.fromTheYesOn(s) : s }

    /// "Evet, sadece onu sil" takes nothing away when only one thing was read out.
    static func withoutOnlyThat(_ s: String, _ readBack: String) -> String {
        if isEnglish(s) { return English.withoutOnlyThat(s, readBack) }
        let hasMore = Text.sentences(readBack).count > 1 || Text.matches(Text.folded(readBack), ",|\\bve\\b")
        return hasMore ? s : Text.replace(Text.words(s).joined(separator: " "), "\\b(sadece|yalnizca|yalniz) (onu|bunu|sunu|o|bu)\\b", "")
    }

    private static let goodbye: Set<String> = [
        "yok", "hayir", "bu", "kadar", "bukadar", "simdilik", "sag", "ol", "sagol", "sagolasin", "tesekkur", "tesekkurler", "ederim", "eyvallah", "gorusuruz", "gorusmek", "uzere", "hosca", "kal", "hoscakal",
        "tamam", "tamamdir", "peki", "ok", "okey", "super", "guzel", "harika", "iyi", "anladim", "oldu", "kapat", "kapatiyorum", "kapatabilirsin", "kapatalim", "kolay", "gelsin", "calismalar", "gunler", "aksamlar", "geceler",
        "baska", "bir", "sey", "hadi", "o", "zaman", "cok", "abi", "hocam", "bay", "bye", "ben", "simdi", "gerek",
    ]
    /// Nothing but thanks and a farewell.
    /// The end of a long talk says that this was all: "Bu kadar.", "Şimdilik bunları yap.", "Kapatıyorum."
    static func closes(_ s: String) -> Bool {
        if isEnglish(s) { return English.closes(s) }
        // "Şimdi…" is a breath.
        guard let last = Text.sentences(s).last, !Text.matches(last, "(\\.\\.|…|,)$") else { return false }
        let words = Text.words(last), end = words.joined(separator: " ")
        // "O pencereyi de kapatalım" is an order. Behind the phrase nothing may follow but more of the kind: "bu kadar geniş olmasın" goes on.
        let polite = "( (simdilik|benden|bu|kadar|iste|hadi|tamam|mi|sag|ol|sagol|tesekkurler|tesekkur|ederim|ederiz|kolay|gelsin|gorusuruz|gorusmek|uzere|iyi|gunler|calismalar|aksamlar|geceler|hosca|kal|hoscakal))*$"
        return Text.matches(end, "\\b(bu kadar|bukadar|hepsi bu|bunlar bu kadar|baska bir sey yok|gorusuruz|gorusmek uzere|hosca kal|hoscakal|kolay gelsin|sag ol|sagol|tesekkurler|tesekkur ederim|soyleyeceklerim bunlar|diyeceklerim bunlar)" + polite)
            || words.count <= 4 && Text.matches(end, "\\b(kapatiyorum|kapatabilirsin|kapatalim)" + polite)
            || isGoodbye(last) && Text.matches(end, "\\b(kapat\\w*|tesekkur\\w*|sag ol|sagol\\w*|eyvallah|gorus\\w*|hosca|hoscakal|kolay|gunler|aksamlar|geceler|bay|bye)\\b")
    }
    static func isGoodbye(_ s: String) -> Bool {
        if isEnglish(s) { return English.isGoodbye(s) }
        let words = Text.words(s)
        return !words.isEmpty && words.allSatisfy(goodbye.contains)
    }
}
