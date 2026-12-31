import EraCore

/// Do words sound finished? Decides how long the phone waits after the last sound, so a wrong "yes" cuts somebody off and a wrong "no" costs half a second.
/// Turkish helps (English has its own rules in `English`): a sentence ends with its verb, and what still needs one carries a case ending or joins something on.
enum Completeness {
    /// Nil when nobody can say.
    static func of(_ text: String, choices: [Choice] = []) -> Bool? {
        // "There are a couple of things I'd like you to change." is a whole sentence, and only the beginning.
        if let last = Text.sentences(text).last, announcesList(last) || announcesOne(last) { return false }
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
        let sentences = Text.sentences(text)
        if let first = sentences.firstIndex(where: announcesList) {
            // Each item of the list may be a whole order. The end is a question or a word that says so.
            return first < sentences.count - 1 && (Text.trimmed(text).hasSuffix("?") || Lexicon.closes(text) || Text.matches(Text.folded(sentences.last!), lastOne))
        }
        if Lexicon.isEnglish(text) { return English.handsOver(text) }
        guard Text.words(text).count >= 14, let sentence = Text.sentences(text).last, let last = Text.words(sentence).last else { return true }
        return Text.trimmed(text).hasSuffix("?") || orders.contains(last) || Lexicon.closes(text) || Text.matches(last, "^(m[iu](sin|sun|yim|yum|yiz|yuz|siniz|sunuz|ydi|ydu)?|\\w{2,}(alim|elim|sana|sene)|istiyorum|isterim|lazim|lutfen|tamam|olur|evet|hayir)$")
    }

    /// "I've got a few things", "birkaç şey söyleyeceğim". Not "fix the two bugs": that is all of it.
    static func announcesList(_ sentence: String) -> Bool {
        guard !Text.trimmed(sentence).hasSuffix("?"), Text.words(sentence).count <= 16 else { return false }
        if Lexicon.isEnglish(sentence) { return Text.matches(Text.folded(sentence), englishList) && !English.beginsWithOrder(sentence) }
        return Text.matches(Text.words(sentence).joined(separator: " "), turkishList)
    }

    /// "Let me explain.", "Sana bir şey anlatacağım."
    static func announcesOne(_ sentence: String) -> Bool {
        guard !Text.trimmed(sentence).hasSuffix("?"), Text.words(sentence).count <= 12 else { return false }
        if Lexicon.isEnglish(sentence) { return Text.matches(Text.folded(Text.withoutFinalMark(sentence)).replacingOccurrences(of: ",", with: ""), englishOne) }
        return Text.matches(Text.words(sentence).joined(separator: " "), turkishOne)
    }

    private static let englishList = "\\b(there are|there're|there's|i have|i've got|i got|we have|i noticed|i found|i saw|i want to (tell|say|mention|go over|talk about)|i'd like to (tell|say|mention|go over|talk about)|let me (tell|mention|go over)|here are|here's)\\b( \\w+){0,2} (a few|a couple( of)?|a bunch of|a number of|some|several|two|three|four|five|six|many|lots of|\\d+)( \\w+)? (things|points|changes|problems|issues|questions|ideas|notes|requests|bugs|comments)\\b"
    private static let englishOne = "^((so|okay|well|yes|no|and|now|look|listen) )*(let me (explain|tell you|describe|walk you through|start)( \\w+){0,4}|(i want|i'd like|i need) to (tell you|explain|say|ask you) (something|one thing|a thing)|i('ll| will|'m going to) (explain|describe|tell you|walk you through)( \\w+){0,4}|(there's|i have|i've got) (something|one (more|other)? ?thing)( \\w+){0,5}|here's (the thing|what i (want|need|think|have in mind)( \\w+){0,3}))$"
    private static let turkishList = "\\b(birkac|bir kac|bir iki|iki uc|iki|uc|dort|bes|bazi) (\\w+ )?(sey|konu|nokta|sorun|hata|istek|istegim|degisiklik|madde|soru|sorum|not|notum)\\w* (\\w+ ){0,2}(var|olacak|soyleyecegim|soyleyeyim|anlatacagim|anlatayim|istiyorum|isteyecegim|fark ettim|gordum|buldum|diyecegim|soracagim)$"
    private static let turkishOne = "^(\\w+ ){0,5}(anlatayim|anlatacagim|aciklayayim|aciklayacagim|soyleyeyim|soyleyecegim|anlatmak istiyorum|soylemek istiyorum|aciklamak istiyorum|bir sey diyecegim|bir sey soracagim)$"
    private static let lastOne = "\\b(finally|lastly|last (thing|one|point)|that's (it|all)|(when|once) you('re| are) done|let me know|tell me when|thanks|please|son olarak|en son|sonuncusu|haber ver|bitince|bittiginde|bu kadar|lutfen)\\b"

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
