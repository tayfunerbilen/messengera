import EraCore
import Foundation

/// A read-back may name several dangerous things, and the answer only one of them: "I approve the deletion" after a deletion and a publication.
enum ReadBack {
    /// The dangers by their verbs, so that an answer and a read-back can be compared. On folded text.
    private static let verbs = [
        "\\b(sil(?!indir)|kaldir|temizl|bosalt|sifirl|resetl|ucur|dusur|(yok|imha) e[dt]|delet|remov|drop|eras|wip(e|ing)|truncat|purg|destroy|discard)\\w*",
        "\\b(yayi[nm]l|yayin(a|dan)\\b|publish|d[ei]ploy|canliya|prod(uction)?'?[ae]\\b|surum\\w*( d[ea])? (cik|al(?!an|t|di))|release)\\w*",
        "\\b(ode(?!v)|od(uyor|er)|satin al|iade|havale|eft\\b|para(yi)? (gonder|aktar|yatir)|purchas|buy\\b|refund|pay(ing|ment)?\\b|siparis\\w* ver|fatura\\w* kes)\\w*",
        "\\b(gonder|yoll|ilet|paylas|send|tweetl)\\w*|\\b(mail|e-?posta|sms|mesaj|tweet)\\w* at\\w*",
        "\\b(push|pus(la|h)|force|zorla)\\w*|\\bgecmis\\w* ez\\w*",
    ]
    private static let englishVerbs = [
        "\\b((clear|empty|reset|terminat|destr|wip)(ing|s|ed|oy|oying|e|es|ting)?|cleaning up|clean up|discard\\w*|get(ting)? rid of|nuke|trash|shut(ting)? down|tak(e|ing) down)\\b",
        "\\b(go(ing)? live|ship(ping|s|ped)?|roll(ing)? out|launch\\w*|(to|in) (prod|production)|make (it|this|them) public|mak(e|ing) [\\w ]{1,30} public)\\b",
        "\\b(pay|paid|charg(e|ing)|spend(ing)?|subscrib(e|ing)|transfer\\w* (the )?(money|funds)|orders? (the|a|it))\\b",
        "\\b((e-?mail|mail|post|shar|forward|messag|text)(ing|e)?|messag(e|ing)) (it|them|this|that|him|her|the|an?|your|our|everyone|to)\\b|\\b(send|sent|sharing|share|posting|forwarding|emailing)\\b",
        "\\boverwrit\\w*|\\brewrit\\w* (the )?(git )?history",
    ]
    private static func pattern(_ i: Int) -> String { Language.current == .en ? "\(verbs[i])|\(englishVerbs[i])" : verbs[i] }

    private static func kinds(_ text: String) -> Set<Int> {
        let t = Text.folded(text)
        return Set(verbs.indices.filter { Text.matches(t, pattern($0)) })
    }

    /// The one that the step does: in Turkish the last, as in "ödeme tablosunu siliyorum". The others only name its object.
    private static func main(_ step: String) -> Int? {
        let t = Text.folded(step)
        // English says it first: "I'll delete the payments table."
        if Lexicon.isEnglish(step) { return verbs.indices.compactMap { i in t.range(of: pattern(i), options: .regularExpression).map { (i, $0.lowerBound) } }.min { $0.1 < $1.1 }?.0 }
        func last(_ pattern: String) -> String.Index? {
            var from = t.startIndex, found: String.Index?
            while let r = t.range(of: pattern, options: .regularExpression, range: from..<t.endIndex), !r.isEmpty { found = r.lowerBound; from = r.upperBound }
            return found
        }
        return verbs.indices.compactMap { i in last(pattern(i)).map { (i, $0) } }.max { $0.1 < $1.1 }?.0
    }

    /// "I approve the release too" adds a step that was left out.
    static func alsoNames(_ step: String, _ said: String) -> Bool {
        if Lexicon.isEnglish(said) { return Text.matches(Text.folded(said), "\\b(too|also|as well|and)\\b") && !kinds(step).isDisjoint(with: kinds(said)) && !Lexicon.hasNegation(Text.replace(Text.folded(said), "^\\W*(no|nope|nah)\\b", "")) }
        // The "no" answers "Do you approve only this?".
        return Text.matches(Text.folded(said), "\\bd[ea]\\b") && !kinds(step).isDisjoint(with: kinds(said))
            && !Lexicon.hasNegation(Text.replace(Text.folded(said), "^\\W*(hayir|yok)\\b", ""))
    }

    /// The words name a danger that was not read out. Publishing, sending and pushing pass for one another: "push it live".
    static func addsDanger(_ said: String, to statement: String) -> Bool {
        func groups(_ t: String) -> Set<Int> { Set(kinds(t).map { [3, 4].contains($0) ? 1 : $0 }) }
        // "Evet, ilet" (pass it on) belongs to our own "Şunu iletiyorum".
        return !groups(Text.replace(Text.folded(said), "\\bilet\\w*", "")).isSubset(of: groups(statement))
    }

    static func isDangerous(_ step: String) -> Bool { WordRisk.actions(step) || Text.matches(Text.folded(step), tx("\\b(gizli|canli|secret|secrets|live|production)\\b", tr: "\\b(gizli|canli)\\b")) }

    /// "I'll delete the old table and deploy the new version." → "I'll delete the old table." and "I'll deploy the new version."
    /// Only what has a danger of its own; "I'll delete the users and invoices tables" stays one. `isOrder`: words to the session, "delete it" instead of "I'll delete it".
    static func steps(_ text: String, isOrder: Bool = false) -> [String] {
        if Lexicon.isEnglish(text) { return Text.sentences(text).flatMap { englishSteps($0, isOrder) } }
        let joint = "\\s*[,;]\\s+|\\s+(ve|ardından|sonra|and)\\s+|(?<=\\w{2,20}[ıiuü]p)\\s+"
        return Text.sentences(text).flatMap { sentence -> [String] in
            var s = sentence
            // "The plan also has this: …" only leads up to them.
            if let colon = s.range(of: ": "), kinds(String(s[..<colon.lowerBound])).isEmpty { s = String(s[colon.upperBound...]) }
            // Every second part is what stood between two others.
            let parts = Text.replace(s, joint, "\u{1}$0\u{1}").components(separatedBy: "\u{1}")
            var out: [String] = [], current = ""
            for (i, part) in parts.enumerated() {
                if i % 2 == 0 { current += part } else if !current.isEmpty { current += part }
                guard i % 2 == 0, !kinds(part).isEmpty else { continue }
                out.append(current)
                current = ""
            }
            return out.map { Text.asSentence(finite($0, isOrder)) }
        }
    }

    /// "I'll delete the old table and publish the new version." → "I'll delete the old table." and "I'll publish the new version."
    /// A step begins with its verb, so "users and invoices tables" and "and the deploy key" stay with the verb before them.
    private static func englishSteps(_ sentence: String, _ isOrder: Bool) -> [String] {
        var s = sentence
        if let colon = s.range(of: ": "), kinds(String(s[..<colon.lowerBound])).isEmpty { s = String(s[colon.upperBound...]) }
        let lead = (s.firstMatch(of: /^(I'll|I’ll|I will|I'm going to|We'll|Let me|You're letting me)( also)?[ ]/.ignoresCase()).map { String($0.1) }) ?? ""
        let parts = Text.replace(s, "(\\s*[,;]\\s+((and then|and|then)\\s+)?|\\s+(and then|and|then)\\s+)", "\u{1}$0\u{1}").components(separatedBy: "\u{1}")
        var out: [String] = []
        for i in stride(from: 0, to: parts.count, by: 2) {
            let part = parts[i], first = Text.replace(Text.folded(part), "^\\W*(also |then |i'll |i will |we'll |please )*", "")
            let begins = verbs.indices.contains { Text.matches(first, "^(\(pattern($0)))") }
            if out.isEmpty || begins && !kinds(out.last!).isEmpty { out.append(part) } else { out[out.count - 1] += parts[i - 1] + part }
        }
        return out.filter { !kinds($0).isEmpty }.map { part in
            let bare = Text.replace(part, "(?i)^\\s*(also )?(I'll|I’ll|I will|I'm going to|We'll|Let me|You're letting me|please)( also)? ", "")
            return Text.asSentence(isOrder || lead.isEmpty ? bare : "\(lead) \(bare)")
        }
    }

    /// "Eski tabloyu silip" → "Eski tabloyu siliyorum"
    private static func finite(_ clause: String, _ isOrder: Bool) -> String {
        guard let m = Text.withoutFinalMark(clause).wholeMatch(of: /(.*?)(\w{2,}?)[ıiuü]p/) else { return clause }
        let stem = String(m.2)
        if !isOrder { return Composer.present(stem).map { m.1 + $0 } ?? clause }
        return m.1 + (["ed": "et", "gid": "git"][stem] ?? (stem.count > 3 && stem.hasSuffix("y") ? String(stem.dropLast()) : stem))
    }

    /// The steps that the user named and those they did not. Nil when their yes is for everything: they named nothing of it, or all that is dangerous.
    static func divide(_ steps: [String], by said: String) -> (yes: [String], rest: [String])? {
        guard steps.filter(isDangerous).count > 1 || steps.count > 1 && steps.contains(where: isDangerous) else { return nil }
        let words = names(said), all = kinds(said)
        // What only one step mentions tells it from the others: "fatura tablosunu".
        let own = steps.indices.filter { i in
            let others = steps.indices.filter { $0 != i }.flatMap { names(steps[$0]) }
            return names(steps[i]).contains { words.contains($0) && !others.contains($0) }
        }
        var named = Set(all.isEmpty ? own : [])
        for kind in all {
            let doing = steps.indices.filter { main(steps[$0]) == kind }
            let same = doing.isEmpty ? steps.indices.filter { kinds(steps[$0]).contains(kind) } : doing
            let meant = same.filter(own.contains)
            named.formUnion(meant.isEmpty ? same : meant)
        }
        guard !named.isEmpty, steps.indices.contains(where: { !named.contains($0) && isDangerous(steps[$0]) }) else { return nil }
        return (steps.indices.filter(named.contains).map { steps[$0] }, steps.indices.filter { !named.contains($0) }.map { steps[$0] })
    }

    /// The beginnings of the longer words, whatever their endings, without those that only say yes.
    private static func names(_ text: String) -> Set<String> {
        let plain = Set(["onayl", "evet", "tamam", "sadec", "yalni", "islem", "istiy", "bunla", "bunu", "sunu", "izin", "veriy", "lutfe", "olur", "kabul", "ediyo", "icin", "tabii", "aynen", "kesin", "elbet"])
            .union(Language.current == .en ? ["appro", "yeah", "sure", "okay", "only", "just", "that", "that'", "this", "these", "those", "them", "thing", "part", "want", "with", "from", "into", "then", "allow", "agree", "confi", "defin", "absol", "going", "letti", "your", "you'r", "also", "pleas", "ahead", "the", "step", "right", "fine", "good", "now", "have", "does", "don't", "will"] : [])
        return Set(Text.words(text).filter { $0.count >= 4 && kinds($0).isEmpty }.map { String($0.prefix(5)) }).subtracting(plain)
    }

    /// The sentences of the session that name a danger the statement leaves out.
    static func missing(in statement: String, from sentences: [String]) -> [String] {
        let known = kinds(statement), about = names(statement), risky = sentences.filter(WordRisk.actions), all = risky.map(names)
        return risky.indices.filter { i in
            // The session may write in another language than the call: then the names cannot be compared, and more than one of a kind has to be read out.
            if Language.current == .en, Text.language(of: risky[i]) == .tr, kinds(risky[i]).isSubset(of: known) { return risky.filter { !kinds($0).isDisjoint(with: kinds(risky[i])) }.count > 1 }
            guard kinds(risky[i]).isSubset(of: known), all[i].isEmpty || !all[i].isDisjoint(with: about) else { return true }
            // "I'll delete the invoice table. I'll also delete the customer table.": the same word, but not the same table.
            let others = all.indices.filter { $0 != i && kinds(risky[$0]) == kinds(risky[i]) }
            let own = all[i].subtracting(others.flatMap { all[$0] })
            return !own.isEmpty && own.isDisjoint(with: about) && others.contains { !all[$0].subtracting(all[i]).isDisjoint(with: about) }
        }.map { risky[$0] }
    }

    /// "I approve only the deletion" is a yes to that part. The word alone would count as a change of what was asked.
    static func withoutOnly(_ said: String) -> String {
        Text.replace(said, tx("(?i)\\b(only|just|nothing else|nothing more|sadece|yaln[ıi]zca|yaln[ıi]z)\\b", tr: "(?i)\\b(sadece|yaln[ıi]zca|yaln[ıi]z)\\b"), "")
    }
}
