import EraCore
import EraVoice
import Foundation

/// Every form of a text. What is stored or on its way may be older than the last change of the language.
func inEveryLanguage(_ text: @autoclosure () -> String) -> [String] { Language.allCases.map { l in Language.$override.withValue(l) { text() } } }

/// Fills in what the caller left out, so the phone always has something to show and ask.
/// A missing summary stays empty: "Sana bir sorum var" would only take up room above the question. `Composer` says what a call needs.
struct RequestTexts {
    var title: String
    var summary: String
    var prompt: String
    var detail: String?
    var newDetail: String?

    static let maxDetail = 30_000
    static var waits: String { tx("Waiting for your answer", tr: "Cevabını bekliyor") }
    /// Also when it was written before the language changed, or by a plugin that has not heard of the change yet.
    static func isWaits(_ title: String) -> Bool { inEveryLanguage(waits).contains(title) }

    init(_ i: RequestInput, sessionName: String) {
        func given(_ s: String?) -> String? {
            let t = s?.trimmingCharacters(in: .whitespacesAndNewlines)
            return t?.isEmpty == false ? t : nil
        }
        let tool = Self.toolTexts(i.toolName, i.toolInput, detail: given(i.detail))
        let question = i.questions?.first?.id
        let defaults: (title: String, prompt: String)
        switch i.kind {
        case .call: defaults = (Self.waits, tx("How should I go on?", tr: "Nasıl devam edeyim?"))
        case .permission: defaults = (tool.title, tx("Do you allow it?", tr: "İzin veriyor musun?"))
        case .question:
            let n = i.questions?.count ?? 0
            defaults = (n > 1 ? tx("\(n) questions", tr: "\(n) soru") : tx("Question", tr: "Soru"), question ?? tx("Which one do you prefer?", tr: "Hangisini tercih edersin?"))
        case .plan: defaults = (tx("Plan approval", tr: "Plan onayı"), tx("Do you approve this plan?", tr: "Bu planı onaylıyor musun?"))
        case .stopped, .talk: defaults = (Self.waits, given(i.detail).flatMap(Self.lastQuestion) ?? tx("How should I go on?", tr: "Nasıl devam edeyim?"))
        }
        title = Self.cut(given(i.title) ?? defaults.title, 120)
        prompt = Self.cut(given(i.prompt) ?? defaults.prompt, 2_000)
        summary = Self.cut(given(i.summary) ?? (i.kind == .permission ? tool.summary : ""), 4_000)
        newDetail = i.newDetail.map { Self.cut($0.trimmingCharacters(in: .whitespacesAndNewlines), Self.maxDetail) }
        detail = tool.detail.map { d in
            d.count <= Self.maxDetail ? d
                : String(d.prefix(Self.maxDetail)) + "\n\n" + tx("[… \(d.count - Self.maxDetail) more characters; you can see all of it on your Mac]", tr: "[… \(d.count - Self.maxDetail) karakter daha var; tamamı Mac'te görünüyor]")
        }
    }

    static func cut(_ s: String, _ n: Int) -> String { s.count <= n ? s : s.prefix(n - 1) + "…" }

    /// The same with a limit for the bytes: one emoji can take 25 of them.
    static func cut(_ s: String, _ n: Int, bytes: Int) -> String {
        var out = cut(s, n)
        while out.utf8.count > bytes { out = out.count > 1 ? cut(out, max(1, out.count / 2)) : "…" }
        return out
    }

    /// A label that does not fit is left out, never cut: "Evet, hepsini silme" must not lose its end.
    /// The button approves, so one that says "Don't send" or "Wait" is left out too.
    static func yesLabel(_ given: String?) -> String? {
        guard let t = given?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, t.count <= 24,
              t.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil, YesNo.isYesLabel(t) else { return nil }
        return t
    }

    static func lastQuestion(_ text: String) -> String? {
        let parts = text.split(whereSeparator: { $0 == "\n" }).flatMap { line -> [String] in
            var out: [String] = [], now = ""
            for c in line { now.append(c); if ".!?".contains(c) { out.append(now); now = "" } }
            return out + [now]
        }
        return parts.last { $0.hasSuffix("?") }?.trimmingCharacters(in: CharacterSet(charactersIn: " *_-#>\t"))
    }

    /// The title says what would happen, so list, notification and card name the action itself.
    private static func toolTexts(_ name: String?, _ input: JSONValue?, detail: String?) -> (title: String, summary: String, detail: String?) {
        // A tool that is called without anything to go by: `{}` says nothing.
        // Of a change the lines are shown with their marks, as in every other tool.
        let given = (name == "Edit" && input?["new_string"] != nil ? toolDetail(name, input) : nil) ?? detail ?? toolDetail(name, input), isEmpty = given.map { ["{}", "\(name ?? "")\n{}"].contains($0.trimmingCharacters(in: .whitespacesAndNewlines)) } == true
        let detail = isEmpty ? nil : given
        let about = input?["description"]?.string.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " .\n")) }.map { tx("Purpose: \($0).", tr: "Amacı: \($0).") }
        guard let wish = ActionText.wish(tool: name, detail: detail) else { return (tx("Needs permission", tr: "İzin gerekiyor"), tx("I need your permission to go on.", tr: "Devam etmek için iznin gerekiyor."), detail) }
        return (wish, about ?? "", detail)
    }

    private static func toolDetail(_ name: String?, _ input: JSONValue?) -> String? {
        let path = (input?["file_path"] ?? input?["notebook_path"])?.string
        switch name {
        case "Bash"?: return input?["command"]?.string
        case "Write"?: return [path, input?["content"]?.string].compactMap { $0 }.joined(separator: "\n\n")
        case "Edit"?:
            let lines = { (s: String?, mark: String) in (s ?? "").split(separator: "\n", omittingEmptySubsequences: false).map { mark + $0 }.joined(separator: "\n") }
            return [path, lines(input?["old_string"]?.string, "- "), lines(input?["new_string"]?.string, "+ ")].compactMap { $0 }.joined(separator: "\n")
        case "WebFetch"?: return input?["url"]?.string ?? input?.pretty
        case let n?: return input.map { "\(n)\n\($0.pretty)" }
        case nil: return input?.pretty
        }
    }

    /// The bracketed parts are written for the agent, in the language that was spoken then. The words of `ApprovalNote`, of the service and of the plugin.
    static func withoutNotes(_ text: String) -> String {
        text.replacingOccurrences(of: #" \[(Kullanıcının kendi sözleri|Kullanıcı şu an telefonda|Bu ekranın görselini|I sent a picture of this screen|Bu bir yönlendirme|Kullanıcı karar vermeden|Telefonda söylendi|Telefonda okundu|Onaylanmadı|Onay yalnızca|The user|This is an instruction|This is guidance|This is a direction|Said on the phone|Read out|Read aloud|Not approved|The approval|Approval|The yes)[^\]]*\]"#, with: "", options: .regularExpression)
    }

    /// For `EraRequest.outcome`: what was understood, in plain words.
    static func describe(_ o: Outcome) -> String {
        let text = o.text.map(withoutNotes)
        switch o.verdict {
        case .allow: return tx("You approved", tr: "Onayladın") + (text.map { ": \($0)" } ?? "")
        case .deny: return tx("You declined", tr: "Reddettin") + (text.map { ": \($0)" } ?? "")
        case .instruct: return tx("Your note: ", tr: "Notun: ") + (text ?? "")
        case .answer:
            if let l = o.choiceLabel { return tx("You chose: ", tr: "Seçimin: ") + l }
            if let a = o.answers, !a.isEmpty { return a.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.joined(separator: ", "))" }.joined(separator: "\n") }
            return tx("Your answer: ", tr: "Cevabın: ") + (text ?? "")
        }
    }
}

/// What a notification says about a request.
struct AlertText {
    var body: String
    var kind: AlertKind
    /// Everything that the user would say yes to is in `body`.
    var isWhole: Bool

    init(_ r: EraRequest) {
        kind = r.kind == .stopped ? .message : !r.isPlainYesNo ? .question : r.risk == .high ? .decide : .yesno
        var rest: String?
        isWhole = r.attachments.isEmpty
        if r.kind == .permission {
            let lines = (r.detail ?? "").split(separator: "\n")
            rest = lines.first.map(String.init)
            if lines.count != 1 { isWhole = false }
        } else if kind == .yesno || kind == .decide {
            // "Should I send it?" alone does not say what.
            rest = !r.summary.isEmpty ? r.summary : RequestTexts.isWaits(r.title) ? nil : r.title
            if r.detail != nil { isWhole = false }
        }
        body = [r.prompt, rest].compactMap { $0 }.joined(separator: "\n")
    }

    static func yesTitle(_ r: EraRequest) -> String { r.yesLabel ?? (r.kind == .permission ? tx("Allow", tr: "İzin ver") : tx("Yes", tr: "Evet")) }
}
