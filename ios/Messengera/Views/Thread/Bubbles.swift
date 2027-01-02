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
    /// Colour and shape of a bubble, with a fine edge that sets it off from the canvas.
    func bubbleSurface(isOwn: Bool, hasTail: Bool = true) -> some View { modifier(BubbleSurface(outline: BubbleOutline(isMine: isOwn, hasTail: hasTail))) }
}

private struct BubbleSurface: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var scale
    let outline: BubbleOutline

    func body(content: Content) -> some View {
        content.background {
            outline.fill(outline.isMine ? Color.bubbleUser : Color.card)
                .overlay { outline.stroke(contrast == .increased ? Color.meta : .primary.opacity(0.07), lineWidth: contrast == .increased ? 1 : 1 / scale) }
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
    var tick: Tick?
    var isSpoken = false

    var body: some View {
        HStack(spacing: 4) {
            if isSpoken { Image(systemName: "mic") }
            Text(verbatim: When.time(at))
            if let tick, !isSpoken { Ticks(tick: tick) }
        }
        .font(.footer)
        .foregroundStyle(color)
        .fixedSize()
    }

    /// For a picture without a word.
    var onPhoto: some View { environment(\.footerColor, .white).environment(\.colorScheme, .dark).overPhoto() }

    /// Invisible, as wide as the footer, and never broken into two lines.
    var room: AttributedString {
        let marks = isSpoken ? "\u{A0}M" : tick == nil ? "" : "\u{A0}MM"
        var a = AttributedString(" \u{A0}\u{A0}\(When.time(at))\(marks)")
        a.font = .footer
        a.foregroundColor = .clear
        return a
    }
}

struct MessageBubble: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    /// Of an own message.
    var tick: Tick?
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
        .onAppear { if Demo.screen == "failed-dialog" || Demo.screen?.hasPrefix("failure-") == true, message.isFailed { asksAboutFailure = true } }
        #endif
    }

    private var footer: BubbleFooter { BubbleFooter(at: message.createdAt, tick: tick == .failed ? nil : tick, isSpoken: message.isSpoken) }

    private var spoken: String {
        let quote = message.quote.map { String(localized: "Reply to \($0.author == .user ? String(localized: "You") : name): \($0.text)") }
        return [isMine ? String(localized: "You") : name, quote, message.summary, When.time(message.createdAt), message.isSpoken ? nil : tick?.spoken]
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
        let parts = isMine ? [] : AgentText.styledParts(text)
        let styled = isMine ? AgentText.linked(text) : AgentText.joined(parts.map(\.text))
        if showsAll || !Self.isLong(text) {
            if parts.contains(where: \.isCode) { PartsText(parts: parts, footer: footer) } else { BubbleText(text: styled, footer: footer) }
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

/// Sentences, and every block of code in a box of its own.
private struct PartsText: View {
    let parts: [AgentText.Part]
    let footer: BubbleFooter

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
                if part.isCode {
                    CodeBlock(part: part)
                } else if let text = part.text.withoutEmptyEnds {
                    BubbleText(text: text, footer: i == parts.count - 1 ? footer : nil)
                }
            }
            // Below a box the time has a line of its own.
            if let last = parts.last, last.isCode || last.text.withoutEmptyEnds == nil { BubbleText(text: "", footer: footer).accessibilityHidden(true) }
        }
    }
}

/// One fenced block of code with its own copy button.
struct CodeBlock: View {
    let part: AgentText.Part

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            // Reserves room for the language and copy button without stretching a narrow bubble.
            HStack(spacing: Space.l) {
                if !part.language.isEmpty { Text(verbatim: part.language).font(.caption).lineLimit(1) }
                Image(systemName: "doc.on.doc").font(.caption)
            }
            .hidden()
            Text(part.text).font(.command).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .overlay(alignment: .top) {
            HStack(spacing: Space.s) {
                if !part.language.isEmpty {
                    Text(verbatim: part.language)
                        .font(.caption)
                        .foregroundStyle(Color.meta)
                        .lineLimit(1)
                        .accessibilityHidden(true)
                }
                Spacer(minLength: Space.s)
                CopyCodeButton(text: part.text)
            }
            .padding(.horizontal, 10).padding(.top, 10)
        }
        .background(Color.code, in: .rect(cornerRadius: 10, style: .continuous))
    }
}

/// Copies the plain code of one block without trailing blank lines and swaps to a checkmark briefly.
struct CopyCodeButton: View {
    @Environment(AppModel.self) private var model: AppModel?
    let text: AttributedString
    @State private var isCopied = false
    @State private var copies = 0

    static func plain(_ text: AttributedString) -> String {
        var lines = String(text.characters).split(separator: "\n", omittingEmptySubsequences: false)
        while lines.last?.allSatisfy(\.isWhitespace) == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        Button(action: copy) {
            Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                .font(.caption.weight(.medium))
                .foregroundStyle(isCopied ? Color.accentText : Color.meta)
                .contentTransition(.symbolEffect(.replace))
                .frame(minWidth: Hit.min, minHeight: Hit.min)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        // Keeps a full touch target while sitting flush with the line above the code.
        .padding(.trailing, -12).padding(.vertical, -12)
        .accessibilityLabel(isCopied ? Text("Copied") : Text("Copy code"))
        .task(id: copies) {
            guard copies > 0 else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { isCopied = false }
        }
    }

    private func copy() {
        UIPasteboard.general.string = Self.plain(text)
        if model?.calls.call == nil { Haptic.light.play() }
        isCopied = true
        copies += 1
    }
}

private extension AttributedString {
    /// The box keeps its distance by itself. Nil: nothing is left.
    var withoutEmptyEnds: AttributedString? {
        guard let from = characters.firstIndex(where: { !$0.isWhitespace }), let to = characters.lastIndex(where: { !$0.isWhitespace }) else { return nil }
        return AttributedString(self[from...to])
    }
}

struct ShowAllButton: View {
    let action: () -> Void

    var body: some View {
        Button("Read more", action: action)
            .buttonStyle(.borderless).tint(.accentText)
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
        let footer = BubbleFooter(at: answer.at, tick: answer.tick)
        return Bubble(isMine: true, hasTail: hasTail, onFailure: isFailed ? { showQuestion() } : nil) {
            BubbleText(text: AttributedString(answer.text), footer: footer)
                .bubbleFooter(footer)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: [String(localized: "You"), answer.text, When.time(answer.at), isFailed ? Tick.failed.spoken : answer.tick?.spoken].compactMap(\.self).joined(separator: ", ")))
        } menu: {
            Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = answer.text }
            // As long as it has not reached the Mac.
            if answer.canChange { Button("Change answer", systemImage: "arrow.uturn.backward") { model.changeDecision(on: answer.requestId) } }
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
            if canCall { Button("Call", systemImage: "phone", action: callBack) }
        }
    }

    private func callBack() { model.call(call.sessionId, about: call.requestId) }

    private var symbol: String { call.isMissed || call.isOutgoing ? call.symbol : call.wasLive == true ? "video" : "phone" }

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
