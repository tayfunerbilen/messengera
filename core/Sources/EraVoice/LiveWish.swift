import EraCore
import Foundation

/// What of the session's work the user can see live in this call.
public struct LiveView: Sendable, Hashable {
    /// What would be shown, or is: "iPhone 17 Pro".
    public var name: String?
    /// It is on the phone, or on its way there.
    public var isShown: Bool
    /// Why nothing can be shown, as something that can be said.
    public var problem: String?
    /// What the session does at this moment, also without a picture. Nil: nothing.
    public var doing: String?
    public init(name: String? = nil, isShown: Bool = false, problem: String? = nil) { self.name = name; self.isShown = isShown; self.problem = problem }

    /// Said when the picture is about to come.
    public static var opens: String { tx("Opening it.", tr: "Açıyorum.") }
}

/// The user wants to see what the session builds, or not any more. Only short sentences that say nothing else, as in `YesNo`; the rest is for the interpreter.
enum LiveWish {
    /// True: show it. False: take it away. `hasImages`: "the picture" may be one of those that came with the request.
    static func match(_ s: String, hasImages: Bool = false) -> Bool? {
        let words = Text.words(s)
        guard (2...9).contains(words.count) else { return nil }
        // Around the wish, and between its words.
        let isEnglish = Lexicon.isEnglish(s), around = isEnglish ? englishAround : turkishAround
        let text = words.filter { !around.contains($0) }.joined(separator: " ")
        func says(_ patterns: [String]) -> Bool { patterns.contains { Text.matches(text, "^(\($0))$") } }
        if says(isEnglish ? englishHide : turkishHide) { return false }
        guard says(isEnglish ? englishShow : turkishShow) else { return nil }
        return hasImages && !Text.matches(text, "\\b(\(simulator)|canli|live)") ? nil : true
    }

    /// "Show me that screen" is said by somebody who wants to look now. A bare "Show the app" may as well answer "What should happen after a tap?".
    static func isForNow(_ s: String) -> Bool {
        let words = Text.words(s)
        return Lexicon.isEnglish(s) ? words.contains { ["me", "my", "i", "now", "live", "picture", "video", "simulator"].contains($0) }
            : words.contains { ["su", "sunu", "bu", "bunu", "bana", "bir", "bi", "simdi", "hadi", "haydi", "bakayim"].contains($0) || Text.matches($0, "^(canli|goruntu|telefon|gore(yim|lim|bil)|gormek|izle|\(simulator))") }
    }

    /// Too much for `match`, but it may hold such a wish.
    static func isMentioned(in s: String) -> Bool {
        Text.matches(Text.folded(s), "\\b(ekran|goruntu|uygulama|canli|\(simulator)|screen|picture|video|app\\b|live)")
            && Text.matches(Text.folded(s), "\\b(goster|goreyim|gorelim|gormek|gorebil|izle|ac\\b|acar|acab|acsana|kapat|sesli|show|see|open|turn|close|hide|stop)")
    }

    private static let simulator = "s[iu]m[iu]lat[oe]r|em[iu]lat[oe]r"

    // No "evet" and no "tamam": beside a wish they may answer what was asked.
    private static let turkishAround: Set<String> = ["bana", "bir", "bi", "su", "bu", "sunu", "hadi", "haydi", "simdi", "lutfen", "ya", "peki", "claude", "telefonda", "telefondan", "telefonuma", "tekrar", "yine", "artik", "da", "de", "bakayim", "olarak", "hemen", "oradan"]
    private static let what = "(canli )?(ekrani|goruntuyu|uygulamayi|yayini|(\(simulator))u?)"
    private static let shows = "(goster(in|sene|iver|ir misin|ebilir misin|ir misiniz)?|goreyim|gorelim|gorebilir miyim|gorebilir miyiz|gormek ist(iyorum|erim)|izleyeyim|izlemek ist(iyorum|erim))"
    /// "Open the app" may be work, "open the picture" is not.
    private static let opens = "ac(sana|iver|ar misin|abilir misin|alim)?"
    private static let turkishShow = [
        "\(what) \(shows)", "\(shows) \(what)", "canli (\(shows)|izleyeyim|izleyelim)", "(canli )?(ekrani|goruntuyu|yayini) \(opens)", "\(opens) (canli )?(ekrani|goruntuyu|yayini)",
        "goruntuluye (gec|gecelim|gecer misin|gecebilir misin|gecebilir miyiz)",
    ]
    private static let turkishHide = [
        "(canli )?(ekrani|goruntuyu|yayini) (kapat(sana|iver|ir misin|abilir misin|abilirsin|alim)?|gosterme)", "kapat (canli )?(ekrani|goruntuyu|yayini)",
        "(sadece |yalnizca )?(sesli|sesle) (devam (et|edelim|edebiliriz|edebilir miyiz)|konusalim)", "(sesliye|sese) (don|donelim|gec|gecelim)", "goruntuye gerek (yok|kalmadi)",
    ]

    private static let englishAround: Set<String> = ["please", "now", "just", "claude", "hey", "so", "again", "quickly", "for", "a", "second", "then", "on", "my", "phone", "can", "could", "you", "would"]
    private static let thing = "(the|your|that|this) (live )?(screen|simulator|app|picture|video|view)( live)?"
    private static let englishShow = [
        "show me \(thing)", "show \(thing)", "(let me|i|i want to|i wanna|i'd like to) see \(thing)", "show (me )?(it|that) live", "(open|turn|switch) (the )?(live )?(picture|video|view)", "turn (the )?(live )?(picture|video) on",
        "switch to video", "let me see it live",
    ]
    private static let englishHide = [
        "(turn off|close|hide|stop|stop showing) (the |that )?(live )?(screen|picture|video|view)", "turn (the )?(live )?(screen|picture|video) off", "(let's )?(continue|go|keep going|carry) (with |by )?(voice|audio)( only)?", "(voice|audio) only",
        "(let's )?(go back|switch|switch back) to (voice|audio)( only)?",
    ]
}
