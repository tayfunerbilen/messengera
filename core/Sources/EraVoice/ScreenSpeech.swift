import EraCore
import Foundation

/// What is said and written about a touch: short, and only what the screen shows afterwards.
enum ScreenSpeech {
    static func name(_ e: ScreenElement) -> String {
        // The first words of a row that holds a whole message.
        let one = Text.trimmed(Text.replace(e.label, "\\s+", " ")), first = one.split(separator: ",").first.map(String.init) ?? one
        let s = one.count <= 40 ? one : first
        return s.count <= 40 ? s : s.prefix(38).split(separator: " ").dropLast().joined(separator: " ") + "…"
    }

    /// Before and after something dangerous nothing of its name is left out: "Yıllık üyelik en avantajlı seçenek, hemen satın al 1.299 TL".
    private static func wholeName(_ e: ScreenElement) -> String {
        guard TouchRisk.isDangerous(e.label, e.kind) else { return name(e) }
        let words = Text.trimmed(Text.replace(e.label, "\\s+", " ")).split(separator: " ").map(String.init), all = words.joined(separator: " ")
        guard all.count > 90 else { return all }
        // The shortest piece that says it, with what stands around it.
        for n in 1...min(5, words.count) {
            guard let i = (0...(words.count - n)).last(where: { TouchRisk.isDangerous(words[$0..<($0 + n)].joined(separator: " ")) }) else { continue }
            let from = max(0, i - 3), to = min(words.count, i + n + 3), start = words.prefix(min(3, from)).joined(separator: " ")
            return "\(start.isEmpty ? "" : start + "… ")\(words[from..<to].joined(separator: " "))\(to < words.count ? "…" : "")"
        }
        return all
    }

    /// What tells it from others that are called the same: its row, or what stands right above it. Nil when nothing does.
    static func row(_ e: ScreenElement, on s: ScreenState) -> String? {
        func middle(_ f: ScreenElement.Frame) -> (x: Double, y: Double) { (f.x + f.width / 2, f.y + f.height / 2) }
        func way(_ a: ScreenElement, _ b: ScreenElement) -> Double { abs(middle(a.frame).x - middle(b.frame).x) + 2 * abs(middle(a.frame).y - middle(b.frame).y) }
        let likes = s.elements.filter { $0.label == e.label && $0.isInAlert == e.isInAlert }, at = middle(e.frame)
        let named = s.elements.filter { $0.label != e.label && $0.isInAlert == e.isInAlert && isNamed($0) && ![.button, .tab, .slider].contains($0.kind) }
        func holds(_ f: ScreenElement.Frame) -> Bool { f.x <= at.x && at.x <= f.x + f.width && f.y <= at.y && at.y <= f.y + f.height }
        if let c = named.filter({ $0.kind == .cell && holds($0.frame) }).min(by: { $0.frame.height < $1.frame.height }) { return name(c) }
        // Of the words that belong to no other one of that name.
        let own = named.filter { n in !likes.contains { $0 != e && way($0, n) < way(e, n) } }
        if let b = own.filter({ abs(middle($0.frame).y - at.y) < max($0.frame.height, e.frame.height) / 2 }).min(by: { $0.frame.x < $1.frame.x }) { return name(b) }
        return own.filter { middle($0.frame).y < at.y && $0.frame.x < e.frame.x + e.frame.width && e.frame.x < $0.frame.x + $0.frame.width }.max { middle($0.frame).y < middle($1.frame).y }.map(name)
    }

    /// "sağ üstteki düğme", for what has no name.
    static func place(_ e: ScreenElement, on screen: ScreenState) -> String {
        let x = (e.frame.x + e.frame.width / 2) / max(screen.width, 1), y = (e.frame.y + e.frame.height / 2) / max(screen.height, 1)
        let side = x < 0.33 ? tx("left", tr: "sol") : x > 0.67 ? tx("right", tr: "sağ") : "", isTop = y < 0.33, isBottom = y > 0.67
        if Language.current == .en {
            let at = [isTop ? "top" : isBottom ? "bottom" : side.isEmpty ? "middle" : "", side].filter { !$0.isEmpty }.joined(separator: " ")
            return "the \(thing(e)) at the \(at)"
        }
        let at = isTop ? "üstteki" : isBottom ? "alttaki" : side.isEmpty ? "ortadaki" : side == "sol" ? "soldaki" : "sağdaki"
        return (side.isEmpty || !isTop && !isBottom ? at : "\(side) \(at)") + " \(thing(e))"
    }

    private static func thing(_ e: ScreenElement) -> String {
        switch e.kind {
        case .toggle: tx("switch", tr: "anahtar")
        case .field: tx("field", tr: "alan")
        case .cell: tx("row", tr: "satır")
        case .image: tx("image", tr: "görsel")
        case .link: tx("link", tr: "bağlantı")
        default: tx("button", tr: "düğme")
        }
    }

    static func stands(_ e: ScreenElement, _ isOn: Bool) -> String {
        "\(name(e)) \(isOn ? tx("is already on.", tr: "zaten açık.") : tx("is already off.", tr: "zaten kapalı."))"
    }

    // MARK: Asking first

    static func question(_ act: ScreenAct, _ risk: TouchRisk, on screen: ScreenState) -> String {
        switch act {
        case .type(_, let field):
            guard let field, isNamed(field) else { return tx("Should I type what you said into the password field?", tr: "Söylediğini şifre alanına yazayım mı?") }
            return tx("Should I type what you said into “\(name(field))”?", tr: "Söylediğini “\(name(field))” alanına yazayım mı?")
        case .key(let k): return tx("Pressing \(k) may send something. Should I press it?", tr: "\(k) tuşu bir şey gönderebilir. Basayım mı?")
        case .open(let path): return tx("Should I open the address \(path)?", tr: "\(path) adresini açayım mı?")
        case .tap(let e), .hold(let e):
            guard isNamed(e) else { return tx("\(Text.withoutFinalMark(Text.asSentence(place(e, on: screen)))) has no name. Should I press it?", tr: "\(Text.withoutFinalMark(Text.asSentence(place(e, on: screen)))) adsız, ne yaptığını bilmiyorum. Basayım mı?") }
            var which = (en: "", tr: "")
            if ScreenWish.distinct(screen.elements.filter { $0.label == e.label && $0.isInAlert == e.isInAlert }).count > 1 {
                which = row(e, on: screen).map { (" next to “\($0)”", "“\($0)” satırındaki ") } ?? { (", \($0),", "\(Text.withoutFinalMark(Text.asSentence($0))), ") }(place(e, on: screen))
            }
            let n = wholeName(e), ask = e.kind == .toggle ? tx("Should I switch “\(n)”\(which.en)?", tr: "\(which.tr)“\(n)” anahtarına basayım mı?") : tx("Should I press “\(n)”\(which.en)?", tr: "\(which.tr)“\(n)” düğmesine basayım mı?")
            guard case .around(let words) = risk else { return ask }
            return "\(tx("The screen says “\(brief(words))”.", tr: "Ekranda “\(brief(words))” yazıyor.")) \(ask)"
        default: return tx("Should I do that?", tr: "Bunu yapayım mı?")
        }
    }

    private static func isNamed(_ e: ScreenElement) -> Bool { e.label.contains { $0.isLetter || $0.isNumber } }
    /// Its question mark would end ours.
    private static func brief(_ s: String) -> String {
        let one = Text.trimmed(Text.replace(s, "\\s+", " "))
        guard one.count > 110 else { return Text.withoutFinalMark(one) }
        return one.prefix(108).split(separator: " ").dropLast().joined(separator: " ") + "…"
    }

    static func which(_ all: [ScreenElement]) -> String {
        let n = all.map(name), isSame = Set(n.map(Text.folded)).count == 1
        guard isSame else { return "\(tx("Which one", tr: "Hangisi")): \(n.prefix(3).joined(separator: ", "))?" }
        guard all.count == 2 else { return tx("There are \(all.count) of “\(n[0])”. Which one?", tr: "Ekranda \(all.count) tane “\(n[0])” var. Hangisi?") }
        let isAbove = abs(all[0].frame.y - all[1].frame.y) > max(all[0].frame.height, 1) / 2
        return isAbove ? tx("Which “\(n[0])”, the top one or the bottom one?", tr: "Hangi “\(n[0])”, üstteki mi, alttaki mi?") : tx("Which “\(n[0])”, the left one or the right one?", tr: "Hangi “\(n[0])”, soldaki mi, sağdaki mi?")
    }

    // MARK: Afterwards

    /// From the screen after it, never from the hope that it worked.
    static func told(_ act: ScreenAct, _ before: ScreenState?, _ after: ScreenState) -> String {
        if let words = after.alert, words != before?.alert { return tx("The screen asks: “\(brief(words))”.", tr: "Ekranda “\(brief(words))” yazıyor.") }
        switch act {
        case .tap(let e), .hold(let e):
            if e.kind == .toggle {
                guard let now = again(e, in: after)?.value, now != e.value else { return tx("I pressed it.", tr: "Bastım.") }
                return "\(name(e)) \(now == "1" ? tx("is on.", tr: "açık.") : tx("is off.", tr: "kapalı."))"
            }
            return isOpen(e, before, after) ? "\(name(e)) \(tx("is open.", tr: "açık."))" : tx("I pressed it.", tr: "Bastım.")
        case .type(_, let f): return f?.isSecret == true ? tx("I filled it in.", tr: "Alanı doldurdum.") : tx("I typed it.", tr: "Yazdım.")
        case .scroll(let d, let isFar):
            guard isFar else { return tx("Scrolled.", tr: "Kaydırdım.") }
            return d == .down ? tx("This is the end.", tr: "En alttayız.") : d == .up ? tx("This is the top.", tr: "En üstteyiz.") : tx("Scrolled.", tr: "Kaydırdım.")
        case .back: return tx("I'm back.", tr: "Geri döndüm.")
        case .home: return after.path == nil ? tx("This is the home screen.", tr: "Ana ekrandayız.") : tx("This is the first page.", tr: "Ana sayfadayız.")
        case .look(let isDark): return isDark ? tx("It's dark now.", tr: "Karanlık görünümde.") : tx("It's light now.", tr: "Aydınlık görünümde.")
        case .turn(let isLandscape): return isLandscape ? tx("It's in landscape.", tr: "Yatay çevirdim.") : tx("It's upright.", tr: "Dik çevirdim.")
        case .layout(let isDesktop): return isDesktop ? tx("This is the desktop view.", tr: "Masaüstü görünümünde.") : tx("This is the phone view.", tr: "Telefon görünümünde.")
        case .restart: return after.path == nil ? tx("I restarted it.", tr: "Yeniden açtım.") : tx("I reloaded it.", tr: "Yeniledim.")
        case .key: return tx("I pressed it.", tr: "Bastım.")
        case .open: return tx("It's open.", tr: "Açıldı.")
        }
    }

    static func failed(_ p: ScreenProblem, _ act: ScreenAct) -> String {
        switch p {
        case .gone: tx("That's no longer on the screen.", tr: "O artık ekranda yok.")
        case .nothingHappened:
            switch act {
            case .scroll: tx("It doesn't go any further.", tr: "Daha fazla kaymıyor.")
            case .back: tx("There's nothing to go back to.", tr: "Geri gidecek bir yer yok.")
            case .look, .turn, .layout: tx("It already looks like that.", tr: "Zaten öyle.")
            default: tx("I pressed it. I can't see a change on the screen.", tr: "Bastım, ekranda bir değişiklik görünmüyor.")
            }
        case .notPossible: tx("That can't be done on this screen.", tr: "Bu ekranda bunu yapamıyorum.")
        case .broken: tx("I can't reach the screen right now.", tr: "Ekrana şu an erişemiyorum.")
        }
    }

    static var notFound: String { tx("I can't see anything like that.", tr: "Ekranda öyle bir şey göremiyorum.") }

    /// The place they went to shows its name, or the address has changed.
    private static func isOpen(_ e: ScreenElement, _ before: ScreenState?, _ after: ScreenState) -> Bool {
        let words = Text.words(e.label)
        guard e.kind != .field, !words.isEmpty, after.elements != before?.elements || after.path != before?.path else { return false }
        if Text.words(after.name) == words { return true }
        if e.kind == .tab { return true }
        return after.elements.contains { $0.kind == .text && Text.words($0.label) == words && $0.frame.y < after.height * 0.3 && before?.elements.contains($0) != true }
    }

    /// One line for the chat. What went into a password field is not in it.
    static func line(_ act: ScreenAct, on screen: ScreenState?) -> String {
        func to(_ e: ScreenElement) -> String { isNamed(e) ? "“\(wholeName(e))”" : screen.map { place(e, on: $0) } ?? thing(e) }
        func at(_ e: ScreenElement) -> String { isNamed(e) ? "“\(wholeName(e))”\(dative(wholeName(e)))" : "\(screen.map { place(e, on: $0) } ?? thing(e))\(dative(thing(e)))" }
        return switch act {
        case .tap(let e): tx("Pressed \(to(e)).", tr: "\(Text.withoutFinalMark(Text.asSentence(at(e)))) dokundum.")
        case .hold(let e): tx("Held \(to(e)).", tr: "\(Text.withoutFinalMark(Text.asSentence(at(e)))) uzun bastım.")
        case .type(_, let f?) where f.isSecret: tx("Filled in the password field.", tr: "Şifre alanını doldurdum.")
        case .type(let s, let f): f.map { tx("Typed “\(s.prefix(60))” into \(to($0)).", tr: "“\(name($0))” alanına “\(s.prefix(60))” yazdım.") } ?? tx("Typed “\(s.prefix(60))”.", tr: "“\(s.prefix(60))” yazdım.")
        case .scroll(let d, _): switch d {
            case .down: tx("Scrolled down.", tr: "Aşağı kaydırdım.")
            case .up: tx("Scrolled up.", tr: "Yukarı kaydırdım.")
            case .left: tx("Scrolled left.", tr: "Sola kaydırdım.")
            case .right: tx("Scrolled right.", tr: "Sağa kaydırdım.")
            }
        case .back: tx("Went back.", tr: "Geri döndüm.")
        case .home: tx("Went to the start.", tr: "Başlangıca döndüm.")
        case .look(let isDark): isDark ? tx("Switched to dark.", tr: "Karanlık görünüme geçtim.") : tx("Switched to light.", tr: "Aydınlık görünüme geçtim.")
        case .turn(let isLandscape): isLandscape ? tx("Turned to landscape.", tr: "Ekranı yan çevirdim.") : tx("Turned upright.", tr: "Ekranı dik çevirdim.")
        case .layout(let isDesktop): isDesktop ? tx("Switched to the desktop view.", tr: "Masaüstü görünümüne geçtim.") : tx("Switched to the phone view.", tr: "Telefon görünümüne geçtim.")
        case .restart: tx("Restarted it.", tr: "Yeniden açtım.")
        case .key(let k): tx("Pressed \(k).", tr: "\(k) tuşuna bastım.")
        case .open(let path): tx("Opened \(path).", tr: "\(path) adresini açtım.")
        }
    }

    /// "“Ayarlar”a", "“Kaydet”e", "“Ana Sayfa”ya".
    static func dative(_ s: String) -> String {
        let word = s.lowercased(with: Locale(identifier: "tr_TR")).filter { $0.isLetter || $0.isNumber }
        if let d = word.last, let n = d.wholeNumberValue { return ["a", "e", "ye", "e", "e", "e", "ya", "ye", "e", "a"][n] }
        guard let v = word.last(where: { "aeıioöuüâî".contains($0) }) else { return "e" }
        let a = "aıouâ".contains(v) ? "a" : "e"
        // "Market listesi"ne, "Tatil planı"na: several words that end like this belong together.
        if s.contains(" "), word.last == v, "ıiuü".contains(v) { return "n" + a }
        return word.last == v ? "y" + a : a
    }

    /// The same element on another screen: name, kind and place among its likes.
    static func again(_ e: ScreenElement, in s: ScreenState) -> ScreenElement? {
        func far(_ o: ScreenElement) -> Double { abs(o.frame.x - e.frame.x) + abs(o.frame.y - e.frame.y) }
        let all = s.elements.filter { $0.kind == e.kind && $0.label == e.label && $0.isInAlert == e.isInAlert && $0.isSecret == e.isSecret }
        let near = all.min { far($0) < far($1) }
        // Without a name only its place says that it is the same.
        return e.label.isEmpty ? near.flatMap { far($0) <= 20 ? $0 : nil } : near
    }
}
