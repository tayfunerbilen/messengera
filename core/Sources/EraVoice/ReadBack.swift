import Foundation

/// A read-back may name several dangerous things, and the answer only one of them: "silme işlemini onaylıyorum" after a deletion and a publication.
enum ReadBack {
    /// The dangers by their verbs, so that an answer and a read-back can be compared. On folded text.
    private static let verbs = [
        "\\b(sil(?!indir)|kaldir|temizl|bosalt|sifirl|resetl|ucur|dusur|(yok|imha) e[dt]|delet|remov|drop|eras|wip(e|ing)|truncat|purg|destroy|discard)\\w*",
        "\\b(yayi[nm]l|yayin(a|dan)\\b|publish|d[ei]ploy|canliya|prod(uction)?'?[ae]\\b|surum\\w*( d[ea])? (cik|al(?!an|t|di))|release)\\w*",
        "\\b(ode(?!v)|od(uyor|er)|satin al|iade|havale|eft\\b|para(yi)? (gonder|aktar|yatir)|purchas|buy\\b|refund|pay(ing|ment)?\\b|siparis\\w* ver|fatura\\w* kes)\\w*",
        "\\b(gonder|yoll|ilet|paylas|send|tweetl)\\w*|\\b(mail|e-?posta|sms|mesaj|tweet)\\w* at\\w*",
        "\\b(push|pus(la|h)|force|zorla)\\w*|\\bgecmis\\w* ez\\w*",
    ]
    private static func kinds(_ text: String) -> Set<Int> {
        let t = Text.folded(text)
        return Set(verbs.indices.filter { Text.matches(t, verbs[$0]) })
    }

    /// The one that the step does: in "ödeme tablosunu siliyorum" the last. The others only name its object.
    private static func main(_ step: String) -> Int? {
        let t = Text.folded(step)
        func last(_ pattern: String) -> String.Index? {
            var from = t.startIndex, found: String.Index?
            while let r = t.range(of: pattern, options: .regularExpression, range: from..<t.endIndex), !r.isEmpty { found = r.lowerBound; from = r.upperBound }
            return found
        }
        return verbs.indices.compactMap { i in last(verbs[i]).map { (i, $0) } }.max { $0.1 < $1.1 }?.0
    }

    /// "Yayınlamayı da onaylıyorum" adds a step that was left out.
    static func alsoNames(_ step: String, _ said: String) -> Bool {
        // The "hayır" answers "Yalnızca bunu mu".
        Text.matches(Text.folded(said), "\\bd[ea]\\b") && !kinds(step).isDisjoint(with: kinds(said))
            && !Lexicon.hasNegation(Text.replace(Text.folded(said), "^\\W*(hayir|yok)\\b", ""))
    }

    /// The words name a danger that was not read out. Publishing, sending and pushing pass for one another: "gönder gitsin yayına".
    static func addsDanger(_ said: String, to statement: String) -> Bool {
        func groups(_ t: String) -> Set<Int> { Set(kinds(t).map { [3, 4].contains($0) ? 1 : $0 }) }
        // "Evet, ilet" belongs to our own "Şunu iletiyorum".
        return !groups(Text.replace(Text.folded(said), "\\bilet\\w*", "")).isSubset(of: groups(statement))
    }

    static func isDangerous(_ step: String) -> Bool { WordRisk.actions(step) || Text.matches(Text.folded(step), "\\b(gizli|canli)\\b") }

    /// "Eski tabloyu silip yeni sürümü yayınlıyorum." → "Eski tabloyu siliyorum." and "Yeni sürümü yayınlıyorum."
    /// Only what has a danger of its own; "users ve invoices tablolarını siliyorum" stays one. `isOrder`: words to the session, "sil" instead of "siliyorum".
    static func steps(_ text: String, isOrder: Bool = false) -> [String] {
        let joint = "\\s*[,;]\\s+|\\s+(ve|ardından|sonra|and)\\s+|(?<=\\w{2,20}[ıiuü]p)\\s+"
        return Text.sentences(text).flatMap { sentence -> [String] in
            var s = sentence
            // "Planda şunlar da var: …" only leads up to them.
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
        let plain: Set<String> = ["onayl", "evet", "tamam", "sadec", "yalni", "islem", "istiy", "bunla", "bunu", "sunu", "izin", "veriy", "lutfe", "olur", "kabul", "ediyo", "icin", "tabii", "aynen", "kesin", "elbet"]
        return Set(Text.words(text).filter { $0.count >= 4 && kinds($0).isEmpty }.map { String($0.prefix(5)) }).subtracting(plain)
    }

    /// The sentences of the session that name a danger the statement leaves out.
    static func missing(in statement: String, from sentences: [String]) -> [String] {
        let known = kinds(statement), about = names(statement), risky = sentences.filter(WordRisk.actions), all = risky.map(names)
        return risky.indices.filter { i in
            guard kinds(risky[i]).isSubset(of: known), all[i].isEmpty || !all[i].isDisjoint(with: about) else { return true }
            // "Fatura tablosunu sileceğim. Müşteri tablosunu da sileceğim.": the same word, but not the same table.
            let others = all.indices.filter { $0 != i && kinds(risky[$0]) == kinds(risky[i]) }
            let own = all[i].subtracting(others.flatMap { all[$0] })
            return !own.isEmpty && own.isDisjoint(with: about) && others.contains { !all[$0].subtracting(all[i]).isDisjoint(with: about) }
        }.map { risky[$0] }
    }

    /// "Yalnızca silmeyi onaylıyorum" is a yes to that part. The word alone would count as a change of what was asked.
    static func withoutOnly(_ said: String) -> String { Text.replace(said, "(?i)\\b(sadece|yaln[ıi]zca|yaln[ıi]z)\\b", "") }
}
