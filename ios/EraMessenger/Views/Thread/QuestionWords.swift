import EraCore
import Foundation

/// The lines in the bubble of a question. The chat message and the request often say the same; here everything stands once.
struct QuestionWords: Equatable {
    enum Kind { case title, text, detail, question, warning }
    struct Line: Equatable, Identifiable {
        var kind: Kind
        var text: String
        var id: Kind { kind }
    }
    private(set) var lines: [Line] = []
    /// The lines for a place that shows the whole detail.
    var unshortened: [Line] { lines.filter { $0.kind != .question || !detailAsks } }
    /// The detail ends with the question, which is needed on its own only while the detail is shortened.
    private(set) var detailAsks = false

    /// `isInChat`: the beginning of the detail stands right above, as messages of its own.
    init(_ r: EraRequest, message: String? = nil, isInChat: Bool = true) {
        let new = isInChat ? r.newDetail : nil
        let detail = (new ?? r.detail)?.trimmed ?? "", asked = r.prompt.trimmed
        // A session that stopped sends its whole last message as the detail; summary and prompt are parts of it.
        detailAsks = r.kind == .stopped && !asked.isEmpty && Self.plain(detail).contains(Self.plain(asked))
        var text = detailAsks || new != nil ? "" : (message ?? r.summary).trimmed
        // The questions of a form stand above their answers, any other question right above the buttons.
        if !asked.isEmpty, text.hasSuffix(asked) { text = String(text.dropLast(asked.count)).trimmed }
        // In a form they stand with their answers.
        if r.needsForm, let first = r.questions.first?.id.trimmed, !first.isEmpty, let asks = text.range(of: first) { text = String(text[..<asks.lowerBound]).trimmed }
        let isInForm = r.needsForm && Self.isOnlyQuestions(asked, of: r)
        let asks = !asked.isEmpty && !isInForm && !text.contains(asked)

        func add(_ kind: Kind, _ text: String) { if !text.isEmpty { lines.append(Line(kind: kind, text: text)) } }
        if r.risk == .high || r.kind == .permission, !Self.emptyTitles.contains(r.title), !text.contains(r.title), !(asks && asked.contains(r.title)) { add(.title, r.title) }
        add(.text, text)
        add(.detail, detail)
        if asks { add(.question, asked) }
        if r.risk == .high { add(.warning, String(localized: "This can't be undone.")) }
        if lines.isEmpty, !r.needsForm { add(.question, r.question) }
    }

    /// For "Copy".
    var all: String { unshortened.map(\.text).joined(separator: "\n\n") }

    /// Titles of the Mac when it has nothing to say about the action.
    static let emptyTitles: Set = ["Permission request", "Waiting for your answer", "Plan approval", "İzin isteği", "Cevabını bekliyor", "Plan onayı"]

    /// The prompt of a form lists its questions, one per line. The Mac cuts a long prompt.
    private static func isOnlyQuestions(_ prompt: String, of r: EraRequest) -> Bool {
        func lines(_ s: String) -> [String] { s.split(whereSeparator: \.isNewline).map { String($0).trimmed }.filter { !$0.isEmpty } }
        let asked = Set(r.questions.flatMap { lines($0.id) })
        return lines(prompt).allSatisfy { line in asked.contains(line) || line.hasSuffix("…") && asked.contains { $0.hasPrefix(line.dropLast()) } }
    }

    private static func plain(_ s: String) -> String { s.filter { !"*_`#".contains($0) }.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}

extension EraRequest {
    /// Answers that one tap gives: the choices of a call, or those of a single question.
    var tapAnswers: [(choice: Choice, answer: Answer)] {
        if !choices.isEmpty { return choices.map { ($0, .choice($0)) } }
        guard let q = questions.first, !needsForm else { return [] }
        return q.choices.map { ($0, .form([q.id: [$0.label]])) }
    }

    /// Several questions, or several answers to one: like a poll, sent together.
    var needsForm: Bool { questions.count > 1 || questions.contains(where: \.allowsMultiple) }

    /// Otherwise only words can answer.
    var hasButtons: Bool { needsForm ? questions.allSatisfy { !$0.choices.isEmpty } : !tapAnswers.isEmpty || takesYesNo }
}
