import EraCore
import SwiftUI

/// A question is an ordinary incoming bubble with its buttons right below it. Give it the hash of the request as its id.
struct QuestionView: View {
    let card: RequestCardModel
    /// The chat message that came with it.
    var message: ChatMessage?
    var hasTail = true
    /// It appeared while the chat was on the screen.
    var isNew = false
    @State private var draft: QuestionDraft

    init(card: RequestCardModel, message: ChatMessage? = nil, hasTail: Bool = true, isNew: Bool = false) {
        self.card = card
        self.message = message
        self.hasTail = hasTail
        self.isNew = isNew
        _draft = State(initialValue: QuestionDraft(card.request.questions))
    }

    private var hasButtons: Bool { card.phase.isActionable && card.request.hasButtons }

    var body: some View {
        VStack(spacing: Space.m) {
            let bubble = QuestionBubble(request: card.request, message: message, hasTail: hasTail && !hasButtons, isWide: hasButtons,
                                        draft: hasButtons && card.request.needsForm ? $draft : nil)
            if let message { bubble.modifier(SwipeToReply(message: message)) } else { bubble }
            if case .open(let notice) = card.phase, hasButtons || notice != nil {
                VStack(alignment: .leading, spacing: Space.m) {
                    if hasButtons { AnswersView(request: card.request, isNew: isNew, formAnswers: draft.answers) }
                    // The Mac did not take the answer before this one.
                    if let notice {
                        Text(verbatim: notice).font(.quoteText).foregroundStyle(Color.danger)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, Space.l)
                    }
                }
                .modifier(BubbleSide(isMine: false))
            } else if let note = card.note {
                CenterLabel(text: note).padding(.top, Space.s)
            }
        }
    }
}

private struct QuestionBubble: View {
    @Environment(AppModel.self) private var model
    @Environment(ListPlace.self) private var place: ListPlace?
    let request: EraRequest
    let message: ChatMessage?
    let hasTail: Bool
    let isWide: Bool
    /// Only while a form is open; afterwards the questions alone are left.
    let draft: Binding<QuestionDraft>?
    @State private var showsAll = false

    var body: some View {
        let words = QuestionWords(request, message: message?.text), folds = !showsAll && DetailText.isLong(request)
        let lines = folds ? words.lines : words.unshortened
        let footer = BubbleFooter(at: message?.createdAt ?? request.createdAt)
        // The time stands in the last line of a sentence, otherwise below.
        let last = request.needsForm ? nil : lines.last.flatMap { $0.kind == .detail && (folds || DetailText.isCode(request)) ? nil : $0.kind }
        Bubble(isMine: false, hasTail: hasTail, isWide: isWide) {
            VStack(alignment: .leading, spacing: 0) {
                let photos = files.filter(\.isVisual), others = files.filter { !$0.isVisual }
                if !photos.isEmpty { PhotoGrid(photos: photos, session: request.sessionId, isNumbered: photos.count > 1 && request.choices.contains { $0.label.first?.isNumber == true }).padding(Space.s) }
                VStack(alignment: .leading, spacing: Space.m) {
                    if !others.isEmpty { AttachmentRows(files: others) }
                    ForEach(lines) { line in
                        if line.kind == .detail {
                            DetailText(request: request, text: line.text, folds: folds, footer: line.kind == last ? footer : nil) { place?.hold(); showsAll = true }
                        } else {
                            BubbleText(text: styled(line), footer: line.kind == last ? footer : nil)
                        }
                    }
                    if let draft {
                        QuestionForm(draft: draft).padding(.top, Space.s)
                    } else if request.needsForm {
                        ForEach(request.questions) { Text(verbatim: $0.id).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true) }
                    }
                    if last == nil { BubbleText(text: "", footer: footer).accessibilityHidden(true) }
                }
                .frame(maxWidth: isWide || !files.isEmpty ? .infinity : nil, alignment: .leading)
                .bubbleFooter(footer)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(verbatim: model.store.thread(request.sessionId).name))
        } menu: {
            if let message {
                MessageMenu(message: message, words: words.all, files: files)
            } else {
                Button("Kopyala", systemImage: "doc.on.doc") { UIPasteboard.general.string = words.all }
                if files.isEmpty { ShareLink(item: words.all) { Label("Paylaş", systemImage: "square.and.arrow.up") } } else { ShareFilesButton(files: files) }
                SaveButtons(files: files)
            }
        }
    }

    private var files: [Attachment] { request.attachments.isEmpty ? message?.attachments ?? [] : request.attachments }

    private func styled(_ line: QuestionWords.Line) -> AttributedString {
        var a = line.kind == .title ? AttributedString(line.text) : AgentText.styled(line.text)
        if line.kind == .title || line.kind == .warning { a.font = .body.weight(.semibold) }
        return a
    }
}

/// The exact command, recipient, diff or plan. Never shortened silently, and never at all for something dangerous.
private struct DetailText: View {
    let request: EraRequest
    let text: String
    let folds: Bool
    let footer: BubbleFooter?
    let showAll: () -> Void

    var body: some View {
        let isCode = Self.isCode(request)
        VStack(alignment: .leading, spacing: 0) {
            // Everything that is not written for the user is shown exactly as it will be used.
            BubbleText(text: isCode ? CodeText.styled(text, of: request) : [.plan, .stopped].contains(request.kind) ? AgentText.styled(text) : AttributedString(text), footer: footer)
                .font(isCode ? .command : .bubble)
                .lineLimit(folds ? Self.lines(request) : nil)
            if folds { ShowAllButton(action: showAll) }
        }
        .frame(maxWidth: isCode ? .infinity : nil, alignment: .leading)
        .padding(isCode ? 10 : 0)
        .background(isCode ? Color.code : .clear, in: .rect(cornerRadius: 10, style: .continuous))
    }

    static func isCode(_ r: EraRequest) -> Bool { r.toolName != nil && r.kind == .permission }

    /// What is left of a long one.
    private static func lines(_ r: EraRequest) -> Int {
        switch r.kind {
        case .plan: 12
        case .stopped: LongText.lines
        default: 3
        }
    }

    static func isLong(_ r: EraRequest) -> Bool {
        guard r.risk != .high, let text = (r.newDetail ?? r.detail)?.trimmed else { return false }
        if r.kind == .stopped { return LongText.isLong(text) }
        // About as many letters as fit into a line.
        let width = isCode(r) ? 38 : 34
        return text.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { $0 + max(1, ($1.count + width - 1) / width) } > lines(r) + 1
    }
}

private struct AnswersView: View {
    let request: EraRequest
    let isNew: Bool
    /// Nil until every question of a form has an answer.
    let formAnswers: [String: [String]]?

    var body: some View {
        if request.needsForm {
            AnswerArea(request: request, surface: .chat, replacesAnother: isNew) { sending, decide in
                Button { if let formAnswers { decide(.form(formAnswers)) } } label: { Text("Gönder") }
                    .buttonStyle(.decision(.primary, isSending: sending != nil))
                    .disabled(formAnswers == nil)
            }
        } else if !request.tapAnswers.isEmpty {
            AnswerArea(request: request, surface: .chat, replacesAnother: isNew) { sending, decide in
                let taps = request.tapAnswers
                ChoiceButtons(choices: taps.map(\.choice), surface: .chat, sending: taps.first { $0.answer == sending }?.choice.id) { c in
                    if let tap = taps.first(where: { $0.choice.id == c.id }) { decide(tap.answer) }
                }
            }
        } else {
            AnswerArea(request: request, surface: .chat, replacesAnother: isNew) { sending, decide in
                AnswerButtons(request: request, surface: .chat, sending: sending.map { $0 == .allow }) { decide(.allow) } onNo: { decide(.deny) }
            }
        }
    }
}
