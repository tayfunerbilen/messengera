import EraCore
import SwiftUI

/// What the screen adds to the voice: nothing, as long as voice is enough.
struct CallNote: Equatable {
    /// One sentence below the name.
    private(set) var text: String?
    /// The question, while it is open and the screen can help to answer it.
    private(set) var card: RequestCardModel?

    init() {}

    init(call: CallMachine.Active, card: RequestCardModel?) {
        switch card?.phase {
        case .open(let notice) where call.needsScreen: (text, self.card) = (call.notice ?? notice, card)
        // Choices are easier to see than to remember.
        case .open where call.connectedAt != nil && card?.request.tapAnswers.isEmpty == false: self.card = card
        // The user knows what they have answered themselves.
        case .closed(let result) where call.needsScreen: text = call.notice ?? (result.tone == .neutral ? result.text : nil)
        default: text = call.notice
        }
    }

    /// When every picture is one of the choices, one button picks the picture that is shown.
    func pictureChoice(_ picture: String?, of pictures: [Attachment]) -> (choice: Choice, answer: Answer)? {
        guard let answers = card?.request.tapAnswers, answers.count == pictures.count, let i = pictures.firstIndex(where: { $0.id == picture }) else { return nil }
        return answers[i]
    }
}

/// What exactly is asked, and the buttons below it.
struct CallDecision: View {
    let card: RequestCardModel
    /// Of the call. The voice may have moved on to another chat.
    let session: String
    var isOverPicture = false
    @AccessibilityFocusState private var isFocused: Bool
    @State private var height: CGFloat?
    @State private var visible: CGFloat = 0
    /// Where the content ends, measured from the top of the visible part.
    @State private var end: CGFloat = 0

    var body: some View {
        let isBelowMore = end > visible + 4
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    CallQuestion(request: card.request, session: session).accessibilityFocused($isFocused)
                    CallChoices(request: card.request)
                }
                .padding(Space.xl)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("card")).maxY } action: { end = $0 }
            }
            .coordinateSpace(.named("card"))
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicatorsFlash(onAppear: true)
            .frame(maxHeight: height)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { visible = $0 }
            .mask { LinearGradient(stops: [.init(color: .black, location: 0.85), .init(color: isBelowMore ? .clear : .black, location: 1)], startPoint: .top, endPoint: .bottom) }
            // Not in the scrolling part, so that the answer and what it cannot undo are always in sight.
            if card.request.takesYesNo {
                ForEach(CallQuestion.lines(card.request).filter { $0.kind == .warning }) { line in
                    Text(verbatim: line.text).fontWeight(.semibold).dynamicTypeSize(...DynamicTypeSize.accessibility1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Space.xl).padding(.bottom, Space.l)
                }
                AnswerArea(request: card.request, surface: .call, replacesAnother: true) { sending, decide in
                    AnswerButtons(request: card.request, surface: .call, sending: sending.map { $0 == .allow }) { decide(.allow) } onNo: { decide(.deny) }
                }
                .padding([.horizontal, .bottom], Space.xl)
                .layoutPriority(1)
            }
        }
        .background(isOverPicture ? AnyShapeStyle(Color(white: 0.12)) : AnyShapeStyle(.white.opacity(0.12)), in: .rect(cornerRadius: Radius.card, style: .continuous))
        .frame(maxWidth: 420)
        // A new identity, or a tap meant for the last question would land on this one.
        .id(card.request.actionHash)
        .onAppear { isFocused = true }
    }
}

/// One button for each choice of a single question.
private struct CallChoices: View {
    let request: EraRequest

    var body: some View {
        let answers = request.tapAnswers
        if !answers.isEmpty {
            AnswerArea(request: request, surface: .call, replacesAnother: true) { sending, decide in
                ChoiceButtons(choices: answers.map(\.choice), surface: .call, sending: answers.first { $0.answer == sending }?.choice.id) { picked in
                    if let answer = answers.first(where: { $0.choice == picked })?.answer { decide(answer) }
                }
            }
        }
    }
}

/// "2. Büyük görselli": chooses the picture on the screen.
struct PictureChoice: View {
    let note: CallNote
    let picture: String?
    let pictures: [Attachment]

    var body: some View {
        if let request = note.card?.request, let (choice, answer) = note.pictureChoice(picture, of: pictures) {
            AnswerArea(request: request, surface: .call, replacesAnother: true) { sending, decide in
                Button { decide(answer) } label: { Text(verbatim: choice.label) }.buttonStyle(.decision(.primary, on: .call, isSending: sending != nil))
            }
            .frame(maxWidth: 420)
            .id(request.actionHash)
        }
    }
}

/// The same lines as in the chat, with the detail in full.
struct CallQuestion: View {
    @Environment(AppModel.self) private var model
    let request: EraRequest
    /// Of the call.
    let session: String

    static func lines(_ r: EraRequest) -> [QuestionWords.Line] { QuestionWords(r, isInChat: false).unshortened }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if request.sessionId != session {
                Text(verbatim: model.store.rows.first { $0.id == request.sessionId }?.name ?? request.sessionName).font(.rowText).foregroundStyle(.white.opacity(0.75))
            }
            // A warning stands beside the buttons.
            ForEach(Self.lines(request).filter { $0.kind != .warning || !request.takesYesNo }) { line in
                switch line.kind {
                case .title, .warning: Text(verbatim: line.text).fontWeight(.semibold)
                case .text: Text(AgentText.styled(line.text))
                case .question: Text(AgentText.styled(line.text)).fontWeight(request.risk == .high ? .regular : .semibold)
                case .detail where isCode:
                    // Larger letters would break every second word of a command.
                    Text(CodeText.styled(line.text, of: request)).font(.command).dynamicTypeSize(...DynamicTypeSize.accessibility2)
                case .detail: Text(isAgentText ? AgentText.styled(line.text) : AttributedString(line.text))
                }
            }
            if request.needsForm { ForEach(request.questions) { Text(verbatim: $0.id).fontWeight(.semibold) } }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var isCode: Bool { request.toolName != nil && request.kind == .permission }
    /// Everything else is shown exactly as it will be used.
    private var isAgentText: Bool { request.kind == .plan || request.kind == .stopped }
}
