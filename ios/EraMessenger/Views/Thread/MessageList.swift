import EraCore
import SwiftUI

struct MessageList: View {
    let thread: ThreadModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var place = ListPlace()
    /// At first only the newest entries, so that the chat opens at once. The rest follows before anybody scrolls: later the text would jump.
    @State private var showsAll = false
    /// The bubble that somebody jumped to lights up.
    @State private var flashed: String?
    @State private var shownPin: String?
    @State private var isUnderHeader = false
    /// Questions that were there when the chat was opened. A later one may have moved under a finger.
    @State private var knownQuestions: Set<String>
    fileprivate static let firstEntries = 40, end = "end", divider = "unread"

    init(thread: ThreadModel) {
        self.thread = thread
        _knownQuestions = State(initialValue: Set(thread.items.compactMap { $0.card?.request.actionHash }))
    }

    /// Only the newest entries are there yet.
    private var isShortened: Bool { !showsAll && thread.items.count > Self.firstEntries }
    /// Dots, line and waiting row: each of them moves the end of the list.
    private var foot: [Bool] { [thread.showsDots, thread.line != nil, thread.waiting != nil, thread.waiting?.urgent != nil] }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                MessageRows(thread: thread, showsAll: showsAll, flashed: flashed, knownQuestions: knownQuestions)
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
            }
            // What the user reads stays where it is, whatever arrives below.
            .defaultScrollAnchor(place.isFollowing || place.isOpening ? .bottom : .top)
            .modifier(ShortChatAtBottom())
            .modifier(UserScrolling(place: place))
            // The rest is added above, which would move what is being read.
            .scrollDisabled(isShortened)
            .scrollDismissesKeyboard(.interactively)
            // Clearing a FocusState did not close it on iOS 26.2.
            .onTapGesture { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
            .overlay(alignment: .bottomTrailing) {
                if !place.isOpening, place.end == .far || place.newBelow > 0 {
                    DownButton(unread: place.newBelow) { scrollDown(proxy) }.padding(Space.l).transition(.scale.combined(with: .opacity))
                }
            }
            .animation(Motion.quick(reduceMotion), value: place.end == .far || place.newBelow > 0)
            .overlay(alignment: .top) { DayChip(place: place) }
            .modifier(TopBar { if !thread.pinned.isEmpty { PinBar(thread: thread, shown: $shownPin) { show($0, proxy) } } })
            .task { await open(proxy) }
            .task(id: thread.items.last?.id) { await catchUp(proxy) }
            .task(id: flashed) {
                guard flashed != nil, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
                withAnimation(.fade) { flashed = nil }
            }
            .onChange(of: thread.items) { old, new in arrived(old, new, proxy) }
            .onChange(of: foot) { if place.isFollowing, !place.isOpening { scrollDown(proxy) } }
            .modifier(Announcing(thread: thread))
            .onChange(of: thread.target) { followTarget(proxy) }
        }
        .environment(place)
    }

    // MARK: Opening

    /// At the message that was looked for, at the first unread one, or at the end. An end that leaves the divider on the screen is the end.
    private func open(_ proxy: ScrollViewProxy) async {
        // Coming back from another tab keeps the place.
        guard place.isOpening else { return }
        goToStart(proxy)
        // The layout of a long chat takes a moment, which would show while the page still slides in.
        try? await Task.sleep(for: .milliseconds(isShortened ? 500 : 120))
        showsAll = true
        // On a cold start the layout takes longer than any fixed pause, so the place is asked for until it is there.
        for turn in 0..<20 {
            try? await Task.sleep(for: .milliseconds(50))
            // The page appears twice while it slides in. The second time has to find the target.
            guard !Task.isCancelled else { return }
            if place.isUserScrolling { break }
            if goToStart(proxy) ? place.end == .here : turn > 3 { break }
        }
        place.isFollowing = place.end == .here
        if !place.isFollowing, thread.target == nil { place.newBelow = thread.unread?.count ?? 0 }
        place.isOpening = false
        if let target = thread.target {
            thread.target = nil
            showPin(target)
            flash(target)
        }
    }

    /// Returns true when that is the end.
    @discardableResult private func goToStart(_ proxy: ScrollViewProxy) -> Bool {
        if let target = thread.target, thread.items.contains(where: { $0.id == target }) {
            proxy.scrollTo(target, anchor: .center)
        } else if thread.unread != nil {
            proxy.scrollTo(Self.divider, anchor: .top)
        } else {
            proxy.scrollTo(Self.end, anchor: .bottom)
            return true
        }
        return false
    }

    // MARK: Moving

    private func scrollDown(_ proxy: ScrollViewProxy) {
        place.isFollowing = true
        place.newBelow = 0
        withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(Self.end, anchor: .bottom) }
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
        withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(target, anchor: .center) }
        flash(target)
    }

    private func flash(_ id: String) {
        flashed = nil
        withAnimation(.fade.delay(0.25)) { flashed = id }
    }

    private func arrived(_ old: [ThreadItem], _ new: [ThreadItem], _ proxy: ScrollViewProxy) {
        guard let last = new.last, last.id != old.last?.id else { return }
        let known = Set(old.map(\.id)), others = new.filter { $0.side == .theirs && !known.contains($0.id) }
        for case .message(let m, _) in others.map(\.kind) { AccessibilityNotification.Announcement(m.summary).post() }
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
    /// Before iOS 18 nobody tells who moves the list, so every place counts as the user's choice.
    @ObservationIgnored var knowsWhoScrolls = true

    func moved(to new: End) {
        end = new
        if isOpening { return }
        if new == .here { newBelow = 0 }
        if new == .here || isUserScrolling || !knowsWhoScrolls { isFollowing = new == .here }
    }

    fileprivate func userScrolls(_ isActive: Bool) {
        isUserScrolling = isActive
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
}

/// Reads only what changes the entries, so that nothing here is compared while the list scrolls.
private struct MessageRows: View {
    let thread: ThreadModel
    let showsAll: Bool
    let flashed: String?
    let knownQuestions: Set<String>

    var body: some View {
        // Not lazy: only real heights keep a long question anchored at the bottom. A chat has 300 messages at most.
        VStack(spacing: 0) {
            ForEach(ThreadLine.lines(showsAll ? thread.items[...] : thread.items.suffix(first))) { line in
                ThreadLineView(line: line, session: thread.id, canCall: line.isCall && thread.canCall, isNew: line.item.card.map { !knownQuestions.contains($0.request.actionHash) } ?? false)
                    .environment(\.isFlashed, line.id == flashed)
                    .padding(.top, line.gap)
            }
            ThreadFoot(thread: thread)
            Color.clear.frame(height: 10).id(MessageList.end)
        }
        .padding(.horizontal, Space.l)
    }

    /// Enough to open at the first unread message, or at the one that was looked for.
    private var first: Int {
        let start = thread.items.firstIndex { $0.id == thread.target || $0.id == MessageList.divider } ?? thread.items.endIndex
        return max(MessageList.firstEntries, thread.items.endIndex - start + 10)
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

    var body: some View {
        ZStack {
            if place.isMoving, let day = place.topDay {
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
