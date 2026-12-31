import EraCore
import SwiftUI

struct MessageList: View {
    let thread: ThreadModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var place = ListPlace()
    /// Older entries that are not there yet. They come while the user scrolls up, well before the first one is reached.
    /// Every entry costs time whenever the list moves, so a long chat would open and answer late with all of them.
    @State private var hidden: Int
    /// The bubble that somebody jumped to lights up.
    @State private var flashed: String?
    /// How far below their place the entries are drawn while something slides in.
    @State private var slide: CGFloat = 0
    @State private var need = Need()
    @State private var shownPin: String?
    @State private var isUnderHeader = false
    /// Questions that were there when the chat was opened. A later one may have moved under a finger.
    @State private var knownQuestions: Set<String>
    fileprivate static let atFirst = 24, step = 12, end = "end"

    init(thread: ThreadModel) {
        self.thread = thread
        _hidden = State(initialValue: Self.start(thread, max(0, thread.items.count - Self.atFirst)))
        _knownQuestions = State(initialValue: Set(thread.items.compactMap { $0.card?.request.actionHash }))
    }

    /// The message that was looked for has to be there.
    private static func start(_ thread: ThreadModel, _ hidden: Int, target: String? = nil) -> Int {
        guard let target = target ?? thread.target, let i = thread.items.firstIndex(where: { $0.id == target }) else { return hidden }
        return min(hidden, max(0, i - 10))
    }

    /// Dots, line and waiting row: each of them moves the end of the list.
    private var foot: [Int] {
        [thread.showsDots, thread.line != nil, thread.waiting != nil, thread.waiting?.urgent != nil].map { $0 ? 1 : 0 } + [thread.group?.steps.count ?? 0]
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                MessageRows(thread: thread, hidden: hidden, flashed: flashed, knownQuestions: knownQuestions, keepsEnd: place.isOpening && thread.target == nil)
                    .offset(y: slide)
                    .onGeometryChange(for: Bool.self) { p in
                        // A short chat reports a wrong place while it opens, but never reaches the header.
                        p.frame(in: .scrollView).minY < 0 && p.size.height > p.bounds(of: .scrollView)?.height ?? .infinity
                    } action: { isUnderHeader = $0 }
                    .onGeometryChange(for: ListPlace.End.self) { p in
                        let height = p.bounds(of: .scrollView)?.height ?? .infinity
                        let below = p.frame(in: .scrollView).maxY - height
                        return below < 60 ? .here : below < height / 2 ? .near : .far
                    } action: {
                        place.moved(to: $0)
                    }
                    .onGeometryChange(for: Need.self) { [hidden] p in
                        let height = p.bounds(of: .scrollView)?.height ?? .infinity
                        return Need(hidden: hidden, isMore: hidden > 0 && p.size.height > 0 && -p.frame(in: .scrollView).minY < 2 * height)
                    } action: { need = $0 }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { slideIn($0) }
            }
            // What the user reads stays where it is, whatever arrives below.
            .defaultScrollAnchor(place.isFollowing || place.isOpening ? .bottom : .top)
            .modifier(ShortChatAtBottom())
            .modifier(UserScrolling(place: place))
            .scrollDisabled(place.isOpening && thread.target != nil)
            .scrollDismissesKeyboard(.interactively)
            // Clearing a FocusState did not close it on iOS 26.2.
            .onTapGesture { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
            .overlay(alignment: .bottomTrailing) {
                if !place.isOpening, place.end == .far || place.newBelow > 0 {
                    DownButton(unread: place.newBelow) { scrollDown(proxy) }.padding(Space.l).transition(.scale.combined(with: .opacity))
                }
            }
            .animation(Motion.quick(reduceMotion), value: place.end == .far || place.newBelow > 0)
            .overlay(alignment: .top) { DayChip(place: place, first: firstDay) }
            .modifier(TopBar { if !thread.pinned.isEmpty { PinBar(thread: thread, shown: $shownPin) { show($0, proxy) } } })
            .task { await open(proxy) }
            .task(id: thread.items.last?.id) { await catchUp(proxy) }
            .task(id: flashed) {
                guard flashed != nil, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
                withAnimation(.fade) { flashed = nil }
            }
            .onChange(of: thread.items) { old, new in arrived(old, new, proxy) }
            .onChange(of: need) { more(proxy) }
            .onChange(of: place.isOpening) { more(proxy) }
            .onChange(of: place.isJumping) { more(proxy) }
            .onChange(of: foot) { if place.isFollowing, !place.isOpening { scrollDown(proxy) } }
            .modifier(Announcing(thread: thread))
            .onChange(of: thread.target) { followTarget(proxy) }
        }
        .environment(place)
    }

    // MARK: Older entries

    private struct Need: Equatable {
        var hidden = 0
        var isMore = false
    }

    private func more(_ proxy: ScrollViewProxy) {
        guard need.isMore, need.hidden == hidden, !place.isOpening || thread.target != nil, !place.isJumping else { return }
        hidden = max(0, hidden - Self.step)
        // The message that was looked for keeps its place until the user moves the list. iOS would go to where it stood before they came.
        if let message = place.isOpening ? thread.target : place.held { proxy.scrollTo(message, anchor: .center) }
    }

    /// Its label may be among those that are not there yet.
    private var firstDay: Date? {
        guard hidden > 0 else { return nil }
        for item in thread.items.prefix(hidden).reversed() { if case .day(let d) = item.kind { return d } }
        return nil
    }

    // MARK: Opening

    /// At the end, or at the message that was looked for.
    private func open(_ proxy: ScrollViewProxy) async {
        // Coming back from another tab keeps the place.
        guard place.isOpening else { return }
        hidden = Self.start(thread, hidden)
        goToStart(proxy)
        // Bars and keyboard come and go while the page slides in. It appears twice, and the first time ends early.
        guard (try? await Task.sleep(for: .milliseconds(500))) != nil, place.isOpening else { return }
        // On a cold start the layout takes longer than any fixed pause, so the place is asked for until it is there.
        for turn in 0..<20 {
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled else { return }
            if place.isUserScrolling { break }
            if goToStart(proxy) ? place.end == .here : turn > 3 && !need.isMore { break }
        }
        place.isFollowing = place.end == .here
        place.isOpening = false
        if let target = thread.target {
            thread.target = nil
            place.hold(target)
            showPin(target)
            flash(target)
        }
    }

    /// Returns true when that is the end.
    @discardableResult private func goToStart(_ proxy: ScrollViewProxy) -> Bool {
        if let target = thread.target, thread.items.contains(where: { $0.id == target }) {
            proxy.scrollTo(target, anchor: .center)
        } else {
            proxy.scrollTo(Self.end, anchor: .bottom)
            return true
        }
        return false
    }

    // MARK: Moving

    /// Only a way that can be seen is animated. While the list moves by itself iOS takes the next touch anywhere on the screen for stopping it, and a press on the microphone right after a message would be lost.
    private func scrollDown(_ proxy: ScrollViewProxy) {
        let isLong = place.end == .far
        place.letGo()
        place.grewAt = isLong || reduceMotion ? nil : .now
        place.isFollowing = true
        place.newBelow = 0
        withAnimation(reduceMotion || !isLong ? nil : .default) { proxy.scrollTo(Self.end, anchor: .bottom) }
    }

    /// What has just come in at the end pushes the rest up. Only the picture moves, so that every touch still counts.
    private func slideIn(_ height: CGFloat) {
        let more = height - place.height
        place.height = height
        // Older entries make the list longer too.
        guard let at = place.grewAt, .now - at < .milliseconds(100), isUnderHeader, more > 1, more < 400 else { return }
        slide += more
        Task { withAnimation(.quick) { slide = 0 } }
    }

    private func followTarget(_ proxy: ScrollViewProxy) {
        guard !place.isOpening, let target = thread.target else { return }
        thread.target = nil
        showPin(target)
        show(target, proxy)
    }

    /// The bar names the pinned message that somebody went to from elsewhere. A tap on the bar itself moves it on.
    private func showPin(_ id: String) {
        if thread.pinned.contains(where: { $0.id == id }) { shownPin = id }
    }

    private func show(_ target: String, _ proxy: ScrollViewProxy) {
        guard !place.isOpening, thread.items.contains(where: { $0.id == target }) else { return }
        // A chat that fits on the screen stays at its end.
        if isUnderHeader { place.isFollowing = false }
        let start = Self.start(thread, hidden, target: target), isThere = start == hidden
        hidden = start
        place.jump {
            // An entry that has just been added has no place yet.
            if !isThere { try await Task.sleep(for: .milliseconds(50)) }
            withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(target, anchor: .center) }
            flash(target)
            // Older entries on the way would lead it astray.
            if !reduceMotion { try await Task.sleep(for: .milliseconds(600)) }
            place.hold(target)
        }
    }

    private func flash(_ id: String) {
        flashed = nil
        withAnimation(.fade.delay(0.25)) { flashed = id }
    }

    private func arrived(_ old: [ThreadItem], _ new: [ThreadItem], _ proxy: ScrollViewProxy) {
        guard let last = new.last, last.id != old.last?.id else { return }
        let known = Set(old.map(\.id)), others = new.filter { $0.side == .theirs && !known.contains($0.id) }
        for case .message(let m, _) in others.map(\.kind) { AccessibilityNotification.Announcement(m.summary).post() }
        // Without an animation, which would lose its way when the older entries come in.
        if place.isOpening { return _ = goToStart(proxy) }
        if place.isFollowing || last.side == .mine { return scrollDown(proxy) }
        place.newBelow += others.count
    }

    /// A message that arrives while the last one still scrolls in leaves the list short of the end.
    private func catchUp(_ proxy: ScrollViewProxy) async {
        guard !place.isOpening else { return }
        for _ in 0..<6 {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, place.isFollowing, !place.isUserScrolling else { return }
            let wasThere = place.end == .here
            scrollDown(proxy)
            if wasThere { return }
        }
    }
}

/// Where the reader is in the list.
@MainActor @Observable
final class ListPlace {
    enum End { case here, near, far }

    /// Until all entries have their real height the beginning stays in sight, whatever the scroll view reports meanwhile.
    var isOpening = true
    fileprivate(set) var end = End.here
    /// New messages scroll into view. Not the same as standing at the end: while one scrolls in, the next may arrive.
    var isFollowing = true
    /// Messages that arrived below while the user read further up.
    var newBelow = 0
    @ObservationIgnored fileprivate(set) var isUserScrolling = false
    /// The days whose label has gone up out of sight. The latest of them is the day at the top of the screen.
    private(set) var topDay: Date?
    @ObservationIgnored private var daysAbove: Set<Date> = []
    /// Moved by the user just now.
    private(set) var isMoving = false
    @ObservationIgnored private var resting: Task<Void, Never>?
    /// The message that somebody went to, until the list moves on.
    @ObservationIgnored private(set) var held: String?
    /// The list is on its way to a message.
    private(set) var isJumping = false
    @ObservationIgnored private var jumping: Task<Void, Never>?
    /// Of all entries together.
    @ObservationIgnored fileprivate var height: CGFloat = 0
    /// When something has come in at the end.
    @ObservationIgnored fileprivate var grewAt: ContinuousClock.Instant?
    /// Before iOS 18 nobody tells who moves the list, so every place counts as the user's choice.
    @ObservationIgnored var knowsWhoScrolls = true

    func moved(to new: End) {
        end = new
        // On the way to a message the end may be passed, or reported while older entries come in.
        if isOpening || isJumping { return }
        if new == .here { newBelow = 0 }
        if new == .here || isUserScrolling || !knowsWhoScrolls { isFollowing = new == .here }
    }

    fileprivate func userScrolls(_ isActive: Bool) {
        isUserScrolling = isActive
        // Whoever moves the list already is not taken back to its end.
        if isActive { isOpening = false; letGo() }
        if !isActive { isFollowing = end == .here }
        resting?.cancel()
        if isActive { return isMoving = true }
        resting = Task {
            if (try? await Task.sleep(for: .seconds(1))) != nil { isMoving = false }
        }
    }

    func day(_ day: Date, isAbove: Bool) {
        if isAbove { daysAbove.insert(day) } else { daysAbove.remove(day) }
        let top = daysAbove.max()
        if top != topDay { topDay = top }
    }

    /// Something opens up inside a bubble: it grows downwards, and the line that is being read does not move.
    func hold() { isFollowing = false }

    fileprivate func hold(_ message: String) {
        held = message
        // Nobody will say when to let go.
        if !knowsWhoScrolls { Task { try? await Task.sleep(for: .seconds(1)); held = nil } }
    }

    fileprivate func jump(_ way: @escaping @MainActor () async throws -> Void) {
        letGo()
        isJumping = true
        jumping = Task {
            try? await way()
            guard !Task.isCancelled else { return }
            isJumping = false
            moved(to: end)
            isFollowing = end == .here
        }
    }

    fileprivate func letGo() {
        jumping?.cancel()
        held = nil
        if isJumping { isJumping = false }
    }
}

/// Reads only what changes the entries, so that nothing here is compared while the list scrolls.
private struct MessageRows: View {
    let thread: ThreadModel
    let hidden: Int
    let flashed: String?
    let knownQuestions: Set<String>
    let keepsEnd: Bool

    var body: some View {
        // Not lazy: only real heights keep a long question anchored at the bottom. A chat has 300 messages at most.
        VStack(spacing: 0) {
            ForEach(ThreadLine.lines(thread.items.dropFirst(hidden))) { line in
                ThreadLineView(line: line, thread: thread, session: thread.id, canCall: line.isCall && thread.canCall, isNew: line.item.card.map { !knownQuestions.contains($0.request.actionHash) } ?? false)
                    .environment(\.isFlashed, line.id == flashed)
                    .padding(.top, line.gap)
            }
            ThreadFoot(thread: thread)
            Color.clear.frame(height: 10).id(MessageList.end).background { EndKeeper(isOn: keepsEnd, hidden: hidden) }
        }
        .padding(.horizontal, Space.l)
    }
}

/// Tells the list when the label of a day goes up out of sight.
private struct DayPlace: ViewModifier {
    @Environment(ListPlace.self) private var place
    let day: Date

    func body(content: Content) -> some View {
        content.onGeometryChange(for: Bool.self) { $0.frame(in: .scrollView).minY < Space.m } action: { place.day(day, isAbove: $0) }
    }
}

/// The day that is being read, while the list moves. Stands where the label of the day goes out of sight.
private struct DayChip: View {
    let place: ListPlace
    /// Of the first entry that is there.
    let first: Date?

    var body: some View {
        ZStack {
            if place.isMoving, let day = place.topDay ?? first {
                DayLabel(day: day, isFloating: true).padding(.top, Space.m).transition(.opacity)
            }
        }
        .animation(.fade, value: place.isMoving)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// What stands below the header, over the messages.
private struct TopBar<Bar: View>: ViewModifier {
    @ViewBuilder let bar: Bar

    func body(content: Content) -> some View {
        if #available(iOS 26, *) { content.safeAreaBar(edge: .top, spacing: 0) { bar } } else { content.safeAreaInset(edge: .top, spacing: 0) { bar } }
    }
}

/// A chat that does not fill the screen stands above the message field, also after a jump.
private struct ShortChatAtBottom: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18, *) { content.defaultScrollAnchor(.bottom, for: .alignment) } else { content }
    }
}

/// Whether the user moves the list, with a finger or by momentum.
private struct UserScrolling: ViewModifier {
    let place: ListPlace

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollPhaseChange { _, phase in
                if phase == .interacting { place.userScrolls(true) } else if phase == .idle, place.isUserScrolling { place.userScrolls(false) }
            }
        } else {
            content.onAppear { place.knowsWhoScrolls = false }
        }
    }
}

private struct PinBar: View {
    @Environment(AppModel.self) private var model
    let thread: ThreadModel
    @Binding var shown: String?
    let onJump: (String) -> Void

    var body: some View {
        PinnedBar(messages: thread.pinned, shown: $shown, onJump: onJump) { model.setPinned(false, message: $0, in: thread.id) }
    }
}

private struct ThreadLineView: View {
    let line: ThreadLine
    let thread: ThreadModel
    let session: String
    let canCall: Bool
    let isNew: Bool

    var body: some View {
        switch line.item.kind {
        case .day(let d): DayLabel(day: d).modifier(DayPlace(day: d))
        case .unread(let n): UnreadDivider(count: n)
        case .message(let m, nil) where m.author == .system: CenterLabel(text: m.text)
        case .message(let m, nil): MessageBubble(message: m, tick: line.item.tick, hasTail: line.endsGroup)
        case .message(let m, let card?): question(card, m)
        case .card(let card): question(card, nil)
        case .answer(let a): AnswerBubble(answer: a, session: session, hasTail: line.endsGroup)
        case .steps(let g): StepsView(group: g, thread: thread)
        case .call(let c): CallBubble(call: c, hasTail: line.endsGroup, canCall: canCall)
        }
    }

    private func question(_ card: RequestCardModel, _ message: ChatMessage?) -> some View {
        QuestionView(card: card, message: message, hasTail: line.endsGroup, isNew: isNew)
            // A new identity for every content: a tap meant for the old one must not land on the new one.
            .id(card.request.actionHash)
    }
}

private extension ThreadLine {
    var isCall: Bool { if case .call = item.kind { true } else { false } }
}
