import EraCore
import Foundation

/// A password that they say aloud. Only the field gets to know it: it is not written down, and no model reads it. So code alone has to find out what is to be typed, and where.
enum ScreenSecret: Equatable {
    case type(ScreenAct)
    /// It holds one, but not what to do with it.
    case unclear

    /// Nil: there is none in it. `last`: what was touched last, or was asked about just now.
    static func find(_ said: String, on screen: ScreenState?, last: ScreenAct? = nil) -> ScreenSecret? {
        let fields = (screen?.elements ?? []).filter(\.isSecret)
        guard !fields.isEmpty || screen == nil else { return nil }
        // "Oraya Ankara06 yazıver" looks like English to a list of words.
        let isEnglish = (Lexicon.isEnglish(said) || Text.language(of: said) == .en) && !Text.matches(Text.words(said).joined(separator: " "), "(^| )\(verb)$")
        let clauses = clauses(said, isEnglish), found = clauses.map { content($0, screen, fields, last, isEnglish, isQuestion: said.contains("?")) }
        guard let i = found.firstIndex(where: { $0 != nil }), let one = found[i] else { return looksLikeOne(said, screen) ? .unclear : nil }
        // "Şifreye bas, hunter2 yaz." is one wish. Beside anything else the whole sentence would have to be understood.
        let isAlone = clauses.indices.allSatisfy { $0 == i || found[$0] == nil && (clauses[$0].isEmpty || isPress(clauses[$0])) }
        guard isAlone, let field = field(one.named, fields, last) else { return .unclear }
        return .type(.type(ScreenText.typed(one.text), into: field))
    }

    /// However it is said: "Şifreyi söylüyorum, Ankara06", "Ankara06 ile giriş yap", "CVV 123", or the number of a card.
    private static func looksLikeOne(_ said: String, _ screen: ScreenState?) -> Bool {
        let raw = said.split(whereSeparator: \.isWhitespace).map(String.init), words = raw.map { Text.words($0).joined().replacingOccurrences(of: "'", with: "") }, t = words.joined(separator: " ")
        let names = words.contains { Text.matches($0, secret) || Text.matches($0, mine) } || Text.matches(t, "\\b(kart numara\\w*|card number|guvenlik kodu\\w*|security code|son kullanma|expir\\w*)\\b")
        guard names || screen != nil else { return false }
        let digits = words.filter { !$0.isEmpty && $0.allSatisfy(\.isNumber) }.reduce(0) { $0 + $1.count }, spoken = words.count { Text.matches($0, number) && !$0.allSatisfy(\.isNumber) }
        if digits >= 12, names || !namesOther(words, screen) { return true }
        // "24px", "iphone15" and "tayfun34@example.com" are none.
        let isMixed = zip(raw, words).contains { r, w in
            w.count >= 5 && w.contains(where: \.isLetter) && w.contains(where: \.isNumber) && !r.contains { "@/#".contains($0) }
                && !Text.matches(w, "^\\d+[a-z]{1,4}$|^[0-9a-f]{6}$|^(ios|ipados|macos|iphone|ipad|android|react|vue|swift|python|node|postgres|mysql|web|mp|utf|sha|es|gpt|h|v|x)\\d+\\w{0,3}$")
        }
        if words.contains(where: isDesign) { return false }
        if names {
            let isRule = said.contains("?") || Text.matches(t, "\\b(karakter|hane|basamak|harf|rakam|deneme|kere|kez|defa|saniye|dakika|gun|piksel|punto|satir|tane|adet|numarali|character|letter|digit|time|attempt|day|minute|second|pixel|point)\\w*\\b")
            return isMixed || digits + spoken >= 2 && !isRule
        }
        return isMixed && !namesOther(words, screen) && (words.count <= 2 || Text.matches(t, "\\b(giris yap|oturum ac|devam et|log ?in|sign ?in)"))
    }

    /// For a long talk: only the sentences without one are read by anybody.
    static func removed(from text: String, on screen: ScreenState?, _ instead: String) -> String {
        guard screen?.elements.contains(where: \.isSecret) == true else { return text }
        return Text.sentences(text).map { find($0, on: screen) == nil ? $0 : instead }.joined(separator: " ")
    }

    // MARK: Which words are it

    private struct Word { let raw: String, plain: String }
    private static let secret = "^(sifre|parola|password|passcode|pin|cvv|cvc|sifreler)((s?[iu]|[iu]?m|[iu]?n)?(y?[aei]|n[aeiu]|y[iu]|n?[dt][ae])?|('?s|s))?$"
    private static let mine = "^(sifrem|parolam|pinim)([iu]|[ea])?$"
    private static let around = "^(tamam|evet|hayir|yok|peki|simdi|lutfen|hadi|bir|de|da|sonra|yeni|eski|benim|buraya|suraya|oraya|bunu|sunu|onu|ona|olarak|diye|alan\\w*|kutu\\w*|kism\\w*|yer\\w*|hane\\w*|bolum\\w*|okay|ok|yes|no|please|now|then|the|my|a|new|old|this|that|here|field|box|kart|card|numara\\w*|number|guvenlik|security|kod\\w{0,3}|code)$"
    /// Work on the page: "Düğmenin altına şifremi unuttum yaz."
    private static let design = "^(dugme|buton|button|basli[kg]|title|heading|etiket|label|ikon|icon|uyari|warning|ipucu|hint|hata|error|aciklama|placeholder|link|logo|footer|header|menu|metin|metn|yazi|mesaj|message|test|fonksiyon|function|script|yorum|comment|readme|commit|rapor|report|dosya|file|sayfa|page|ekran|screen|cumle|sentence|belge|dokuman)\\w*$|^(alt|ust|yan|sol|sag|on|arka)([iu]na|[iu]nda)$|^\\w+([iu]nc[ae]|d[iu]g[iu]nd[ae])$|^(under|below|above|beside|next)$"
    private static let verb = "(yaz|gir|doldur|tusla|yapistir)([iu]n|[iu]p|[iu]ver|s[ae]n[ae]|[ae]l[iu]m|[ae]?r m[iu]s[iu]n|[iu]r m[iu]s[iu]n|[ae]bilir m[iu]s[iu]n|[ae]bilirsin)?"

    /// "Yazıver" is no "yazı".
    private static func isDesign(_ w: String) -> Bool { Text.matches(w, design) && !Text.matches(w, "^\(verb)$") && !w.contains(where: \.isNumber) }

    /// "Hunter iki"
    private static let number = "^(\\d+|sifir|bir|iki|uc|dort|bes|alti|yedi|sekiz|dokuz|on|yirmi|otuz|kirk|elli|altmis|yetmis|seksen|doksan|yuz|bin|zero|one|two|three|four|five|six|seven|eight|nine|ten)$"

    private static func clauses(_ said: String, _ isEnglish: Bool) -> [[Word]] {
        var all: [[Word]] = [[]]
        for raw in said.split(whereSeparator: \.isWhitespace).map(String.init) {
            let plain = Text.words(raw).joined().replacingOccurrences(of: "'", with: "")
            if ["ve", "sonra", "ardindan", "and", "then"].contains(plain) { all.append([]); continue }
            let ends = raw.last.map { ",.;!?:".contains($0) } == true, bare = ends ? String(raw.dropLast()) : raw
            if !bare.isEmpty { all[all.count - 1].append(Word(raw: bare, plain: plain)) }
            // "Şifre: hunter2"
            if ends && raw.last != ":" || Text.matches(plain, "^(yaz|gir|doldur|tusla)[iu]p$") { all.append([]) }
        }
        return all.map { c in c.allSatisfy { Text.matches($0.plain, "^(tamam|evet|hayir|yok|peki|hadi|okay|ok|yes|no)$") } ? [] : c }
    }

    private static func isPress(_ c: [Word]) -> Bool {
        c.contains { Text.matches($0.plain, "^(bas|tikla|dokun|sec|tap|press|click|select)$") } && c.contains { Text.matches($0.plain, secret) } && c.count <= 6
    }

    private static func content(_ c: [Word], _ screen: ScreenState?, _ fields: [ScreenElement], _ last: ScreenAct?, _ isEnglish: Bool, isQuestion: Bool) -> (text: String, named: [String])? {
        guard !c.isEmpty else { return nil }
        let t = c.map(\.plain).joined(separator: " "), names = c.contains { Text.matches($0.plain, secret) } || Text.matches(t, "\\b(kart numara\\w*|card number|guvenlik kodu|security code)\\b")
        // Nobody knows what the screen holds.
        guard names || screen != nil else { return nil }
        guard names || !c.contains(where: { isDesign($0.plain) }) else { return nil }
        // "Şifre alanının altına bir uyarı yaz", "Şifremi unuttum bağlantısını ekle"
        if names, Text.matches(t, "\\b(altina|ustune|yanina|under|below|above)\\b|\\bunut|\\bforg[eo]t") { return nil }
        /// What is left without the words around it, and the name of the field.
        func kept(_ body: [Word]) -> [Word] {
            let labels = fields.flatMap { Text.words($0.label) }
            return Array(body.drop { w in Text.matches(w.plain, around) || Text.matches(w.plain, secret) || names && labels.contains { ScreenWish.isWord(w.plain, $0) } })
        }
        func hasNumber(_ all: [Word]) -> Bool { all.contains { $0.plain.contains(where: \.isNumber) } }
        var body = c, isTyped = false
        if isEnglish || Text.matches(t, "^(type|enter|write|put)\\b") {
            if let m = t.range(of: "^((the|my) )?(new )?(password|passcode|pin) is ", options: .regularExpression), !isQuestion {
                guard !Text.matches(String(t[m.upperBound...]), "^(not|wrong|right|correct|too|shown|hidden|visible|missing|empty|required|there|in|on|still)\\b") else { return nil }
                body.removeFirst(t[..<m.upperBound].split(separator: " ").count)
                return piece(body).map { ($0, []) }
            }
            while let f = body.first, Text.matches(f.plain, "^(please|now|just|can|could|you|okay)$") { body.removeFirst() }
            guard let v = body.first?.plain, Text.matches(v, "^(type|enter|write|put|set|change)$") else { return bare(c, names, screen, last, isQuestion) }
            body.removeFirst()
            // "hunter2 in the password field", "my password to hunter2"
            var named: [String] = []
            if let to = body.firstIndex(where: { $0.plain == "to" }), names, body[..<to].contains(where: { Text.matches($0.plain, secret) }) { named = body[..<to].map(\.plain); body.removeFirst(to + 1) }
            else if v == "set" || v == "change" { return nil }
            else if let at = body.lastIndex(where: { ["in", "into", "for", "as"].contains($0.plain) }), at > 0 { named = body[(at + 1)...].map(\.plain); body.removeSubrange(at...) }
            else if v == "enter", ["the", "a"].contains(body.first?.plain ?? "") { return nil }
            guard names || body.count <= 5 && !namesOther(named + body.map(\.plain), screen) else { return nil }
            return piece(body, keepsAll: !named.isEmpty).map { ($0, named) }
        }
        if let m = t.range(of: "(^| )\(verb)$", options: .regularExpression) {
            let isGoing = t[m].contains("gir") && !names && last?.element?.isSecret != true && body.count > 1 && Text.matches(String(t[..<m.lowerBound]), "(?<!\\bdiy)[ae]$")
            if isGoing { return nil }
            isTyped = true
            body.removeLast(t[m].split(separator: " ").count)
        } else if Text.matches(t, " (yap|olsun|olacak|kullan|ayarla|belirle)$"), case let left = kept(Array(c.dropLast())), c.contains(where: { Text.matches($0.plain, mine) }) || names && left.count == 1 && hasNumber(left) {
            // "Şifre en az 8 karakter olsun" is work.
            isTyped = true
            body.removeLast()
        }
        guard isTyped else {
            // "Şifrem hunter2."
            if !isQuestion, let i = c.firstIndex(where: { Text.matches($0.plain, "^(sifre|parola|pin|kod)(m|im)?$") }), i <= 2, case let left = c.dropFirst(i + 1), !left.isEmpty,
               Text.matches(c[i].plain, mine) || left.count == 1 && hasNumber(Array(left)) && (c[i].plain != "kod" || left.last!.plain.count >= 4) || names && left.count <= 3 && Text.matches(left.last!.plain, number) {
                let after = c[(i + 1)...].map(\.plain).joined(separator: " ")
                return Text.matches(after, "\\b(yanlis|dogru|calis\\w*|kabul\\w*|gecersiz|gecerli|hatali|gorun\\w*|neden|niye|nasil|ne|var|yok|degil|alan\\w*|kutu\\w*|\\w+(iyor|uyor|medi|madi))\\b") ? nil : piece(Array(c[(i + 1)...])).map { ($0, []) }
            }
            return bare(c, names, screen, last, isQuestion)
        }
        let left = kept(body)
        guard names || left.count <= 5 && !namesOther(body.map(\.plain), screen) else { return nil }
        return piece(left).map { ($0, body.dropLast(left.count).map(\.plain)) }
    }

    /// Right after a password field was touched: "hunter2", and nothing else.
    private static func bare(_ c: [Word], _ names: Bool, _ screen: ScreenState?, _ last: ScreenAct?, _ isQuestion: Bool) -> (text: String, named: [String])? {
        guard last?.element?.isSecret == true, !names, !isQuestion else { return nil }
        let words = c.allSatisfy { Text.matches($0.plain, number) } ? c[...] : c.drop { Text.matches($0.plain, around) }, said = words.map(\.raw).joined(separator: " ")
        guard !words.isEmpty, words.count <= 4, words.contains(where: { w in w.plain.contains(where: \.isNumber) && w.plain.contains(where: \.isLetter) || w.plain.count >= 4 && w.plain.allSatisfy(\.isNumber) }) || Text.matches(words.last!.plain, number) || words.count == 1 && !isTalk(said) || areOnlyWords(Array(words), said, screen) else { return nil }
        return piece(Array(words)).map { ($0, []) }
    }

    /// "Mavi balina": words that say nothing about the screen or the work.
    private static func areOnlyWords(_ c: [Word], _ said: String, _ screen: ScreenState?) -> Bool {
        let talk = "^(cok|guzel|iyi|kotu|harika|super|bu|su|o|bunu|sunu|onu|ne|nasil|neden|niye|hangi\\w*|bir|de|da|ki|m[iu]\\w*|ve|ama|evet|hayir|tamam|tesekkur\\w*|sag|sagol|ol|ederim|et|yap|olur|var|yok|daha|biraz|simdi|sonra|once|bur[ad]\\w*|or[ad]\\w*|bana|sana|aynen|oyle|boyle|peki|hadi|dur|bekle|bak\\w*|geri|ileri|devam|kac|the|this|that|is|it|a|very|good|nice|looks?|thanks?|you|i|what|how|why|not|and|go|let\\w*)$"
            + "|\\w(iyor|uyor|m[iu]s|d[iu]|t[iu]|d[iu]m|s[iu]n|[ea]l[iu]m|[ea]y[iu]m|m[ea]k|[iae]r|s[ea]n[ea]|[iu]r m[iu]|[ea]bilir)\\w{0,3}$|^\\w*(buyut|kucult|degistir|ekle|kaldir|sil|duzelt|goster|kapat|ac|gec|git|gir|don|bas)$"
        guard (2...3).contains(c.count), c.allSatisfy({ w in w.plain.count > 1 && w.plain.allSatisfy(\.isLetter) && !Text.matches(w.plain, talk) && !Text.matches(w.plain, design) && !Text.matches(w.plain, secret) }) else { return false }
        let names = (screen?.elements ?? []).flatMap { Text.words($0.label) }
        return !c.contains { w in names.contains { ScreenWish.isWord(w.plain, $0) } } && ScreenWish.match(said, on: screen) == nil && YesNo.match(said) == .other
    }

    /// One word that is surely none.
    private static func isTalk(_ s: String) -> Bool {
        YesNo.match(s) != .other || Lexicon.closes(s) || Lexicon.hasNegation(s) || Lexicon.hasAffirmation(s) || ScreenWish.match(s, on: nil) != nil
            || Text.matches(Text.words(s).joined(separator: " "), "^(dur|bekle|devam|guzel|super|harika|mukemmel|sey|hmm+|bakalim|oldu|olmus|olmadi|calisti|calismadi|kaydet|gonder|ilerle|geri|merhaba|alo|pardon|sagol|eyvallah|\\w+(iyor|uyor|di|du|ti|tu)|wait|great|nice|perfect|hello|hey|thanks|save|continue|works|cool|stop)$")
    }

    /// "Adımı Ayşe yaz" on a page that has a field for the name too.
    private static func namesOther(_ words: [String], _ screen: ScreenState?) -> Bool {
        (screen?.elements ?? []).contains { e in e.kind == .field && !e.isSecret && (Text.words(e.label) + [Text.words(e.label).joined()]).contains { n in n.count > 1 && !Text.matches(n, around) && words.contains { ScreenWish.isWord($0, n) } } }
    }

    private static func piece(_ c: [Word], keepsAll: Bool = false) -> String? {
        var c = c[...]
        if !keepsAll { while let l = c.last, ["diye", "olarak", "lutfen", "please", "here", "buraya"].contains(l.plain) { c.removeLast() } }
        let s = c.map(\.raw).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: "“”\"' "))
        return s.isEmpty ? nil : s
    }

    /// The one they named, the only one, or the one that has the keyboard.
    private static func field(_ named: [String], _ fields: [ScreenElement], _ last: ScreenAct?) -> ScreenElement? {
        let open = fields.filter(\.isEnabled)
        if open.count == 1 { return open[0] }
        let scored = open.map { e in (e, Text.words(e.label).count { n in named.contains { ScreenWish.isWord($0, n) } }) }, top = scored.map(\.1).max() ?? 0
        let best = scored.filter { $0.1 == top }
        if top > 0, best.count == 1 { return best[0].0 }
        // "Şifre" and not "Şifre tekrar".
        let whole = best.filter { Text.words($0.0.label).count == top }
        if whole.count == 1 { return whole[0].0 }
        guard let was = last?.element, was.isSecret else { return nil }
        return open.first { $0.label == was.label && !was.label.isEmpty }
    }
}
