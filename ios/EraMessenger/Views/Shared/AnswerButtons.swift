import EraCore
import SwiftUI

/// Where a question is answered, in the chat and during a call: locked while an answer is on its way, and for a moment when the question
/// just appeared, because nobody can have read it yet. High risk goes through Face ID or Touch ID in `AppModel.decide`.
struct AnswerArea<Buttons: View>: View {
    @Environment(AppModel.self) private var model
    let request: EraRequest
    let surface: AnswerButtons.Surface
    let buttons: (_ sending: Answer?, _ decide: @escaping (Answer) -> Void) -> Buttons
    @State private var sending: Answer?
    @State private var error: String?
    @State private var isNew: Bool

    /// Give the view the id of the request. `replacesAnother`: it took the place of something else under the finger, so it waits a moment.
    init(request: EraRequest, surface: AnswerButtons.Surface, replacesAnother: Bool = false,
         @ViewBuilder buttons: @escaping (_ sending: Answer?, _ decide: @escaping (Answer) -> Void) -> Buttons) {
        self.request = request
        self.surface = surface
        self.buttons = buttons
        _isNew = State(initialValue: replacesAnother)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            buttons(sending, decide).disabled(sending != nil || isNew)
            if let error {
                Text(verbatim: error).font(.quoteText).foregroundStyle(Color.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Space.l)
            }
        }
        .task {
            guard isNew else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { isNew = false }
        }
    }

    private func decide(_ answer: Answer) {
        sending = answer
        error = nil
        if request.channel(for: answer) == .tap { play(.success) }
        Task {
            error = await model.decide(answer, on: request)
            if error != nil { play(.error) }
            sending = nil
        }
    }

    private func play(_ haptic: Haptic) { if model.calls.call?.phase != .listening { haptic.play() } }
}

/// "Hayır" and the yes of a question. A dangerous yes is never the button that invites.
struct AnswerButtons: View {
    /// On the call screen everything is white on dark.
    enum Surface { case chat, call }

    @Environment(\.dynamicTypeSize) private var typeSize
    let request: EraRequest
    let surface: Surface
    /// True: the yes is on its way. False: the no.
    var sending: Bool?
    let onYes: () -> Void
    let onNo: () -> Void

    var body: some View {
        let isHigh = request.risk == .high
        AnswerLayout(stacks: typeSize.isAccessibilitySize) {
            Button("Hayır", action: onNo).buttonStyle(.decision(.neutral, on: surface, isSending: sending == false))
            Button(action: onYes) {
                if isHigh {
                    HStack(spacing: Space.m) { Image(systemName: Biometry.symbol); Text("Onayla") }
                } else {
                    Text(verbatim: request.yesTitle)
                }
            }
            .buttonStyle(.decision(isHigh ? .danger : .primary, on: surface, isSending: sending == true))
            .accessibilityLabel(isHigh ? Text(verbatim: "\(Biometry.name) ile onayla") : Text(verbatim: request.yesTitle))
            .accessibilityHint(isHigh ? Text("Bu geri alınamaz") : Text(verbatim: ""))
        }
    }
}

/// One button for each answer, below each other.
struct ChoiceButtons: View {
    let choices: [Choice]
    let surface: AnswerButtons.Surface
    /// Id of the one that is on its way.
    var sending: String?
    let onPick: (Choice) -> Void

    var body: some View {
        VStack(spacing: Space.m) {
            ForEach(choices) { c in
                Button { onPick(c) } label: {
                    VStack(spacing: Space.xs) {
                        Text(verbatim: c.label)
                        if let detail = c.detail, !detail.isEmpty {
                            Text(verbatim: detail).font(.quoteText).foregroundStyle(surface == .call ? .white.opacity(0.75) : Color.meta)
                        }
                    }
                }
                .buttonStyle(.decision(.choice, on: surface, isSending: sending == c.id))
            }
        }
    }
}

/// Side by side and equally wide. On top of each other, the last one first, when the letters are large or a title does not fit: titles are never cut.
private struct AnswerLayout: Layout {
    let stacks: Bool
    private let spacing = Space.m

    private func isStacked(_ width: CGFloat?, _ subviews: Subviews) -> Bool {
        guard !stacks, let width else { return stacks }
        let widest = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0, n = CGFloat(subviews.count)
        return widest * n + spacing * (n - 1) > width
    }

    /// Frames of all subviews in their order.
    private func frames(_ proposal: ProposedViewSize, _ subviews: Subviews) -> [CGRect] {
        let n = CGFloat(subviews.count), widest = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        if isStacked(proposal.width, subviews) {
            let width = proposal.width ?? widest
            var y: CGFloat = 0
            let fromTop = subviews.reversed().map { s in
                defer { y += s.sizeThatFits(ProposedViewSize(width: width, height: nil)).height + spacing }
                return CGRect(x: 0, y: y, width: width, height: s.sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
            }
            return fromTop.reversed()
        }
        let width = proposal.width.map { ($0 - spacing * (n - 1)) / n } ?? widest
        let height = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }.max() ?? 0
        return subviews.indices.map { CGRect(x: CGFloat($0) * (width + spacing), y: 0, width: width, height: height) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        frames(proposal, subviews).reduce(CGRect.zero) { $0.union($1) }.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (s, f) in zip(subviews, frames(ProposedViewSize(width: bounds.width, height: nil), subviews)) {
            s.place(at: CGPoint(x: bounds.minX + f.minX, y: bounds.minY + f.minY), proposal: ProposedViewSize(f.size))
        }
    }
}

/// The large buttons of the app: decisions, and the one button of a screen.
struct DecisionButtonStyle: ButtonStyle {
    enum Kind { case primary, neutral, danger, choice }
    let kind: Kind
    let surface: AnswerButtons.Surface
    /// A spinner stands in place of the title.
    let isSending: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.action)
            .multilineTextAlignment(.center)
            .foregroundStyle(foreground)
            .fixedSize(horizontal: false, vertical: true)
            .opacity(isSending ? 0 : 1)
            .overlay { if isSending { ProgressView().tint(foreground) } }
            .padding(.horizontal, Space.l)
            .padding(.vertical, Space.m)
            .frame(maxWidth: .infinity, minHeight: Hit.button)
            .background(background, in: .rect(cornerRadius: Radius.bubble, style: .continuous))
            .opacity(configuration.isPressed ? 0.7 : isEnabled || isSending || isOff ? 1 : 0.4)
            .contentShape(.rect)
    }

    /// Grey, because a pale accent colour hides the title in the dark.
    private var isOff: Bool { !isEnabled && !isSending && kind == .primary && surface == .chat }

    private var foreground: Color {
        switch kind {
        case .primary where isOff: .meta
        case .primary: surface == .call ? .black : .onAccent
        case .neutral: surface == .call ? .white : Color(.label)
        case .danger: .danger
        case .choice: surface == .call ? .white : .accentColor
        }
    }
    private var background: Color {
        switch (kind, surface) {
        case (.primary, .chat): isOff ? Color(.tertiarySystemFill) : .accentColor
        case (.primary, .call): .white
        case (_, .chat): .card
        // Red letters need a dark ground.
        case (.danger, .call): .black.opacity(0.3)
        case (_, .call): .white.opacity(0.18)
        }
    }
}

extension ButtonStyle where Self == DecisionButtonStyle {
    static func decision(_ kind: DecisionButtonStyle.Kind, on surface: AnswerButtons.Surface = .chat, isSending: Bool = false) -> DecisionButtonStyle {
        .init(kind: kind, surface: surface, isSending: isSending)
    }
}
