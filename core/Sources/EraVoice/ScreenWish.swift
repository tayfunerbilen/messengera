import EraCore
import Foundation

/// Plain wishes about the screen, understood without a model: "Aşağı kaydır", "Ayarlara gir", "Kaydet'e bas". Like `YesNo` it wants the whole sentence.
/// What it takes for a touch must be one: "Menüyü kapat" and never "Menüyü kaldır", which is work on the project.
enum ScreenWish {
    enum Match: Equatable {
        case act(ScreenAct)
        /// Several have that name.
        case which([ScreenElement], isLong: Bool)
        /// It stands as they want it.
        case already(String)
        case disabled(ScreenElement)
        /// Surely something for the finger, but it takes more than the names: "Mavi düğmeye bas."
        case goal
        /// A bare "Kapat" with nothing on the screen that closes: the picture or the call?
        case close
    }

    /// `last`: what was done last, for "biraz daha". `isAsked`: a question is open that these words may answer.
    static func match(_ said: String, on screen: ScreenState?, last: ScreenAct? = nil, isAsked: Bool = false) -> Match? {
        guard !said.contains("?") || Text.words(said).count <= 6 else { return nil }
        let isEnglish = Lexicon.isEnglish(said) || Text.language(of: said) == .en
        let words = plain(Text.words(said), isEnglish, isAsked)
        guard !words.isEmpty, words.count <= 24 else { return nil }
        let text = words.joined(separator: " ")
        if words.count <= 9 {
            // "En alta in" looks like English to a list of words.
            if let m = command(text, screen, last, isEnglish) ?? command(text, screen, last, !isEnglish) { return m }
            if let m = isEnglish ? englishTouch(words, screen) : turkishTouch(words, screen, isAsked) { return m }
        }
        if let m = typing(said, screen, isEnglish) { return m }
        return onlyTouches(said, isEnglish) ? .goal : nil
    }

    /// "Eski sürüme geri döneyim mi?" "Geri dön.": that is the answer. Their question asks for leave, and the words repeat its verb or what it is about.
    static func answers(_ asked: String, _ said: String, _ match: Match?) -> Bool {
        guard let match else { return false }
        let asked = Text.folded(asked), words = Text.words(said).map { $0.replacingOccurrences(of: "'", with: "") }
        let verbs = ["don", "gec", "baslat", "yenile", "yukle", "kapat", "ac", "kaydir", "git|gid", "gir", "bas", "cevir", "dondur", "cik", "goster", "sec", "indir", "tikla", "dokun", "tazele"]
        if verbs.contains(where: { v in words.contains { Text.matches($0, "^\(forms(v))$") } && WordRisk.wants(v, in: asked) }) { return true }
        if ["back", "restart", "reload", "refresh", "open", "close", "turn", "rotate", "switch", "scroll", "start", "enable", "disable", "press", "tap", "click"].contains(where: { words.contains($0) && Text.matches(asked, "\\b\($0)\\b") }) { return true }
        // Another verb for the same: "Karanlık moda geçeyim mi?" "Karanlık yap."
        guard case .act(let act) = match else { return false }
        let matter: String? = switch act {
        case .look: "karanlik|koyu|gece mod|aydinlik|acik tema|dark|light"
        case .turn: "yatay|dikey|yan cevir|landscape|portrait"
        case .layout: "masaustu|mobil|desktop|mobile"
        case .restart: "yeniden|bastan|yenile|tekrar (yukle|baslat)|restart|reload|refresh"
        case .back: "geri|onceki|back|previous"
        case .home: "ana ?(ekran|sayfa)|home"
        default: nil
        }
        return matter.map { Text.matches(asked, "\\b(\($0))") } ?? false
    }

    /// Worth asking the driver while the interpreter still reads: more than a word, and no plain question.
    static func mayMove(_ said: String) -> Bool { (2...40).contains(Text.words(said).count) && !Lexicon.onlyAsks(said) }

    /// "Dur", said into the touching. So short a word is often misheard, and there it can mean nothing else.
    static func isStop(_ said: String) -> Bool {
        let words = Text.words(said)
        return words.count <= 4 && words.contains { ["dur", "durdur", "dus", "dis", "yeter", "bekle", "vazgec", "vazgectim", "stop", "wait", "enough"].contains($0) }
            && words.allSatisfy { ["dur", "durdur", "dus", "dis", "yeter", "bekle", "vazgec", "vazgectim", "hayir", "yok", "tamam", "bir", "bi", "dakika", "saniye", "lutfen", "hop", "stop", "wait", "enough", "okay", "ok", "that's", "please", "hold", "on"].contains($0) }
    }

    /// Nothing but yes or no.
    static func isBareAnswer(_ said: String) -> Bool {
        let words = Text.words(said)
        return !words.isEmpty && !said.contains("?") && words.allSatisfy { ["evet", "tamam", "olur", "peki", "hayir", "yok", "yes", "yeah", "okay", "ok", "no"].contains($0) }
    }

    static func wantsPress(_ goal: String) -> Bool { Text.matches(Text.folded(goal), "\\b(\(forms(presses))|press|tap|click)\\b") }

    // MARK: Words around the wish

    private static let turkishAround: Set<String> = ["lutfen", "hadi", "haydi", "simdi", "bana", "bir", "bi", "claude", "ya", "sey", "hemen", "artik", "su", "sen", "abi", "hocam", "bakalim", "bakayim", "orada", "oradaki", "oradan", "buradan", "ordan", "burdan", "ekrandaki", "ekranda", "yine", "tekrar"]
    private static let turkishOpening: Set<String> = ["tamam", "evet", "peki", "olur", "ok", "guzel", "super", "sonra", "da", "de"]
    private static let englishAround: Set<String> = ["please", "now", "just", "claude", "hey", "um", "uh", "again", "for", "me", "can", "could", "you", "would", "quickly", "then"]
    private static let englishOpening: Set<String> = ["okay", "ok", "yes", "yeah", "alright", "great", "and", "so", "nice", "good"]

    private static func plain(_ words: [String], _ isEnglish: Bool, _ isAsked: Bool) -> [String] {
        let around = isEnglish ? englishAround : turkishAround, opening = isEnglish ? englishOpening : turkishOpening
        // "Kaydet'e" and "kaydete" are the same.
        var out = words.map { isEnglish ? $0 : $0.replacingOccurrences(of: "'", with: "") }
        // "Yeniden", "tekrar yükle": these belong to the wish when the verb needs them.
        let reloads = out.contains { Text.matches($0, "^(yukle|ac|baslat|load|open|start)$") }
        out = out.filter { !around.contains($0) || reloads && ["tekrar", "again"].contains($0) }
        // To an open question "Tamam, …" may be the answer.
        if !isAsked { while let f = out.first, opening.contains(f), out.count > 1,
                            // "Tamam düğmesine bas": here it is the name.
                            !Text.matches(out[1], "^(dugmesi|dumesi|butonu|tusu|secenegi|button)") { out.removeFirst() } }
        return out
    }

    /// "bas", "basar mısın", "basabilir misin", "bassana".
    private static func forms(_ stems: String) -> String { "(\(stems))(y?[iu]n|y?[iu]ver|s[ae]n[ae]|y?[ae]l[iu]m|[aeiu]?r m[iu]s[iu]n|y?[ae]bilir m[iu]s[iu]n|y?[ae]bilirsin)?" }

    // MARK: Without a target

    private static func command(_ t: String, _ screen: ScreenState?, _ last: ScreenAct?, _ isEnglish: Bool) -> Match? {
        func says(_ p: String) -> Bool { Text.matches(t, "^(\(p))$") }
        func scroll(_ d: ScreenAct.Direction, _ isFar: Bool = false) -> Match { .act(.scroll(d, isFar: isFar)) }
        /// A switch or a button for it on the screen is what they mean.
        func own(_ names: String, isOn: Bool? = nil) -> Match? {
            guard let e = screen?.elements.first(where: { $0.isEnabled && [.toggle, .button, .link].contains($0.kind) && Text.matches(Text.words($0.label).joined(separator: " "), "^(\(names))$") }) else { return nil }
            if e.kind == .toggle, let isOn, let v = e.value { return (v == "1") == isOn ? .already(ScreenSpeech.stands(e, isOn)) : .act(.tap(e)) }
            return .act(.tap(e))
        }
        if isEnglish {
            let more = "( (a (little )?)?(bit|more|further|down|little)( more)?)*"
            if says("(scroll|move|swipe|go) (all the way )?(down|up)( to the (very )?(bottom|top|end))?\(more)|(scroll|go|jump) (all the way )?(to the )?(very )?(bottom|top|end)( of the (page|list|screen))?|scroll\(more)") {
                let isUp = Text.matches(t, "\\b(up|top)\\b")
                return scroll(isUp ? .up : .down, Text.matches(t, "\\b(top|bottom|end|all the way)\\b"))
            }
            if says("(scroll|swipe) (to the )?(left|right)\(more)") { return scroll(t.contains("left") ? .left : .right) }
            if says("(a (little|bit) )?(bit |little )?more|further|keep (going|scrolling)"), case .scroll(let d, _)? = last { return scroll(d) }
            if says("(go |get |take us )?back( (to the )?(previous|last) (page|screen|one))?|(go to the )?previous (page|screen)") { return .act(.back) }
            if says("(go )?(to )?(the )?home ?screen|go home") { return .act(.home) }
            if says("(turn on |switch to |enable |use |go |make it |set it to |show (it in |me )?)?(the )?dark( (mode|theme))?( on)?") { return own("dark( (mode|theme|appearance))?", isOn: true) ?? .act(.look(isDark: true)) }
            if says("(turn on |switch to |enable |use |make it |set it to |show (it in )?)(the )?light( (mode|theme))?|light (mode|theme)|(turn off|disable) (the )?dark (mode|theme)|turn (the )?dark (mode|theme) off") { return own("dark( (mode|theme|appearance))?", isOn: false) ?? .act(.look(isDark: false)) }
            if says("(rotate|turn|flip) (it |the (screen|phone|device) )?((to )?(landscape|sideways)( mode)?)|(switch to )?landscape( mode)?|rotate (it|the (screen|phone))") { return .act(.turn(isLandscape: true)) }
            if says("(rotate|turn|flip|switch) (it |the (screen|phone|device) )?(back )?(to )?(portrait|upright)( mode)?|portrait( mode)?") { return .act(.turn(isLandscape: false)) }
            if says("(show me |show |switch to |go to |open |use )?(the )?(desktop|mobile|phone) (view|version|layout|size|mode)") { return .act(.layout(isDesktop: t.contains("desktop"))) }
            if says("(reload|refresh|restart)( (it|the (page|app|site|screen|game)))?|load (it|the page) again|(close|quit) and (re)?open (it|the app)") { return own("reload|refresh|restart|try again") ?? .act(.restart) }
            return nil
        }
        let little = "(biraz|az|azicik|daha|bi tik|iyice|dogru|sayfayi|ekrani|listeyi|sayfada|listede)", goes = "(\(forms("kaydir|in|kay|git|gel|gidelim|indir|devam et")))"
        if says("(\(little) )*(asagi(ya|da|dan)?|asaga|asaya|assagi|alta)( \(little))*( \(goes))?( \(little))*") { return scroll(.down) }
        if says("(\(little) )*(yukari(ya|da|dan)?|yukar|yukarya|uste)( \(little))*( (\(goes)|\(forms("cik|cikar|cikalim"))))?( \(little))*") { return scroll(.up) }
        if says("(\(little) )*((en (alt|asagi|son)\\w*)|(sayfanin|listenin|ekranin) (alti|sonu|dibi|en alti)\\w*|sonuna( kadar)?|dibe|dibine)( kadar)?( \(goes))?") { return scroll(.down, true) }
        if says("(\(little) )*((en (ust|yukari|bas)\\w*)|(sayfanin|listenin|ekranin) (basi|ustu|tepesi|en ustu)\\w*|basa|tepeye)( kadar)?( (\(goes)|\(forms("cik|don"))))?") { return scroll(.up, true) }
        if says("(\(little) )*(sag|sol)(a|a dogru)( \(little))*( \(forms("kaydir|kay")))") { return scroll(Text.matches(t, "\\bsola") ? .left : .right) }
        if says("(biraz|az|bi tik)? ?daha( (kaydir|in|cik|git))?|kaydirmaya devam( et)?"), case .scroll(let d, _)? = last { return scroll(d) }
        // Never "geri al": that is work.
        if says("(\(forms("don|git|gel")) )?(geri(ye)?|(bir )?onceki (sayfa|ekran)(ya|a)?)( \(forms("don|git|gel|gec|cik|gidelim|donelim")))?") { return .act(.back) }
        if says("(telefonun )?ana ekran(a|ina)?( \(forms("don|git|gec|cik")))?") { return own("ana ekran") ?? .act(.home) }
        let mode = "( (mod|tema|gorunum|gorunus)\\w*)?", it = "((ekrani|uygulamayi|sayfayi|telefonu|onu|bunu|simulatoru) )?"
        let dark = "(karanlik|karanlig|koyu|gece)\\w*\(mode)", darkNames = "(karanlik|koyu|gece|dark)( (mod|modu|tema|gorunum|mode|theme|appearance))?"
        if says("\(it)\(dark) \(forms("yap|ac|gec|al|getir|goster|dene|cevir"))|(karanlik|koyu|gece) (mod|tema|gorunum)") { return own(darkNames, isOn: true) ?? .act(.look(isDark: true)) }
        if says("\(it)(aydinlik|acik|gunduz|isikli|beyaz)\(mode) \(forms("yap|gec|al|getir|goster|dene|don|cevir"))|(aydinlik|acik|gunduz) (mod|tema|gorunum)(u ac)?|\(dark) \(forms("kapat"))|\(dark)(dan)? \(forms("cik"))") { return own(darkNames, isOn: false) ?? .act(.look(isDark: false)) }
        if says("((ekrani|telefonu|cihazi|simulatoru) )?(yan|yana|yatay)( (mod|konum|ekran)\\w*)? \(forms("cevir|dondur|gec|al|yatir|yap|tut"))|(ekrani|telefonu) (cevir|dondur|yatir)") { return .act(.turn(isLandscape: true)) }
        if says("((ekrani|telefonu|cihazi|simulatoru) )?(dik|dikey|duz)( (mod|konum|ekran)\\w*)? \(forms("cevir|dondur|gec|al|yap|tut|don"))") { return .act(.turn(isLandscape: false)) }
        if let m = Text.words(t).first.map({ Text.matches($0, "^(masaustu\\w*|bilgisayar\\w*|desktop)$") }), says("(masaustu\\w*|bilgisayar\\w*|desktop|mobil|mobile|telefon|cep)( (gorunum|gorunus|gorum|hal|mod|surum|ekran|boyut|genislig)\\w*)( \(forms("gec|goster|ac|don|yap|al|getir|cevir")))?") { return .act(.layout(isDesktop: m)) }
        if says("((sayfayi|ekrani|uygulamayi|siteyi|oyunu|onu|bunu) )?((\(forms("yenile|tazele|refresh|reload"))|refresh et|(yeniden|tekrar|bastan) \(forms("yukle|baslat|ac"))|kapat ac|kapatip ac))") {
            let names = t.contains("basla") ? "(oyunu )?(yeniden|bastan|tekrar) basla(t)?|restart|play again" : "yenile|(yeniden|tekrar) (yukle|dene)|reload|refresh"
            return own(names) ?? .act(.restart)
        }
        if says(forms("kapat")) {
            guard let screen else { return .close }
            let open = screen.elements.filter { $0.isEnabled && $0.kind != .text && Text.matches(Text.words($0.label).joined(separator: " "), "^(kapat|close|dismiss|xmark|x|\\w+ kapat|close \\w+)$") }
            let one = distinct(open)
            return one.count == 1 ? .act(.tap(one[0])) : one.count > 1 ? .which(one, isLong: false) : .close
        }
        return nil
    }

    // MARK: With a target

    private static let presses = "bas|tikla|tiklat|dokun|tik|sec|isaretle"
    /// "Düğmesine", "sekmesine", "sayfasını": what stands around a name.
    private static let things = "(dugme|dume|buton|tus|sekme|sayfa|ekran|link|baglanti|secenek|satir|kart|ikon|simge|alan|kutu|bolum|kisim|kism|yer|yeri|tab|anahtar|menu)\\w*"
    /// Nothing on the screen carries these: a colour, a place, a number, "bu".
    private static let looks = "^(mavi|kirmizi|yesil|sari|turuncu|mor|pembe|siyah|beyaz|gri|lacivert|kahverengi|turkuaz|yuvarlak|kare|buyuk|kucuk|(sag|sol|ust|alt|orta|bas|son|ilk|yan)(t)?(taki|daki|teki|deki|indaki|undaki)?|\\w*(taki|daki|teki|deki)|birinci|ikinci|ucuncu|dorduncu|besinci|altinci|\\d+|bu|su|o|buna|suna|ona|bunu|sunu|onu|burasi|buraya|suraya|oraya)$"

    private static func turkishTouch(_ words: [String], _ screen: ScreenState?, _ isAsked: Bool) -> Match? {
        let t = words.joined(separator: " ")
        func ends(_ stems: String) -> [String]? {
            for n in [2, 1] where words.count > n && Text.matches(words.suffix(n).joined(separator: " "), "^\(forms(stems))$") { return words.dropLast(n) }
            return nil
        }
        if let target = ends(presses) ?? ends("uzun bas") {
            let isLong = Text.matches(t, "\\buzun(ca)? (sure )?bas"), target = target.filter { !["uzun", "uzunca", "sure"].contains($0) }
            // Two verbs: more than one touch.
            if Text.matches(target.joined(separator: " "), "\\b(ve|sonra|ardindan)\\b") { return nil }
            if target.contains(where: { Text.matches($0, looks) }) { return .goal }
            return found(target, screen, isLong) ?? .goal
        }
        if let target = ends("git|gir|don|gec|ac|gidelim|girelim|gecelim|donelim|goster") {
            if target.contains(where: { Text.matches($0, looks) || ["ve", "sonra", "ardindan"].contains($0) }) { return nil }
            let verb = words.suffix(2).joined(separator: " "), opens = Text.matches(verb, "\\bac"), shows = Text.matches(verb, "\\bgoster")
            if opens, let e = toggle(target, screen) { return e.value == "1" ? .already(ScreenSpeech.stands(e, true)) : e.isEnabled ? .act(.tap(e)) : .disabled(e) }
            // "Ayarları göster" with a tab of that name. Anything looser may be a question or work.
            if let m = found(target, screen, false, isStrict: opens || shows) { return m }
            // "Ana sayfaya dön" on a page that has no such link.
            if screen?.path != nil, Text.matches(target.joined(separator: " "), "^(ana ?sayfa|anasayfa)(ya|yi)?$") { return .act(.home) }
            // "Staging'e geç" and "yeni sürümü aç" are work. Somebody "goes" only to a place.
            return !isAsked && Text.matches(verb, "\\b(git|gir|gid)") && Text.matches(target.last ?? "", "([ae]|\(things))$") && !Text.matches(t, "\\b(branch|main|master|staging|production|commit|pr|surum|adim|sonraki is)") ? .goal : nil
        }
        if let target = ends("kapat") {
            if let e = toggle(target, screen) { return e.value == "0" ? .already(ScreenSpeech.stands(e, false)) : e.isEnabled ? .act(.tap(e)) : .disabled(e) }
            // A button that says so: "Menüyü kapat".
            if let m = found(words, screen, false, isStrict: true) { return m }
            guard Text.matches(target.last ?? "", "^(menu|pencere|panel|sayfa|uyari|bildirim|klavye|reklam|popup|diyalog|dialog|kutu|modal|cekmece|kart|liste)\\w*$"), target.count <= 3 else { return nil }
            let closes = distinct((screen?.elements ?? []).filter { $0.isEnabled && $0.kind != .text && Text.matches(Text.words($0.label).joined(separator: " "), "^(kapat|close|dismiss|xmark|x)$") })
            return closes.count == 1 ? .act(.tap(closes[0])) : .goal
        }
        return nil
    }

    private static func englishTouch(_ words: [String], _ screen: ScreenState?) -> Match? {
        let t = words.joined(separator: " ")
        guard !words.contains("and"), !words.contains("then") else { return nil }
        func after(_ p: String) -> [String]? {
            guard let r = t.range(of: "^(\(p)) ", options: .regularExpression) else { return nil }
            return Text.words(String(t[r.upperBound...])).filter { !["the", "a", "an", "on", "my", "to"].contains($0) }
        }
        let place = "^(blue|red|green|yellow|orange|purple|pink|black|white|gr[ae]y|round|big|small|top|bottom|left|right|middle|upper|lower|first|second|third|fourth|last|\\d+|this|that|it|here|there|one)$"
        if let target = after("tap( on)?|press( on)?|click( on)?|hit|select|long press|hold( down)?|touch|push the(?= .*button)") {
            guard !target.isEmpty else { return nil }
            if target.contains(where: { Text.matches($0, place) }) { return .goal }
            return found(target, screen, Text.matches(t, "^(long|hold)")) ?? .goal
        }
        if let target = after("turn (on|off)|switch (on|off)|enable|disable") {
            let isOn = !Text.matches(t, "^(\\w+ off|disable)")
            return toggle(target, screen).map { $0.value == (isOn ? "1" : "0") ? .already(ScreenSpeech.stands($0, isOn)) : $0.isEnabled ? .act(.tap($0)) : .disabled($0) }
        }
        if let m = t.range(of: "^turn .+ (on|off)$", options: .regularExpression), m.lowerBound == t.startIndex {
            let isOn = t.hasSuffix("on")
            return toggle(words.dropFirst().dropLast().filter { $0 != "the" }, screen).map { $0.value == (isOn ? "1" : "0") ? .already(ScreenSpeech.stands($0, isOn)) : .act(.tap($0)) }
        }
        if let target = after("go (in)?to|open( up)?|switch to|navigate to|enter|take me to|head to") {
            guard !target.isEmpty else { return nil }
            if target.contains(where: { Text.matches($0, place) }) { return nil }
            if let m = found(target, screen, false, isStrict: !t.hasPrefix("go")) { return m }
            return t.hasPrefix("go") && !Text.matches(t, "\\b(branch|main|master|staging|production|ahead|step|with)\\b") ? .goal : nil
        }
        if Text.matches(t, "^close( the| that| this)?( \\w+){0,2}$") {
            let open = distinct((screen?.elements ?? []).filter { $0.isEnabled && $0.kind != .text && Text.matches(Text.words($0.label).joined(separator: " "), "^(close|dismiss|xmark|x|kapat|\(NSRegularExpression.escapedPattern(for: t)))$") })
            if open.count == 1 { return .act(.tap(open[0])) }
            if t == "close" || t == "close it" { return open.isEmpty ? .close : .which(open, isLong: false) }
            return Text.matches(t, "\\b(menu|window|panel|page|alert|keyboard|ad|popup|dialog|modal|sheet|drawer)$") ? .goal : nil
        }
        return nil
    }

    /// "Arama kutusuna elma yaz", "Şifreye 1234 yaz". The words stay as they were said.
    private static func typing(_ said: String, _ screen: ScreenState?, _ isEnglish: Bool) -> Match? {
        guard let screen, Text.sentences(said).count == 1, !Text.matches(Text.folded(said), "\\b(ve|sonra|ardindan|and then)\\b"), !said.contains("?") else { return nil }
        let raw = Text.withoutFinalMark(said).split(whereSeparator: \.isWhitespace).map(String.init), words = raw.map { Text.words($0).joined().replacingOccurrences(of: "'", with: "") }
        let fields = screen.elements.filter { $0.kind == .field && $0.isEnabled }
        guard raw.count >= 3, !fields.isEmpty else { return nil }
        func field(_ name: [String]) -> ScreenElement? {
            let hits = best(name.filter { !["the", "in", "into"].contains($0) }, fields, isStrict: false)
            return hits.count == 1 ? hits[0] : nil
        }
        func act(_ text: [String], _ f: ScreenElement) -> Match { .act(.type(ScreenText.typed(text.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: "“”\"'"))), into: f)) }
        if isEnglish {
            guard ["type", "enter", "write"].contains(words[0]), let at = words.lastIndex(where: { ["in", "into"].contains($0) }), at > 1, at < raw.count - 1, let f = field(Array(words[(at + 1)...])) else { return nil }
            return act(Array(raw[1..<at]), f)
        }
        guard Text.matches(words.last!, "^(yaz|yazar|yazsana|yaziver|gir)$") else { return nil }
        // The longest name that fits.
        for n in stride(from: min(5, raw.count - 2), through: 1, by: -1) where Text.matches(words[n - 1], "[aei]$") {
            if let f = field(Array(words[..<n])) { return act(Array(raw[n..<(raw.count - 1)]), f) }
        }
        return nil
    }

    /// Every part of it ends in something that only a finger does, and nothing in it is work.
    private static func onlyTouches(_ said: String, _ isEnglish: Bool) -> Bool {
        let t = Text.folded(said)
        guard !t.contains("?") else { return false }
        if isEnglish {
            let parts = Text.replace(t, "\\b(and then|and|then)\\b", ",").split(whereSeparator: { ",.;!".contains($0) }).map { Text.words(String($0)).filter { !englishAround.contains($0) }.joined(separator: " ") }.filter { !$0.isEmpty }
            return !parts.isEmpty && parts.allSatisfy { Text.matches($0, "^(tap|press|click|hit|scroll|swipe|go (to|back|into)|long press)\\b") && !Text.matches($0, "\\b(branch|main|master|staging|production|ahead)\\b") } && !(parts.count == 1 && Text.words(t).count > 14)
        }
        let parts = Text.replace(t, "\\b(ve sonra|sonra da|ondan sonra|ardindan|sonra|ve)\\b", ",").split(whereSeparator: { ",.;!".contains($0) }).map { Text.words(String($0)).filter { !turkishAround.contains($0) }.joined(separator: " ") }.filter { !$0.isEmpty }
        // "Menüyü biraz sola kaydır" may be about the design.
        guard !parts.contains(where: { Text.matches($0, "\\bkaydir") && !Text.matches($0, "^((sayfa|liste|ekran)\\w* |biraz |en |daha )*(asagi|yukari|sag|sol|alt|ust)\\w*( \\w+)? kaydir") }) else { return false }
        guard !parts.isEmpty, !Text.matches(t, "\\b(branch|main|master|staging|production|commit|deploy)") else { return false }
        let sure = "\\b(\(forms("bas|tikla|dokun|kaydir|gir|git"))|geri don)$"
        // "Ayarlara gir, bildirimleri kapat": beside a sure one the others count too, and one of them has to say where.
        return parts.allSatisfy { Text.matches($0, "(\(sure)|\\b\(forms("kapat|ac|sec|don|gec|isaretle|yaz"))$)") } && parts.contains { Text.matches($0, sure) } && !parts.contains { Text.matches($0, "\\bbas$") && Text.matches($0, "\\b(ekrana|konsola|loga|cikti)\\b") }
    }

    // MARK: Names

    /// What a Turkish name can end in: "ayarlar-a", "profil-ine", "kaydet-e", "sepet-i".
    private static let ending = "(l[ae]r)?([iu]?m|[iu]?n|s?[iu])?(y?[aeiu]|n[aeiu]|n?[dt][ae](n|ki)?|n?[iu]n|yl[ae]|y[iu])?"

    /// The same word but for an ending: "sepetliğe" is "Sepetlik".
    static func isWord(_ said: String, _ name: String) -> Bool {
        if said == name || said == name + "s" || said + "s" == name { return true }
        guard name.count > 1 else { return Text.matches(said, "^\(NSRegularExpression.escapedPattern(for: name))(y?[aei])$") }
        let soft = ["k": "g", "p": "b", "t": "d"][String(name.last!)].map { "|" + NSRegularExpression.escapedPattern(for: String(name.dropLast()) + $0) } ?? ""
        return Text.matches(said, "^(\(NSRegularExpression.escapedPattern(for: name))\(soft))\(ending)$")
    }

    /// One wrong letter in a longer word: "ayarlera", "bildrimler".
    private static func isAlmost(_ said: String, _ name: String) -> Bool {
        guard name.count >= 5 else { return false }
        // An ending may follow.
        return (max(3, name.count - 1)...name.count + 1).contains { n in n <= said.count && distance(Array(said.prefix(n)), Array(name)) <= 1 && Text.matches(String(said.dropFirst(n)), "^\(ending)$") }
    }

    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var before = row[0]
            row[0] = i + 1
            for (j, y) in b.enumerated() { (before, row[j + 1]) = (row[j + 1], min(row[j + 1] + 1, row[j] + 1, before + (x == y ? 0 : 1))) }
        }
        return row[b.count]
    }

    /// The common ones, for an app in the other language.
    private static let same: [Set<String>] = [["ayarlar", "settings"], ["ara", "arama", "search"], ["ana sayfa", "anasayfa", "home"], ["profil", "profile", "profilim"], ["hesap", "hesabim", "account"], ["kaydet", "save"], ["iptal", "vazgec", "cancel"], ["kapat", "close"], ["geri", "back"],
                                              ["sepet", "sepetim", "cart", "basket"], ["ekle", "add"], ["duzenle", "edit"], ["sil", "delete"], ["gonder", "send"], ["paylas", "share"], ["sonraki", "ileri", "next"], ["devam", "devam et", "continue"], ["bildirimler", "notifications"], ["mesajlar", "messages"],
                                              ["sohbetler", "chats"], ["favoriler", "favorites", "favourites"], ["basla", "baslat", "start"], ["oyna", "play"], ["tamam", "ok", "okay", "done"], ["takvim", "calendar"], ["yardim", "help"], ["giris yap", "sign in", "log in", "login"], ["cikis yap", "sign out", "log out", "logout"], ["yenile", "refresh", "reload"]]

    /// 4: the name itself. 3: in the other language. 2: it begins with it. 1: it holds it, or with a wrong letter. 0: no.
    private static func score(_ said: [String], _ name: [String]) -> Int {
        guard !said.isEmpty, !name.isEmpty else { return 0 }
        func fits(_ part: ArraySlice<String>) -> Bool { part.count == said.count && zip(said, part).allSatisfy { isWord($0, $1) } }
        if fits(name[...]) { return 4 }
        if said.joined() == name.joined() { return 4 }
        let whole = name.joined(separator: " ")
        if let group = same.first(where: { $0.contains(whole) }), group.contains(where: { let n = $0.split(separator: " ").map(String.init); return n.count == said.count && zip(said, n).allSatisfy { isWord($0, $1) } }) { return 3 }
        if name.count > said.count {
            if fits(name.prefix(said.count)) { return 2 }
            if (1...(name.count - said.count)).contains(where: { fits(name[$0..<($0 + said.count)]) }) { return 1 }
        }
        return name.count == said.count && zip(said, name).allSatisfy({ isWord($0, $1) || isAlmost($0, $1) }) ? 1 : 0
    }

    private static func best(_ said: [String], _ all: [ScreenElement], isStrict: Bool) -> [ScreenElement] {
        let words = said.filter { !["yazan", "yazana", "adli", "isimli", "adindaki", "yazili"].contains($0) }
        // "Kaydet düğmesine" is Kaydet; "Ayarlar menüsü" may be the whole name.
        var short = words
        while short.count > 1, Text.matches(short.last!, "^\(things)$|^(button|tab|link|page|screen|menu|field|switch|icon|row|box|section)$") { short.removeLast() }
        // An alert lies over the rest.
        let front = all.contains(where: \.isInAlert) ? all.filter(\.isInAlert) : all
        let scored = front.map { e in (e, max(score(words, Text.words(e.label)), short == words ? 0 : score(short, Text.words(e.label)))) }
        let top = scored.map(\.1).max() ?? 0
        guard top >= (isStrict ? 3 : 1) else { return [] }
        return distinct(scored.filter { $0.1 == top }.map(\.0))
    }

    /// The same thing often stands there twice: the button and its text, or a row and what is in it.
    static func distinct(_ all: [ScreenElement]) -> [ScreenElement] {
        let order: [ScreenElement.Kind] = [.button, .link, .tab, .toggle, .field, .cell, .slider, .other, .image, .text]
        var out: [ScreenElement] = []
        for e in all.sorted(by: { order.firstIndex(of: $0.kind)! < order.firstIndex(of: $1.kind)! }) where !out.contains(where: { overlap($0.frame, e.frame) }) { out.append(e) }
        // A heading of the same name is not what they press.
        let pressed = out.filter { $0.kind != .text && $0.kind != .image && $0.kind != .other }
        return (pressed.isEmpty ? out : pressed).sorted { ($0.frame.y, $0.frame.x) < ($1.frame.y, $1.frame.x) }
    }

    private static func overlap(_ a: ScreenElement.Frame, _ b: ScreenElement.Frame) -> Bool {
        let w = min(a.x + a.width, b.x + b.width) - max(a.x, b.x), h = min(a.y + a.height, b.y + b.height) - max(a.y, b.y)
        return w > 0 && h > 0 && w * h > 0.6 * min(a.width * a.height, b.width * b.height)
    }

    private static func found(_ said: [String], _ screen: ScreenState?, _ isLong: Bool, isStrict: Bool = false) -> Match? {
        guard let screen, !said.isEmpty else { return nil }
        let hits = best(said, screen.elements, isStrict: isStrict)
        guard hits.count < 2 else { return .which(hits, isLong: isLong) }
        guard let e = hits.first else { return nil }
        return e.isEnabled ? .act(isLong ? .hold(e) : .tap(e)) : .disabled(e)
    }

    private static func toggle(_ said: [String], _ screen: ScreenState?) -> ScreenElement? {
        let hits = best(said, (screen?.elements ?? []).filter { $0.kind == .toggle && $0.value != nil }, isStrict: false)
        return hits.count == 1 ? hits[0] : nil
    }

    // MARK: "Hangisi?"

    /// "Üstteki", "ikincisi", "soldakine bas".
    static func pick(_ said: String, from all: [ScreenElement]) -> ScreenElement? {
        let t = Text.words(said).joined(separator: " ")
        guard all.count > 1, Text.words(said).count <= 5, !Lexicon.hasNegation(said) else { return nil }
        let byPlace = all.sorted { ($0.frame.y, $0.frame.x) < ($1.frame.y, $1.frame.x) }, byWidth = all.sorted { $0.frame.x < $1.frame.x }
        func says(_ p: String) -> Bool { Text.matches(t, "\\b(\(p))\\b") }
        if says("en ust\\w*|ustte\\w*|yukari\\w*|top( one)?|upper|above") { return byPlace.first }
        // "Sağ ol" thanks, and "son olarak" goes on. Short words like these count only alone.
        func isAll(_ p: String) -> Bool { Text.matches(t, "^(\(p))( (taraf|olan|lutfen))?$") }
        if says("en alt\\w*|altta\\w*|asagi\\w*|bottom( one)?|lower|below|en son\\w*|sonda\\w*|sonuncu\\w*|last( one)?") || isAll("son") { return byPlace.last }
        if says("solda\\w*|sol taraf\\w*|left( one)?") || isAll("sol") { return byWidth.first }
        if says("sagda\\w*|sag taraf\\w*|(?<!all |that's |alright )right( one)?(?! (now|away|then))") || isAll("sag") { return byWidth.last }
        if says("orta\\w*|middle"), all.count == 3 { return byPlace[1] }
        let places = ["ilk\\w*|birinci\\w*|first", "ikinci\\w*|second", "ucuncu\\w*|third", "dorduncu\\w*|fourth"]
        return places.firstIndex(where: says).flatMap { byPlace.indices.contains($0) ? byPlace[$0] : nil }
    }
}
