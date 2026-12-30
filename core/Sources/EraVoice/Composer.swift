import EraCore
import Foundation

/// Every sentence of a call that does not come from the model.
struct Composer: Sendable {
    let request: EraRequest
    /// What the session wrote earlier in the same turn.
    var written = ""

    // MARK: Opening

    /// Greeting, situation, images, question. Commands and plans stand in the chat and are only described here.
    func opening(greets: Bool = true) -> String {
        var parts = greets ? ["Merhaba."] : []
        let summary = Text.asSentence(Text.speakable(request.summary, limit: 500))
        switch request.kind {
        case .permission:
            let actions = ActionDescriber.actions(tool: request.toolName, detail: request.detail)
            if !actions.isEmpty { parts.append(Text.asSentence(ActionDescriber.wish(actions))) }
            if !isRepeated(summary, in: request.detail ?? "") { parts.append(summary) }
        case .plan:
            parts.append(contentsOf: ["Bir plan hazırladım.", summary, "Planın tamamı sohbette."])
        case .question:
            let count = request.questions.count
            parts.append(!summary.isEmpty ? summary : count > 1 ? "\(count) sorum var." : "Bir sorum var.")
        case .talk: return greets ? request.prompt : "Başka bir şey var mı?"
        case .stopped, .call:
            parts.append(withoutQuestion(summary))
        }
        parts.append(images())
        parts.append(request.kind == .question && !request.questions.isEmpty ? question(0) : question())
        return join(parts)
    }

    private func images() -> String {
        let all = request.attachments, images = all.filter { $0.kind == .image }
        guard let first = all.first else { return "" }
        guard all.count > 1 else {
            return switch first.kind {
            case .image: "Fotoğrafı sohbete ekledim."
            case .video: "Videoyu sohbete ekledim."
            case .audio: "Ses kaydını sohbete ekledim."
            case .file: "Dosyayı sohbete ekledim."
            }
        }
        let added = "Sohbete \(all.summary) ekledim."
        return images.count > 1 ? "\(added) Birinden söz ederken numarasını söyle, örneğin \(images[1].number) numaralı fotoğraf." : added
    }

    /// The question is asked right after the summary, which often ends with it.
    private func withoutQuestion(_ summary: String) -> String {
        let question = Text.asSentence(Text.speakable(request.prompt, limit: 400))
        return summary.hasSuffix(question) ? Text.trimmed(String(summary.dropLast(question.count))) : summary
    }

    /// Do not say the same thing twice.
    private func isRepeated(_ s: String, in other: String) -> Bool {
        let a = Text.words(s).joined(separator: " ")
        return !a.isEmpty && Text.words(other).joined(separator: " ").contains(a)
    }

    // MARK: Questions

    /// The request's own question, for every kind except `question`.
    func question() -> String {
        switch request.kind {
        case .permission: return "İzin veriyor musun?"
        case .plan: return "Planı onaylıyor musun?"
        default: break
        }
        let spoken = Text.speakable(request.prompt, limit: 400)
        let prompt = spoken.isEmpty ? "Ne yapmamı istersin?" : Text.asSentence(spoken)
        return join([prompt, options(request.choices, multiple: false)])
    }

    /// The whole prompt is spoken in the opening. Of a longer one the phone reads only the beginning.
    var asksAll: Bool { Text.speakable(request.prompt, limit: 400) == Text.speakable(request.prompt, limit: .max) }

    /// Question number `i` of an AskUserQuestion.
    func question(_ i: Int) -> String {
        let q = request.questions[i]
        let lead = request.questions.count > 1 ? "\(Self.ordinal(i + 1)) soru:" : ""
        return join([lead, Text.asSentence(Text.speakable(q.id, limit: 400)), options(q.choices, multiple: q.allowsMultiple)])
    }

    private func options(_ choices: [Choice], multiple: Bool) -> String {
        guard !choices.isEmpty else { return "" }
        guard choices.count <= 5 else { return "\(request.hasButtons ? "Ekranda" : "Sohbette") \(choices.count) seçenek var." }
        let list = choices.enumerated().map { "\(Self.ordinal($0.offset + 1)), \(label($0.element))." }.joined(separator: " ")
        return "Seçenekler: \(list)" + (multiple ? " Birden fazlasını seçebilirsin." : "")
    }

    func label(_ c: Choice) -> String { Text.withoutFinalMark(Text.speakable(c.label, limit: 120)) }

    static func ordinal(_ n: Int) -> String {
        let names = ["Birinci", "İkinci", "Üçüncü", "Dördüncü", "Beşinci", "Altıncı"]
        return names.indices.contains(n - 1) ? names[n - 1] : "\(n)."
    }

    /// True when a bare "evet" can only mean one thing.
    var isPlainYesNo: Bool {
        if request.kind == .permission || request.kind == .plan { return true }
        guard request.kind != .question, request.choices.isEmpty else { return false }
        let t = Text.folded(Text.speakable(request.prompt, limit: 400))
        guard t.filter({ $0 == "?" }).count == 1, !Text.matches(t, "\\b(yoksa|veya|ya da|hangi\\w*|ne|nasil|nerede|kac|kim|or|which|what|how)\\b") else { return false }
        // Not "göndermeyeyim mi?": yes would be ambiguous there.
        if Text.matches(t, "\\w+(mayayim|meyeyim|mayalim|meyelim|masin|mesin|miyor|muyor)\\w* m[iu]") { return false }
        let particles = t.ranges(of: #/\bm[iu](yim|yiz|sin|siniz)?\b/#).count
        return particles == 1 || (particles == 0 && Text.matches(t, "^(.*[.:] )?(should|shall|can|may|do|is|are|ok)\\b"))
    }

    // MARK: Read-backs

    /// What a yes would start, without the closing question. Built from the request, never by the model.
    func approval() -> String {
        switch request.kind {
        case .permission:
            let actions = ActionDescriber.actions(tool: request.toolName, detail: request.detail)
            return Text.asSentence(actions.isEmpty ? "\(name()) için izin veriyorsun" : ActionDescriber.permission(actions))
        case .plan: return "Planı onaylıyorsun, ben de uygulamaya başlıyorum."
        default:
            // A yes covers every question of the prompt, so each one is read back, also what the opening left out.
            let questions = Text.sentences(Text.speakable(request.prompt, limit: .max)).filter { $0.hasSuffix("?") }
            let statements = questions.compactMap { Self.statement(from: $0) }
            return statements.isEmpty ? "\(name()) için onay veriyorsun." : join(statements)
        }
    }

    /// The same for a yes that starts something risky: never only "what I wrote", but what that was.
    func riskyApproval() -> String {
        let approval = approval(), own = sentences("\(request.detail ?? "")\n\(request.summary)")
        switch request.kind {
        case .permission:
            return ActionDescriber.hidesDanger(tool: request.toolName, detail: request.detail) ? "\(approval) Bu işlem geri alınamayabilir, tamamı sohbette." : approval
        case .plan:
            let steps = own.filter(WordRisk.actions)
            return join([approval, steps.isEmpty ? "" : "Planda şunlar da var: \(listed(steps))"])
        case .stopped, .call:
            guard request.choices.isEmpty, !WordRisk.actions(approval) else { return approval }
            // The question hides what is dangerous, so the sentences that say it are read out.
            var about = own.filter(WordRisk.actions)
            if about.isEmpty { about = sentences(written).filter(WordRisk.actions) }
            if about.isEmpty, !WordRisk.nouns(approval) { about = own.filter(WordRisk.nouns) }
            if !about.isEmpty { return join([namesNothing ? "" : approval, "Şunun için onay veriyorsun: \(listed(about))"]) }
            // "Teklif maili hazır. Göndereyim mi?": only together they say it. What matters stands right before the question.
            let everything = "\(request.prompt)\n\(own.joined(separator: " "))"
            let isVerbOnly = WordRisk.sendsWhatWasDescribed(prompt: request.prompt, everything: everything) || WordRisk.clearsWhatWasDescribed(everything)
            guard namesNothing || isVerbOnly else { return approval }
            var last = ""
            for s in own.reversed() where last.isEmpty || last.count + s.count < 350 { last = join([s, last]) }
            guard !last.isEmpty else { return approval }
            let verb = isVerbOnly ? Self.statement(from: request.prompt, bareVerb: true) : nil
            return join(["Şunun için onay veriyorsun: \(last)", verb ?? ""])
        case .question, .talk: return approval
        }
    }

    /// What the model says a yes starts, and every danger in the text of the session that it leaves out.
    func complete(_ statement: String) -> String {
        guard request.kind != .talk else { return statement }
        let missing = ReadBack.missing(in: statement, from: sentences("\(request.detail ?? "")\n\(request.summary)\n\(written)") + (approval().contains("”") ? [] : [approval()]))
        return missing.isEmpty ? statement : join([statement, "Şunlar da var: \(listed(missing))"])
    }

    /// The single things that a read-back asks leave for.
    func steps(_ statement: String) -> [String] {
        request.kind == .permission ? ActionDescriber.actions(tool: request.toolName, detail: request.detail) : ReadBack.steps(statement)
    }

    /// Without the question itself, and nothing twice.
    private func sentences(_ text: String) -> [String] {
        var seen = Set(Text.sentences(Text.speakable(request.prompt, limit: .max)).map(Text.words))
        return Text.sentences(Text.speakable(text, limit: .max)).filter { seen.insert(Text.words($0)).inserted }.map(Text.asSentence)
    }

    /// As much as one can listen to. Nothing risky is left out without a word.
    private func listed(_ steps: [String]) -> String {
        var kept = "", rest = 0
        for s in steps { if kept.isEmpty || kept.count + s.count < 350 { kept = join([kept, s]) } else { rest += 1 } }
        guard rest > 0 else { return kept }
        return "\(kept) \(rest) riskli adım daha var, " + (request.kind.isChat ? "onları ayrıca sorarım." : "tamamı sohbette.")
    }

    /// "Devam edeyim mi?" says nothing about what would happen.
    var namesNothing: Bool { Text.sentences(Text.speakable(request.prompt, limit: .max)).filter { $0.hasSuffix("?") }.allSatisfy { Self.statement(from: $0) == nil } }

    /// Short name of the matter when the question itself names nothing ("Onaylıyor musun?").
    private func name() -> String {
        // The title of a stopped turn only says that it waits.
        if request.kind == .stopped { return "Son mesajımda yazdıklarım" }
        let title = Text.withoutFinalMark(Text.speakable(request.title, limit: 120))
        if !title.isEmpty { return "“\(title)”" }
        let first = Text.sentences(Text.speakable(request.summary, limit: 200)).first ?? ""
        return first.isEmpty ? "sorduğum işlem" : "“\(Text.withoutFinalMark(first))”"
    }

    /// "Formu Ahmet Bey'e göndereyim mi?" → "Formu Ahmet Bey'e gönderiyorum."
    /// Anything it cannot turn around safely is quoted. Nil when the question does not name an action, unless the bare verb will do.
    static func statement(from prompt: String, bareVerb: Bool = false) -> String? {
        guard let question = Text.sentences(prompt).last(where: { $0.hasSuffix("?") }) else { return nil }
        let body = Text.withoutFinalMark(question)
        let empty: Set<String> = [
            "onayliyor", "onayla", "onay", "veriyor", "izin", "musun", "misin", "mi", "mu", "devam", "edeyim", "ister", "uygun", "tamam", "bunu", "bu", "sen", "senin", "icin", "sana", "olur", "ne", "dersin",
            "var", "peki", "simdi", "yapayim", "baslayayim", "gondereyim", "kabul", "ediyor", "gecelim", "nasil", "edelim", "yapalim", "ilerleyeyim", "ilerleyelim", "bana", "do", "you", "approve", "ok", "should", "i", "continue", "proceed", "can",
        ]
        guard bareVerb || Text.words(body).contains(where: { !empty.contains($0) }) else { return nil }
        if let m = body.firstMatch(of: /^(.*?)(\S+?)([ae])y[ıi]m m[ıi]$/.ignoresCase()) {
            // Two verbs or a negated one: quoting is clearer than bending.
            let rest = Text.folded(String(m.1))
            if let verb = present(String(m.2)), !Text.matches(rest, "\\b(eyim|ayim|yoksa|mi)\\b"), !Text.matches(Text.folded(String(m.2)), "m[ae]y$") {
                return Text.asSentence(String(m.1) + verb)
            }
        }
        if let m = body.firstMatch(of: /^(.+?)yor musun$/.ignoresCase()) { return Text.asSentence(String(m.1) + "yorsun") }
        return "“\(body)?” soruma olumlu cevap veriyorsun."
    }

    /// gönder → gönderiyorum, başlay → başlıyorum, sil → siliyorum.
    static func present(_ optativeStem: String) -> String? {
        var stem = optativeStem
        let vowels = "aeıioöuüAEIİOÖUÜ"
        // The y in "başla-y-ayım" only joins two vowels; in "koy", "say" it belongs to the verb.
        if stem.hasSuffix("y"), stem.count > 3 || ["diy", "yiy"].contains(stem.lowercased()) { stem.removeLast() }
        guard let last = stem.lastIndex(where: { vowels.contains($0) }) else { return nil }
        let endsInVowel = stem.index(after: last) == stem.endIndex
        let high: (Character) -> String = { c in
            switch c { case "a", "ı", "A", "I": "ı"; case "e", "i", "E", "İ": "i"; case "o", "u", "O", "U": "u"; default: "ü" }
        }
        guard endsInVowel else { return stem + high(stem[last]) + "yorum" }
        if "ıiuüIİUÜ".contains(stem[last]) { return stem + "yorum" }
        let short = String(stem[..<last])
        // başla → başlıyor, but söyle → söylüyor: the vowel before decides.
        let before = short.last { vowels.contains($0) } ?? stem[last]
        return short + high(before) + "yorum"
    }

    // MARK: Small helpers

    private func join(_ parts: [String]) -> String { parts.map(Text.trimmed).filter { !$0.isEmpty }.joined(separator: " ") }
}
