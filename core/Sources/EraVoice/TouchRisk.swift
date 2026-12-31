import EraCore
import Foundation

/// Why something on the screen is not touched without a yes to exactly that. The words on it decide, never the model: that one may only add a doubt of its own.
/// When in doubt it asks. A question too many costs two seconds.
enum TouchRisk: Sendable, Hashable {
    /// Its own label deletes, pays, sends, publishes, or signs in or out.
    case label
    /// "Tamam" says nothing, the words around it do.
    case around(String)
    /// Nobody can say what it does.
    case unnamed
    /// Something would be typed into a password field.
    case secret
    /// The key sends a form, or presses whatever is selected.
    case key
    /// The address does it by itself: "/logout".
    case address
    /// The model was not sure.
    case doubt

    static func of(_ act: ScreenAct, on screen: ScreenState) -> TouchRisk? {
        switch act {
        case .tap(let e), .hold(let e): of(e, on: screen)
        case .type(_, let field): field?.isSecret ?? screen.elements.contains(where: \.isSecret) ? .secret : nil
        case .key(let key): of(key: key, on: screen)
        case .open(let path): isDangerous(address: path) ? .address : nil
        case .scroll, .back, .home, .look, .turn, .layout, .restart: nil
        }
    }

    private static func of(_ e: ScreenElement, on screen: ScreenState) -> TouchRisk? {
        // It only gets the keyboard, whatever "Mesaj gönder" stands in it.
        if e.kind == .field { return nil }
        guard isNamed(e.label) else { return .unnamed }
        if isCross(e.label), screen.elements.count(where: { isCross($0.label) }) > 1 { return .unnamed }
        let said = words(e.label).joined(separator: " "), alert = e.isInAlert ? screen.alert : nil
        if isHarmless(e.label) { return takesAway(e, said, on: screen).map { .around($0) } }
        if isDangerous(e.label, e.kind) { return .label }
        // In an alert every other button may be the one that does it: "Eminim".
        if let words = alert, tellsOfDanger(words) { return .around(words) }
        guard Text.matches(said, "^(\(generic))$") else { return nil }
        // Something lies over the screen, and the app does not say that the button belongs to it.
        if let words = screen.alert, tellsOfDanger(words) { return .around(words) }
        if screen.elements.contains(where: \.isSecret) { return .label }
        return ([screen.name] + screen.elements.filter { [.text, .field, .other].contains($0.kind) }.map(\.label)).first { Text.matches(Text.folded($0), aroundIt) || asks($0) }.map { .around($0) }
    }

    /// "Notu silmek istediğine emin misin?" in a page that does not say that it is a dialog. "Hesabımı nasıl silerim?" only explains.
    private static func asks(_ text: String) -> Bool {
        text.contains("?") && text.count < 200 && !Text.matches(Text.folded(text), "\\b(nasil|neden|niye|nerede\\w*|ne zaman|kimler?|hangi\\w*|how|why|what|when|where|who|which|yok mu\\w*|var m[iu]\\w*|unuttu\\w*|forg[eo]t\\w*|have an account|already)\\b") && tellsOfDanger(text)
    }

    /// "Vazgeç", "Kapat" and "Hayır" are the way out, unless the question is turned around. Then its words come back.
    private static func takesAway(_ e: ScreenElement, _ said: String, on screen: ScreenState) -> String? {
        let cancels = ["iptal|cancel", "(hayir )?vazgec"].first { Text.matches(said, "^(\($0))") }.map { $0.replacingOccurrences(of: "(hayir )?", with: "") }
        // "Rezervasyon iptal edilsin mi?" with "İptal et" and "Kalsın": here it is the one that does it. Beside an "Evet" it is not.
        func isTheOne(_ all: [ScreenElement]) -> Bool {
            !all.contains { o in o.kind == .button && o.label != e.label && !isHarmless(o.label) && (isDangerous(o.label) || Text.matches(words(o.label).joined(separator: " "), "^((\(generic))$|evet\\b|yes\\b)")) }
        }
        guard let alert = screen.alert else {
            guard let cancels else { return nil }
            // "Siparişini iptal etmek üzeresin" with "İptal et".
            return screen.elements.first { $0.kind == .text && (Text.matches(Text.folded($0.label), "\\biptal (etmek uzere|edil(ecek|sin))|\\b(will be|about to) cancel") || asks($0.label) && Text.matches(Text.folded($0.label), "\\b(\(cancels))") && isTheOne(screen.elements)) }?.label
        }
        let asked = withoutPast(Text.folded(alert))
        if let cancels { return Text.matches(asked, "\\b(\(cancels))") && isTheOne(screen.elements.filter(\.isInAlert)) ? alert : nil }
        // "Hesabını kapatmak istiyor musun?" with "Kapat".
        if isCross(e.label) || Text.matches(said, "^(kapat|close|dismiss|gizle|hide)$") {
            return tellsOfDanger(alert) && Text.matches(asked, "\\b(kapat\\w*|sonlandir\\w*|cik(mak|il|iyor|is|arsan)\\w*|clos(e|ing)|quit\\w*|exit\\w*|leav(e|ing)|end|kaydedilme\\w*|kaydetme\\w*|unsaved)\\b") ? alert : nil
        }
        // "Değişiklikler saklansın mı?" with "Hayır".
        let keeps = "\\b(kayde(dilsin|tmek|deyim)|sakla(nsin|mak|yayim)|koru(nsun|mak)|kalsin|tutulsun|save|keep)\\b"
        return Text.matches(said, "^(hayir|no)$") && Text.matches(asked, keeps) && !Text.matches(asked, "\\b(sifre|parola|password)") ? alert : nil
    }

    private static func of(key: String, on screen: ScreenState) -> TouchRisk? {
        let k = key.lowercased()
        let presses = ["enter", "return", "space", " ", "numpadenter"].contains(k)
        if screen.alert != nil { return k.hasPrefix("arrow") || k == "escape" ? nil : .key }
        let hasField = screen.elements.contains { $0.kind == .field }
        if k == "space" || k == " " { return nil }
        if presses { return hasField ? .key : nil }
        return k == "delete" || k == "backspace" ? (hasField ? nil : .key) : nil
    }

    // MARK: Words

    /// "deleteButton" and "btn_send" are names too.
    private static func words(_ label: String) -> [String] {
        Text.words(Text.replace(label, "(?<=[a-zçğıöşü])(?=[A-ZÇĞİÖŞÜ])", " "))
    }

    private static func isNamed(_ label: String) -> Bool {
        label.contains { $0.isLetter || $0.isNumber } || Text.matches(Text.trimmed(label), "^[-+−=÷×✕✖*/%←→↑↓‹›«»<>☰▶⏸⋯…]$")
    }

    /// It closes what it stands on. Where there are several, each may take away the thing beside it.
    private static func isCross(_ label: String) -> Bool { ["×", "✕", "✖"].contains(Text.trimmed(label)) }

    /// It takes nothing away: the way out of a question.
    static func isHarmless(_ label: String) -> Bool {
        let said = words(label).joined(separator: " ")
        guard !Text.matches(said, loses) else { return false }
        return isCross(label) || Text.matches(said, "^((hayir )?vazgec|iptal( et)?|cancel|hayir|no|geri( don)?|back|go back|kal|kalsin|stay( (here|on (this |the )?page))?|never mind|(duzenlemeye|sayfaya|forma|alisverise) (don|devam et)|izin verme|kapat|close|dismiss|simdi degil|not now|(daha )?sonra|later|maybe later|escape|gizle|hide)$")
            // "Keep 1, delete 3" does both.
            || Text.matches(said, "^(don't|do not|never|keep)\\b(?!.*\\b(and|then|but)\\b)") && !label.contains { ",;&+/".contains($0) }
    }

    /// Verbs, not nouns: "Gönder" sends, "Gönderiler", "Ödemeler" and "Silinenler" are places to go.
    static func isDangerous(_ label: String, _ kind: ScreenElement.Kind = .button) -> Bool {
        if Text.matches(label, "🗑|📤|📨|✉|💳|🛒|🚀") { return true }
        // A price that is the button.
        if kind != .tab, Text.matches(Text.folded(label), "^\\W*\(price)(\\s?/\\s?\\w+)?\\W*$") { return true }
        if Text.matches(Text.folded(label), symbols) { return true }
        // As a link it may as well be the introduction of a manual.
        if kind == .button, words(label) == ["giris"] { return true }
        guard kind == .cell || kind == .link else { return names(danger, in: label) }
        return isDangerousRow(label)
    }

    private static func names(_ pattern: String, in label: String) -> Bool { Text.matches(Text.replace(words(label).joined(separator: " "), harmlessParts, " "), pattern) }

    /// A row may hold a whole message, and a link the title of an article: there a verb in the middle does nothing.
    private static func isDangerousRow(_ label: String) -> Bool {
        // "Süt al" on a list is a thing to do, and "Release 2.4" a place to go.
        let label = Text.replace(label, "(?i)(?<!sat[ıi]n|hemen|[şs]imdi|t[ıi]kla|bilet) al$|^release (?=v?\\d)", " "), all = words(label)
        guard !all.isEmpty else { return false }
        if all.count > 2, Text.matches(all[0], "^(how|what|why|when|where|which|who)$") || all.contains("nasil") { return false }
        if all.count <= 3 || Text.matches(all.joined(separator: " "), "\\b(here|tap|click|press|buraya|buradan|tikla\\w*|dokun\\w*)\\b") { return names(danger, in: label) }
        let parts = Text.replace(label.lowercased(), "\(price)", ",").split { ",;•·|\n".contains($0) }.map(String.init)
        return ([label] + parts).contains { names(atEdge, in: Text.trimmed($0)) }
    }

    /// An address does it by itself. What is written in another way means the same: "/%64elete".
    private static func isDangerous(address: String) -> Bool {
        var path = address
        for _ in 0..<3 where path.contains("%") {
            guard let plain = path.removingPercentEncoding else { return true }
            path = plain
        }
        // A page to sign in or to pay on does nothing by being shown, and neither does one that explains it.
        if Text.matches(path.lowercased(), "^[^?;#]*/(login|sign-?in|register|sign-?up|giris|giris-yap|kayit|uye-ol|upload|checkout)/?$|^/(docs?|blog|help|yardim|guides?)/[\\w/-]*$") { return false }
        let said = Text.replace(words(path.replacingOccurrences(of: "/", with: " ")).joined(separator: " "), "\\b(blog|news|haber) post\\b|\\bpost (?=\\w)", " ")
        return names(danger, in: said) || Text.matches(said, "\\b(cancel|confirm|iptal|onayla|cikis|drop|kill|(account|hesap) (close|kapat))\\b|\\b(delete(?!d)|remove(?!d)|destroy(?!ed)|logout|signout|unsubscribe(?!d)|satinal)\\w*")
    }

    /// The words of an alert or a sheet, in any form of the verb. What has happened already asks for nothing: "Mesajın gönderildi."
    static func tellsOfDanger(_ alert: String) -> Bool { Text.sentences(Text.folded(alert)).contains { !Text.matches($0, over) && Text.matches(withoutPast($0), any) } }
    /// It only tells: "Siparişin alındı.", "Şifre en az 8 karakter olmalı.", "Your password has been changed."
    private static let over = "^[^?]*([iu][ln]|n|l)(d[iu])\\W*$|^[^?]*\\b(olmali(dir)?|yanlis|hatali|gecersiz|eslesmiyor|incorrect|invalid|wrong|(do not|don't) match)\\W*$|^\\W*(wrong|invalid|incorrect) [^?]*$|^(?!.*\\b(will|not|unless|if|\\w+n't)\\b)[^?]*\\b(changed|updated|received|placed|created|completed)\\W*$"


    private static func withoutPast(_ s: String) -> String {
        Text.replace(s, "\\bbildirim\\w* gonder\\w*|\\bsend (you )?notifications\\b|\\b\\w+(il|in|ul|un|l|n)(di|du)\\b|\\b(was|were|has been|have been|is|are|been) (successfully )?(sent|deleted|removed|shared|published|posted|paid|submitted|saved)\\b|^\\W*(\\w+ ){0,2}(sent|deleted|shared|published|posted|submitted)\\W*$", " ")
    }

    private static let danger = "\(turkish)|\(english)|\(loses)"
    private static let atEdge = "^((permanently|immediately|now|hemen|simdi|kalici olarak|yes|evet) )*(\(danger))|(\(danger))$"
    private static let price = "(([₺$€£]\\s?\\d[\\d.,]*)|(\\d[\\d.,]*\\s?([₺$€£]|tl\\b|usd\\b|eur\\b)))"
    /// What is not saved is gone.
    private static let loses = "\\b(don't|do not|never|without) (save|saving|keep)\\b|\\bkaydetme$|\\bkaydetmeden (cik|kapat|gec|devam)\\w*"
    private static let form = "([iu]n([iu]z)?|[iu]ver|m[ae]k|[ae]l[iu]m|s[iu]n|y?[ae]y[iu]m|y?[iu]p|m[ae]y[iea]\\w*)?"
    private static let turkish = "\\b((sil|kaldir|temizle|sifirla|bosalt|gonder|yolla|ilet|paylas|yayinla|yayimla|ode|ayril|sat|pushla|deployla|tweetle|kaydol|yanitla|cevapla|postala|basvur|kirala|bagisla)\(form)|(yok|imha) et|(sil|kaldir|gonder|paylas|yayinla|ode|temizle|sifirla)([iu]?[ln])s[iu]n|(liste|sepet|gru[bp]|eki[bp]|takim|kanal|sohbet)\\w*[dt][ae]n (cikar|at)|(kisi|uye|kullanici|katilimci)\\w* (cikar|at)|herkese (ac|acik yap)|cope (at|tasi)|(mesaj|e ?posta|mail|sms|tweet|dm) at"
        + "|satin al(?!in(an|m[iu]s|d[iu])|d[iu])\\w*|siparis\\w* (ver|onayla|tamamla|iptal( et)?|bitir|vazgec)(?!([iu]?[ln])?(d[iu]|m[iu]s))\\w*|(odeme|alisveris|sepet)\\w* (yap|tamamla|onayla|gec|bitir)(?!([iu]?[ln])?(d[iu]|m[iu]s))\\w*|bagis yap|para (cek|yatir|gonder)|(transfer|havale|davet|iade|takas|teklif|yatirim)\\w* (et|yap|ver|onayla)|(islem|alim|satis)\\w* onayla"
        + "|(abone|uye|kayit) ol\\w*|(aboneli[gk]|rezervasyon|uyeli[gk])\\w* (iptal( et)?|sonlandir|baslat|yenile|bitir|dondur|vazgec|yap|olustur|tamamla|onayla|yukselt)\\w*|(plan|paket|randevu|bilet|toplanti|etkinli[gk]|ucus|teslimat|kayi?t|basvuru|taleb|talep)\\w* (yukselt|iptal( et)?)\\w*|(premium|pro|plus|gold|vip)('?y?[ae])? (gec|ol|yukselt)\\w*|ucretsiz dene\\w*|deneme\\w* baslat|giris yap\\w*|cikis( yap\\w*)?|oturum\\w* (ac|kapat|sonlandir|bitir)\\w*|(hesa[bp]|oturum|gru[bp]|sohbet|kanal|eki[bp]|takim|toplulu[gk]|cihaz)\\w*[dt][ae]n cik\\w*|(ile|with) (devam et|giris|continue)\\w*|hesab?p?\\w* ((kalici olarak|tamamen|hemen|simdi) )?(kapat|dondur|olustur|ac|yukselt|devre disi birak)\\w*|fabrika ayar\\w* (don|sifirla|geri|yukle)\\w*|uzerine yaz\\w*|yorum (yap|birak)\\w*|(silme|kaldirma|temizleme|sifirlama|bosaltma|gonder(me|im)|paylasma|yayinlama|satin alma)\\w*( islem\\w*)? (onayla|tamamla|baslat|bitir)\\w*"
        + "|(canliya|yayina|production'?a) (al|cik|gonder)\\w*|(?<!\\b(geri|not|notu|yedek|goruntusu|izin|randevu|ornek|kopya) )al)$"
        + "|\\b(sil|gonder|paylas|yayinla|yayimla|ode|satin al|kaldir|temizle|sifirla|bosalt|giris yap|cikis yap|kaydol|uye ol|abone ol|yukle)\(form)\\b(?! (menu|sayfa|ekran)\\w*)|^(yukle|yukselt)$|\\bdosya\\w* yukle"
    private static let english = "\\b(delete|remove|uninstall|truncate|kick|ban|revert|roll ?back|resend|unpublish|make (it )?public|ship it|add funds|top up|renew|unlock (premium|pro|all|everything)|erase|clear|reset|empty|trash|discard|destroy|wipe|purge|pay|buy|purchase|subscribe|unsubscribe|donate|upgrade|checkout|check out|(place|confirm|cancel|complete) (the |your |my )?(order|booking|subscription|payment|plan|membership|reservation|trial|purchase|bid|appointment|ticket|event|meeting|flight|transfer)|(proceed|continue|go) to (payment|checkout)|(book|rent) (now|it|this|a|your|the)|reserve|(get|go) (premium|pro|plus|gold)|start (a |my |your |the )?([\\w-]+ ){0,3}trial|try (it )?(for )?free|order now|send|share|forward|invite|submit"
        + "|publish|post|tweet|deploy|release|go live|sign ?(in|up|out|off|on)|log ?(in|out|on|off)|log (me|us) out|end (the |this |my |all )?sessions?|revoke|terminate|overwrite|drop (the |this )?(table|database|collection|schema)|factory (reset|restore|settings)|reply|register|join|create (an |your )?account|close (my |your |the )?account|deactivate|leave|transfer|withdraw|sell|upload|merge|push|bin)\\b|^(order|book|rent)$|^(continue|sign|log) with\\b|^(e ?mail|text|message) (me|it|this|them|him|her|(the )?(invoice|receipt))\\b|\\bcontinue with (apple|google|facebook|email|github)"
    /// Nothing is lost by these, or they only name a place.
    private static let harmlessParts = "\\b(filtre\\w*|arama\\w*|metni?|yazi\\w*|secim\\w*|zoom\\w*|yakinlastirma\\w*|gecerli metni) (temizle|sil|sifirla|kaldir)\\b|\\b(clear|reset|remove) (the |all )?(text|search|filters?|selection|zoom|view|query)\\b|\\bdaha fazla\\w* yukle\\b|\\b(yeniden|tekrar) yukle\\b"
        + "|\\b(post|order|release|log ?in|sign ?in|upload|push|merge|checkout|share|payment|delivery|trash) (details?|history|notes?|settings|list|status|log|options|notifications?|requests?|activity|help|limits?|info|guide)\\b|\\bpay ?(slips?|days?)\\b|\\btrash can\\b|\\brecycle bin\\b|\\b(blog|new) posts?\\b|\\bmerge conflicts?\\b|\\bempty (state|view)s?\\b|\\bjoin(ing)? dates?\\b|\\bshare prices?\\b|\\bleave (types?|requests?|balance|days|policy)\\b|\\breset password e ?mails?\\b|\\bpull request\\w*|\\b(recently|last) deleted\\b|\\bcop (kutusu|sepeti)$"
    private static let symbols = "\\b(trash|paperplane|creditcard|square\\.and\\.arrow\\.up|square\\.and\\.arrow\\.up\\.\\w+|arrow\\.up\\.(circle|message|doc|square)|arrowshape\\.turn\\.up|rectangle\\.portrait\\.and\\.arrow|xmark\\.bin|minus\\.circle|icloud\\.and\\.arrow\\.up|person\\.badge|iphone\\.and\\.arrow|door\\.\\w+\\.hand|cart\\.fill\\.badge\\.plus)\\b"
    private static let generic = "(evet|yes) .*|do it|cik|leave|exit|quit|engelle|block|tamam|evet|devam( et)?|onayla|onayliyorum|kabul( et| ediyorum)?|tamamla|bitir|uygula|ileri|sonraki|eminim|bitti|ok|okay|yes|continue|confirm|accept|agree|i agree|proceed|next|done|finish|apply|go|complete|allow|izin ver|got it|sure"
    private static let any = "\\b(emin m[iu]\\w*|herkes\\w*|gidecek|ucacak|cekilecek|kapatilacak|gone|irreversibl[ey]|(cannot|can't) be (reversed|recovered)|engelle\\w*|block\\w*|are you sure|onayl(iyor|ar) m[iu]\\w*|kaydedilme(den|mis)\\w*|kaydetmeden|sil(?!ent|ik|ah)\\w*|kaldir\\w*|temizle\\w*|sifirla\\w*|bosalt\\w*|kalici olarak|geri (al[iu]namaz|getirilemez|donus\\w*)|kaybol\\w*|kaybed\\w*|yitir\\w*"
        + "|ode(me|n|y)\\w*|satin al\\w*|abone\\w*|ucret\\w*|tahsil\\w*|fatura\\w*|siparis\\w*|bagis\\w*|gonder\\w*|paylas\\w*|ilet(il|mek|ecek|ilsin)\\w*|davet\\w*|yayi[nm]\\w*|cikis\\w*|oturum\\w*|giris\\w*|hesa[bp]\\w*|sifre\\w*|parola\\w*|iptal\\w*"
        + "|delet\\w*|remov\\w*|eras\\w*|clear\\w*|reset\\w*|discard\\w*|lose|lost|permanent\\w*|undone|unsaved|pay\\w*|purchas\\w*|buy\\w*|subscri\\w*|charg\\w*|order\\w*|refund\\w*|trial|send\\w*|shar(e|ing)\\w*|submit\\w*|publish\\w*|post(ing)?|invit\\w*|deploy\\w*|sign\\w*|log(ged|ging)? ?(in|out)|account\\w*|password\\w*|cancel\\w*)\\b"
        + "|[₺$€£]\\s?\\d|\\d\\s?([₺$€£]|tl\\b)"
    private static let aroundIt = "\\b(kart numara\\w*|kredi kart\\w*|cvv|cvc|iban|son kullanma|card number|expir\\w+|(genel )?toplam( tutar)?\\b.*\\d|odenecek|siparis ozet\\w*|order (summary|total)|total\\b.*\\d|odeme|checkout|payment"
        + "|\\w+(silin|kaldiril|temizlen|sifirlan|gonderil|paylasil|yayinlan)(ecek|acak)\\w*|(silin|kaldiril|temizlen|sifirlan|gonderil|paylasil|yayinlan)(ecek|acak)\\w*|(kapatil|cekil|tahsil edil)ecek|kapatilacak|\\w+m[ae]k uzeresin\\w*|you are about to|kaydedilmemis|unsaved|irreversible|will be gone|(herkese|\\w+l[ae]r|\\w+l[ae]rin) (gidecek|ucacak)|kalici olarak|geri al[iu]namaz|will be (deleted|removed|erased|sent|shared|published|posted|charged)|permanently|(cannot|can't) be undone)\\b"
}
