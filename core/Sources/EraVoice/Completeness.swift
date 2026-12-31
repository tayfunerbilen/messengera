import EraCore

/// Do words sound finished? Decides how long the phone waits after the last sound, so a wrong "yes" cuts somebody off and a wrong "no" costs half a second.
/// Turkish helps (English has its own rules in `English`): a sentence ends with its verb, and what still needs one carries a case ending or joins something on.
enum Completeness {
    /// Nil when nobody can say.
    static func of(_ text: String, choices: [Choice] = []) -> Bool? {
        if Lexicon.isEnglish(text) { return English.isComplete(text, choices: choices) }
        let words = Text.words(text)
        guard let last = words.last else { return nil }
        // Whisper writes three dots, a comma or a dash when the voice stays up.
        if Text.matches(Text.trimmed(text), "(\\.\\.\\.|…|,|-|–|:|;)$") { return false }
        // "Bir" may name the first option, but also begin "bir dakika".
        let isOpen = words.count == 1 && goesOn.contains(last) && !choices.contains { Text.words($0.label) == words }
        if words.count <= 8, !isOpen, YesNo.match(text) != .other || ChoiceMatcher.exact(text, choices: choices) != nil { return true }
        if goesOn.contains(last) || Text.matches(words.suffix(2).joined(separator: " "), "\\b(bir de|ya da|ne de|o zaman|bir sey|az once|daha sonra|ondan sonra|bunun icin|su an)$") { return false }
        if ends.contains(last) || orders.contains(last) || Lexicon.isGoodbye(text) || Lexicon.isNegativeVerb(last) || Text.matches(last, finite) { return true }
        if Text.trimmed(text).hasSuffix("?") { return true }
        return Text.matches(last, joining) ? false : nil
    }

    /// Whoever tells something in several sentences pauses behind finished ones. Only a question, an order or a closing word asks for an answer.
    static func handsOver(_ text: String) -> Bool {
        if Lexicon.isEnglish(text) { return English.handsOver(text) }
        guard Text.words(text).count >= 14, let sentence = Text.sentences(text).last, let last = Text.words(sentence).last else { return true }
        return Text.trimmed(text).hasSuffix("?") || orders.contains(last) || Lexicon.closes(text) || Text.matches(last, "^(m[iu](sin|sun|yim|yum|yiz|yuz|siniz|sunuz|ydi|ydu)?|\\w{2,}(alim|elim|sana|sene)|istiyorum|isterim|lazim|lutfen|tamam|olur|evet|hayir)$")
    }

    /// Nothing ends with these, or they are said while thinking.
    private static let goesOn: Set<String> = [
        "ve", "veya", "ama", "fakat", "ancak", "lakin", "yani", "sey", "seyi", "seye", "hani", "mesela", "ornegin", "cunku", "eger", "ki", "de", "da", "ile", "icin", "gibi", "kadar", "once", "sonra",
        "ayrica", "hem", "ise", "diye", "bir", "ilk", "bu", "su", "o", "en", "daha", "cok", "her", "hangi", "bence", "sadece", "yalnizca", "belki", "acaba", "ii", "iii", "ee", "eee", "hmm", "himm", "imm", "aa", "aaa",
        "simdi", "olarak", "gore", "dolayi", "ragmen", "beri", "karsi", "yerine", "and", "or", "the",
    ]
    /// Short verbs and words that close a sentence. Bare stems look like nouns, so the common orders are listed.
    private static let ends: Set<String> = [
        "var", "yok", "degil", "degilim", "degilsin", "degiliz", "yanlis", "hazir", "kolay", "zor", "uygun", "iyi", "guzel", "super", "harika", "dogru", "peki", "fazla", "hepsi", "bitti", "lazim", "gerek", "tamam", "olur", "olmaz", "evet", "hayir", "lutfen", "yeter", "yeterli", "musait", "gitsin", "olsun", "kalsin", "dursun", "beklesin", "eminim", "sagol", "tesekkurler",
    ]
    private static let orders: Set<String> = [
        "yap", "et", "sil", "at", "ac", "al", "ver", "koy", "gec", "bak", "gonder", "ekle", "duzelt", "degistir", "buyut", "kucult", "kaldir", "calistir", "baslat", "basla", "durdur", "iptal", "guncelle", "yukle", "kur",
        "yaz", "tasi", "bitir", "kapat", "birak", "bekle", "dene", "commitle", "pushla", "deployla", "ilet", "sor", "goster", "anlat", "soyle", "oku", "temizle", "arsivle", "sakla", "kaydet", "uygula", "incele",
        "ara", "cikar", "topla", "ayir", "birlestir", "yayinla", "hallet", "dur", "vazgec", "kullan", "olustur", "hazirla",
    ]
    /// "yapıyorum", "beğendim", "göndereceksin", "bakarız", "silinmeli", "yapalım", "gönderebilirsin", "çalışsın", "misin". "Silme" is known to the lexicon.
    private static let finite = "^(\\w{2,}(iyor|uyor|yor)(um|sun|uz|sunuz|lar)?|\\w{2,}[dt][iu](m|n|k|niz|nuz|lar|ler)?|\\w{2,}(acak|ecek|acag|eceg)(im|sin|iz|siniz|lar|ler)?"
        + "|\\w+(ar|er|ir|ur)(im|iz|sin|siniz|um|uz|sun|sunuz)|\\w{2,}(mali|meli)(yim|yiz|sin|siniz)?|\\w{2,}(alim|elim|ayim|eyim)|\\w*[ae]bilir(im|sin|iz|siniz)?|\\w{2,}(sin|sun)(lar|ler)?"
        + "|\\w{2,}(mis|mus)(im|sin|iz|lar|ler)?|\\w{2,}(maz|mez|mam|mem)|m[iu](sin|sun|yim|yum|yiz|yuz|siniz|sunuz|ydi|ydu)?)$"
    /// Case endings, "-ip", "-arak", "-ince", "-se", "-ken", "-mak": a verb has to follow.
    private static let joining = "^(\\w{2,}'(y?[iu]|n[iu]|y?[ae]|n[iu]n|[iu]n)|\\w{2,}'?(y[iuae]|[dt][ae]|[dt][ae]n|n[iu]n|yl[ae]|[dt][ae]ki)|\\w{2,}(y?[iu]p|[ae]r[ae]k|[iu]nc[ae]|s[ae](m|n|k)|ken|m[ae]k|dik(ten|tan)|digi\\w*|dugu\\w*))$"
}
