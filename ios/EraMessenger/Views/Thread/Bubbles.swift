import EraCore
import SwiftUI

/// Round corners, and a small tail on the side of the sender. The tail lies outside the frame, so grouped bubbles stay aligned.
struct BubbleOutline: Shape {
    let isMine: Bool
    var hasTail = true

    func path(in r: CGRect) -> Path {
        let body = Path(roundedRect: r, cornerRadius: min(Radius.bubble, r.height / 2), style: .continuous)
        guard hasTail else { return body }
        var tail = Path()
        tail.move(to: CGPoint(x: r.maxX, y: r.maxY - 18))
        tail.addQuadCurve(to: CGPoint(x: r.maxX + 6, y: r.maxY), control: CGPoint(x: r.maxX, y: r.maxY - 4))
        tail.addQuadCurve(to: CGPoint(x: r.maxX - 13, y: r.maxY - 3.5), control: CGPoint(x: r.maxX - 5, y: r.maxY + 0.5))
        tail.closeSubpath()
        if !isMine { tail = tail.applying(CGAffineTransform(translationX: r.minX + r.maxX, y: 0).scaledBy(x: -1, y: 1)) }
        return body.union(tail)
    }
}

extension View {
    /// Colour and shape of a bubble. With Increase Contrast it also gets a line around it.
    func bubbleSurface(isOwn: Bool, hasTail: Bool = true) -> some View { modifier(BubbleSurface(outline: BubbleOutline(isMine: isOwn, hasTail: hasTail))) }
}

private struct BubbleSurface: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    let outline: BubbleOutline

    func body(content: Content) -> some View {
        content.background {
            outline.fill(outline.isMine ? Color.bubbleUser : Color.card)
                .overlay { if contrast == .increased { outline.stroke(Color.meta, lineWidth: 1) } }
        }
    }
}

extension EnvironmentValues {
    /// Somebody jumped to this entry.
    @Entry var isFlashed = false
    @Entry fileprivate var footerColor = Color.meta
}

/// What every bubble shares: colour, side, width and the menu of a long press. The width stays readable in a wide window.
struct Bubble<Content: View, Menu: View>: View {
    @Environment(\.isFlashed) private var isFlashed
    let isMine: Bool
    var hasTail = true
    /// As wide as the buttons below it.
    var isWide = false
    /// It did not get through: a red mark beside it, and a tap asks what to do.
    var onFailure: (() -> Void)?
    @ViewBuilder let content: Content
    @ViewBuilder let menu: Menu

    var body: some View {
        if let onFailure {
            HStack(alignment: .bottom, spacing: 0) {
                Button(action: onFailure) {
                    Image(systemName: "exclamationmark.circle.fill").font(.title3).foregroundStyle(Color.danger)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .frame(width: Hit.min, height: Hit.min).contentShape(.rect)
                }
                .accessibilityHidden(true)
                surface.onTapGesture(perform: onFailure)
            }
            .modifier(BubbleSide(isMine: isMine, far: 0))
        } else {
            surface.modifier(BubbleSide(isMine: isMine))
        }
    }

    private var surface: some View {
        let outline = BubbleOutline(isMine: isMine, hasTail: hasTail)
        return content
            .frame(maxWidth: isWide ? .infinity : nil, alignment: .leading)
            .bubbleSurface(isOwn: isMine, hasTail: hasTail)
            .overlay { outline.fill(Color.accentColor.opacity(isFlashed ? 0.15 : 0)).allowsHitTesting(false) }
            .contentShape(.contextMenuPreview, outline)
            .contextMenu { menu }
    }
}

struct BubbleSide: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize
    let isMine: Bool
    /// What the other side keeps free.
    var far: CGFloat = 48

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: 480, alignment: isMine ? .trailing : .leading)
            .frame(maxWidth: .infinity, alignment: isMine ? .trailing : .leading)
            .padding(isMine ? .leading : .trailing, typeSize.isAccessibilitySize ? min(far, Space.l) : far)
    }
}

/// Text, and the time in its last line, as in every messenger. The time stands at the edge of the bubble, so the bubble places it.
struct BubbleText: View {
    let text: AttributedString
    /// Leaves room for this one.
    var footer: BubbleFooter?

    var body: some View {
        Text(text + (footer?.room ?? AttributedString()))
            .accessibilityLabel(Text(text))
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    /// Nil: the last line of the content has it already.
    func bubbleFooter(_ footer: BubbleFooter?) -> some View {
        overlay(alignment: .bottomTrailing) { footer?.offset(y: 3) }
            .padding(.horizontal, 12).padding(.vertical, 8)
    }
}

/// Time and ticks.
struct BubbleFooter: View {
    @Environment(\.footerColor) private var color
    let at: Millis
    var delivery: ChatMessage.Delivery?
    var isSpoken = false

    var body: some View {
        HStack(spacing: 4) {
            if isSpoken { Image(systemName: "mic.fill") }
            Text(verbatim: When.time(at))
            if let delivery, !isSpoken { Ticks(delivery: delivery) }
        }
        .font(.footer)
        .foregroundStyle(color)
        .fixedSize()
    }

    /// For a picture without a word.
    var onPhoto: some View { environment(\.footerColor, .white).overPhoto() }

    /// Invisible, as wide as the footer, and never broken into two lines.
    var room: AttributedString {
        let marks = isSpoken ? "\u{A0}M" : delivery == nil ? "" : "\u{A0}MM"
        var a = AttributedString(" \u{A0}\u{A0}\(When.time(at))\(marks)")
        a.font = .footer
        a.foregroundColor = .clear
        return a
    }
}

struct MessageBubble: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let hasTail: Bool
    @State private var asksAboutFailure = false

    private var isMine: Bool { message.author == .user }
    private var name: String { model.store.thread(message.sessionId).name }

    var body: some View {
        if message.isFailed {
            bubble.modifier(FailureDialog(message: message, isPresented: $asksAboutFailure))
                .accessibilityAction { asksAboutFailure = true }
        } else {
            bubble.modifier(SwipeToReply(message: message))
        }
    }

    private var bubble: some View {
        Bubble(isMine: isMine, hasTail: hasTail, onFailure: message.isFailed ? { asksAboutFailure = true } : nil) {
            MessageContent(message: message, name: name, footer: footer)
                .accessibilityElement(children: message.voice == nil && message.attachments.isEmpty ? .combine : .contain)
                .accessibilityLabel(Text(verbatim: spoken))
        } menu: {
            MessageMenu(message: message)
        }
        #if DEBUG
        .onAppear { if Demo.screen == "failed-dialog", message.isFailed { asksAboutFailure = true } }
        #endif
    }

    private var footer: BubbleFooter { BubbleFooter(at: message.createdAt, delivery: isMine && !message.isFailed ? message.delivery : nil, isSpoken: message.isSpoken) }

    private var spoken: String {
        let quote = message.quote.map { "Şuna yanıt: \($0.author == .user ? "Sen" : name), \($0.text)" }
        return [isMine ? "Sen" : name, quote, message.summary, When.time(message.createdAt), isMine ? message.isFailed ? "gönderilemedi" : message.delivery.spoken : nil]
            .compactMap(\.self).joined(separator: ", ")
    }
}

private struct MessageContent: View {
    let message: ChatMessage
    let name: String
    let footer: BubbleFooter
    @Environment(AppModel.self) private var model

    private var isMine: Bool { message.author == .user }
    /// A voice message carries its sound as an attachment.
    private var photos: [Attachment] { message.voice == nil ? message.attachments.filter(\.isVisual) : [] }
    /// A sound or a document without a word.
    private var endsWithRow: Bool { message.text.isEmpty && !message.named.isEmpty }

    var body: some View {
        if message.text.isEmpty, message.quote == nil, !photos.isEmpty, message.named.isEmpty {
            PhotoGrid(photos: photos, session: message.sessionId)
                .overlay(alignment: .bottomTrailing) { footer.onPhoto.padding(Space.m) }
                .padding(Space.s)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if !photos.isEmpty { PhotoGrid(photos: photos, session: message.sessionId).padding(Space.s) }
                QuoteStack(isWide: !photos.isEmpty) {
                    if let quote = message.quote {
                        Button { model.store.thread(message.sessionId).target = quote.messageId } label: {
                            QuoteView(quote: quote, agentName: name, place: .bubble(isOwn: isMine))
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, -Space.s)
                    }
                    if let voice = message.voice {
                        VoiceNoteView(note: voice, isOwn: isMine, transcript: message.text, messageId: message.id, load: sound, footer: footer)
                    }
                    if !message.named.isEmpty { AttachmentRows(files: message.named, isOwn: isMine, footer: endsWithRow ? footer : nil) }
                    if message.voice == nil, !endsWithRow {
                        // Below pictures without a word the time still has a line.
                        LongText(text: message.text, isMine: isMine, footer: footer)
                            .frame(maxWidth: photos.isEmpty ? nil : .infinity, alignment: .leading)
                    }
                }
                .bubbleFooter(endsWithRow ? nil : footer)
            }
            // The words below one tall photo are as wide as the photo.
            .frame(maxWidth: photos.count == 1 ? PhotoGrid.width(of: photos) + 2 * Space.s : nil)
        }
    }

    private var sound: @Sendable () async throws -> Data {
        { [images = model.images, id = message.attachments.first?.id ?? ""] in try await images.data(id) }
    }
}

/// A page of text is shown in part, so that the chat around it stays in reach.
struct LongText: View {
    @Environment(ListPlace.self) private var place: ListPlace?
    let text: String
    let isMine: Bool
    let footer: BubbleFooter
    @State private var showsAll = false
    static let lines = 24

    static func isLong(_ text: String) -> Bool { text.count > 1400 || text.count { $0.isNewline } > 30 }

    var body: some View {
        let styled = isMine ? AgentText.linked(text) : AgentText.styled(text)
        if showsAll || !Self.isLong(text) {
            BubbleText(text: styled, footer: footer)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                Text(styled).lineLimit(Self.lines).fixedSize(horizontal: false, vertical: true)
                // Large text leaves no room for the time beside the button.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.m) { showAll.fixedSize(); footer.hidden() }
                    VStack(alignment: .leading, spacing: Space.m) { showAll; footer.hidden() }
                }
            }
        }
    }

    private var showAll: some View { ShowAllButton { place?.hold(); showsAll = true } }
}

struct ShowAllButton: View {
    let action: () -> Void

    var body: some View {
        Button("Tamamını gör", action: action)
            .buttonStyle(.borderless)
            .font(.rowText.weight(.semibold))
            .frame(minHeight: Hit.min)
            // As high as a finger, but close to the text.
            .padding(.vertical, -Space.m)
    }
}

/// A decision made with a button. One that does not count leads to its question, where the reason stands.
struct AnswerBubble: View {
    @Environment(AppModel.self) private var model
    let answer: SentAnswer
    let session: String
    let hasTail: Bool

    private var isFailed: Bool { answer.delivery == .failed }

    var body: some View {
        if isFailed { bubble.accessibilityAction { showQuestion() } } else { bubble }
    }

    private var bubble: some View {
        let footer = BubbleFooter(at: answer.at, delivery: isFailed ? nil : answer.delivery)
        return Bubble(isMine: true, hasTail: hasTail, onFailure: isFailed ? { showQuestion() } : nil) {
            BubbleText(text: AttributedString(answer.text), footer: footer)
                .bubbleFooter(footer)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: "Sen, \(answer.text), \(When.time(answer.at)), \(answer.delivery.spoken)"))
        } menu: {
            Button("Kopyala", systemImage: "doc.on.doc") { UIPasteboard.general.string = answer.text }
            // As long as it has not reached the Mac.
            if answer.canChange { Button("Cevabı değiştir", systemImage: "arrow.uturn.backward") { model.changeDecision(on: answer.requestId) } }
        }
    }

    private func showQuestion() {
        let thread = model.store.thread(session)
        thread.target = thread.items.first { $0.card?.id == answer.requestId }?.id
    }
}

/// Calls back.
struct CallBubble: View {
    @Environment(AppModel.self) private var model
    let call: CallRecord
    let hasTail: Bool
    let canCall: Bool

    var body: some View {
        let footer = BubbleFooter(at: call.at)
        Bubble(isMine: call.isOutgoing, hasTail: hasTail) {
            Button(action: callBack) {
                HStack(spacing: Space.m) {
                    Image(systemName: symbol).foregroundStyle(call.isMissed ? Color.danger : .accentColor)
                    BubbleText(text: title, footer: footer)
                }
                .bubbleFooter(footer)
                .contentShape(.rect)
            }
            .buttonStyle(CallBubbleStyle(outline: BubbleOutline(isMine: call.isOutgoing, hasTail: hasTail)))
            .allowsHitTesting(canCall)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(call.title), \(When.time(call.at))"))
            .accessibilityAddTraits(canCall ? .isButton : [])
            .accessibilityAction { if canCall { callBack() } }
        } menu: {
            if canCall { Button("Ara", systemImage: "phone", action: callBack) }
        }
    }

    private func callBack() { model.call(call.sessionId, about: call.requestId) }

    private var symbol: String { call.isMissed ? "phone.arrow.down.left.fill" : call.isOutgoing ? "phone.arrow.up.right.fill" : "phone.fill" }

    private var title: AttributedString {
        var a = AttributedString(call.title)
        if call.isMissed { a.foregroundColor = .danger }
        return a
    }
}

private struct CallBubbleStyle: ButtonStyle {
    let outline: BubbleOutline

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background { if configuration.isPressed { outline.fill(Color.primary.opacity(0.08)) } }
    }
}

extension ChatMessage.Delivery {
    /// For VoiceOver.
    var spoken: String {
        switch self {
        case .sending: "gönderiliyor"
        case .queued: "gönderildi"
        case .delivered: "ulaştı"
        case .failed: "gönderilemedi"
        }
    }
}
