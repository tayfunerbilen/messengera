import EraCore
import Foundation
import Observation

/// One line of the chat list.
struct ChatRow: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var preview: ChatPreview
    /// The newest message, answer or call; also the order of the list.
    var at: Millis
    var unread: Int
    /// Marked by hand, or only its question is new: a dot without a number.
    var isMarkedUnread: Bool
    /// Claude can be reached there now.
    var isOnline: Bool
    var isWorking = false
    /// As under the name in the chat, for VoiceOver.
    var status = ""
    /// What goes on there, in a second line. Nil: nothing, or the preview says it.
    var word: String?
    /// Its session takes calls, or a question waits that can be called about.
    var canCall = false
    var isPinned = false
    var isMuted = false
    var isArchived = false
    /// Folder of the project.
    var project = ""

    var presence: Avatar.Presence { isWorking ? .working : isOnline ? .online : .offline }
    var isUnread: Bool { unread > 0 || isMarkedUnread }

    /// A pinned chat is another row than before. The list takes the old one away and puts the new one in: moving a row that a swipe still holds aside goes wrong.
    var place: Place { Place(id: id, isPinned: isPinned) }
    struct Place: Hashable, Sendable { var id: String, isPinned: Bool }
}

extension [ChatRow] {
    var listed: [ChatRow] { filter { !$0.isArchived } }
    var archived: [ChatRow] { filter(\.isArchived) }
}

/// A message that the search has found.
struct SearchHit: Identifiable, Equatable, Sendable {
    /// Of the message.
    let id: String
    let chat: String
    let name: String
    let at: Millis
    /// One line; `match(_:)` finds the searched words in it.
    let text: String
    /// Set when it is the name of a file.
    var symbol: String?
}

/// The grey line below the name.
struct ChatPreview: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case message
        /// The question that waits for an answer.
        case question
        case typing
        /// Nil: an answer by button that has left the phone.
        case own(Tick?)
        /// The last message is one of the user that did not get through.
        case failed
        case voice
        /// `word` says what they are.
        case files(word: String)
        case missedCall, call
        case draft
    }
    var kind: Kind
    var text: String
    /// Stands before the text of an own message that is more than text.
    var symbol: String?
}

struct PinnedMessage: Identifiable, Equatable {
    var id: String
    var isMine: Bool
    var text: String
    /// When it was written.
    var at: Millis = 0
}

/// One line of the call list. Several missed calls in a row become one line, as on the iPhone.
struct CallRow: Identifiable, Equatable {
    var id: String { call.id }
    /// The newest one.
    var call: CallRecord
    var ids: Set<String>
    /// Of the chat as it is called today.
    var name: String
    /// Not when its session is gone and nothing waits there.
    var canCall: Bool

    var count: Int { ids.count }
}

struct RequestCardModel: Equatable, Identifiable {
    var id: String { request.id }
    var request: EraRequest
    var phase: CardPhase
    /// How it ended although the user chose something here: "Expired", "Answered on your Mac".
    var note: String?
}

/// A decision made with a button, shown as a bubble of the user.
struct SentAnswer: Equatable {
    var requestId: String
    var text: String
    var at: Millis
    /// `.sending` until the Mac confirmed it, `.failed` when it does not count.
    var delivery: ChatMessage.Delivery
    /// Only the clock: an answer carries no ticks.
    var tick: Tick?
    /// Not at the Mac yet, so the user may still choose something else.
    var canChange: Bool

    init(_ sent: SentDecision, for r: EraRequest, phase: CardPhase, hasLeft: Bool = false) {
        requestId = r.id
        at = sent.sentAt
        let old = switch sent.verdict {
        case .allow: String(localized: "Yes")
        case .deny: String(localized: "No")
        case .answer, .instruct: r.outcome ?? String(localized: "You answered")
        }
        text = sent.text ?? old
        delivery = switch (sent.receipt?.result, r.status) {
        case (.accepted, .applied): .delivered
        // Without a receipt it may have been another answer that counted.
        case (.accepted, _), (nil, .decided), (nil, .applied): .queued
        case (nil, .open) where r.expiresAt > .now: .sending
        default: .failed
        }
        tick = delivery == .sending && !hasLeft ? .onPhone : nil
        canChange = if case .sent = phase { true } else { false }
    }
}

struct ThreadItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case day(Date)
        /// Everything below arrived since the user was here last.
        case unread(Int)
        /// `card` sits under the first message that mentions the request.
        case message(ChatMessage, card: RequestCardModel?)
        case card(RequestCardModel)
        case answer(SentAnswer)
        case call(CallRecord)
        case steps(StepGroup)
    }
    var id: String
    var kind: Kind
    /// Of an own message.
    var tick: Tick?

    static func build(_ messages: [ChatMessage], cards: [RequestCardModel], answers: [SentAnswer] = [], calls: [CallRecord] = [],
                      unread: (first: String, count: Int)? = nil, leftPhone: Set<String> = [], groups: [StepGroup] = [], calendar: Calendar = .current) -> [ThreadItem] {
        var open = Dictionary(cards.map { ($0.id, $0) }) { $1 }
        let mentioned = Set(messages.filter { $0.author == .agent }.compactMap(\.requestId))
        var rows: [(at: Millis, item: ThreadItem)] = messages.map { m in
            let card = m.author == .agent ? m.requestId.flatMap { open.removeValue(forKey: $0) } : nil
            return (m.createdAt, ThreadItem(id: m.id, kind: .message(m, card: card), tick: m.author == .user ? Tick(m, hasLeft: leftPhone.contains(m.id)) : nil))
        }
        let loose = cards.filter { !mentioned.contains($0.id) }.map { ($0.request.createdAt, ThreadItem(id: "request-\($0.id)", kind: .card($0))) }
            + answers.map { ($0.at, ThreadItem(id: "answer-\($0.requestId)", kind: .answer($0))) }
            + calls.map { ($0.at, ThreadItem(id: "call-\($0.id)", kind: .call($0))) }
        for (at, item) in loose.sorted(by: { ($0.0, $0.1.id) < ($1.0, $1.1.id) }) {
            rows.insert((at, item), at: rows.firstIndex { $0.at > at } ?? rows.count)
        }
        for g in groups {
            var at = g.after.flatMap { id in rows.firstIndex { $0.item.id == id } }.map { $0 + 1 } ?? rows.firstIndex { $0.at > g.since } ?? rows.count
            // Below others that were done after the same message.
            while at < rows.count, case .steps = rows[at].item.kind { at += 1 }
            // What goes on now stands at the end, until Claude has written something new.
            if g.until == nil, !rows[at...].contains(where: { if case .message(let m, nil) = $0.item.kind { m.author == .agent } else { false } }) { at = rows.count }
            rows.insert((at > 0 ? rows[at - 1].at : g.since, ThreadItem(id: "steps-\(g.id)", kind: .steps(g))), at: at)
        }
        var out: [ThreadItem] = []
        var day: Date?
        for r in rows {
            let d = calendar.startOfDay(for: r.at.date)
            if d != day { out.append(ThreadItem(id: "day-\(d.timeIntervalSince1970)", kind: .day(d))); day = d }
            if let unread, unread.first == r.item.id { out.append(ThreadItem(id: "unread", kind: .unread(unread.count))) }
            out.append(r.item)
        }
        return out
    }
}

@MainActor @Observable
final class ThreadModel: Identifiable {
    let id: String
    fileprivate(set) var name = ""
    fileprivate(set) var status = ChatStatus(problem: .connecting, session: nil, live: nil)
    /// Stands in place of the message field.
    fileprivate(set) var bar: String?
    /// Words for this chat are being written.
    fileprivate(set) var showsDots = false
    /// What Claude does, below the last message.
    fileprivate(set) var line: String?
    /// The steps that go on now; the line is their title then.
    fileprivate(set) var group: StepGroup?
    /// What goes on beside the conversation.
    fileprivate(set) var tasks: [SessionTask] = []
    /// The newest steps, whether they go on or not.
    fileprivate(set) var newestGroup: String?
    /// The user looks at what stands behind it.
    var shownStep: ActivityStep?
    /// Why the own messages below were not read yet.
    fileprivate(set) var waiting: WaitingLine?
    @ObservationIgnored fileprivate var foot = ChatFoot()
    fileprivate(set) var items: [ThreadItem] = []
    /// Most urgent open question; the phone button calls about it.
    fileprivate(set) var question: RequestCardModel?
    /// What is written now answers a question.
    fileprivate(set) var takesWords = false
    /// Its session takes calls, or a question waits that can be called about.
    fileprivate(set) var canCall = false
    fileprivate(set) var isPinned = false
    /// It runs on the Mac without the Claude app, and can be opened there.
    fileprivate(set) var isInBackground = false
    /// As the Mac says it, never what was only asked for.
    fileprivate(set) var permissions = PermissionMode.ask
    /// What Claude works with here. Nil: the session has not said it.
    fileprivate(set) var tuning: Tuning?
    /// What was chosen since and does not count yet.
    fileprivate(set) var nextTuning: Tuning?
    fileprivate(set) var isMuted = false
    /// The one pinned last at the end.
    fileprivate(set) var pinned: [PinnedMessage] = []
    /// Folder of the project.
    fileprivate(set) var project = ""
    /// How it stands in git. Nil: it is no git project, or the Mac has not said it yet.
    fileprivate(set) var git: GitState?
    /// Set when the chat was opened with new messages in it.
    fileprivate(set) var unread: (first: String, count: Int)?
    /// What is written next answers this message. Kept with the draft.
    var reply: Quote? { didSet { if reply != oldValue { replyChanged(reply) } } }
    @ObservationIgnored fileprivate var replyChanged: (Quote?) -> Void = { _ in }
    /// Chosen and not sent. Gone with the app, unlike the text.
    var photos: [OutgoingPhoto] = []
    /// A message to bring into view: tapped as a quote, a pinned message or a search result.
    var target: String?
    init(id: String) { self.id = id }
}

/// Holds `ChatState`, saves it, and prepares exactly what each screen reads.
@MainActor @Observable
final class ChatStore {
    private(set) var rows: [ChatRow] = []
    private(set) var calls: [CallRow] = []
    /// Chats with something new: the badge of the tab and of the app.
    private(set) var unreadChats: Set<String> = []
    private(set) var macName = ""
    private(set) var avatars: [String: ChatAvatar] = [:]
    /// Counts refreshes, so that a view that reads a card follows every change of it.
    private var revision = 0
    @ObservationIgnored private(set) var state: ChatState
    @ObservationIgnored private var activities = ActivityStore()
    /// What the Mac said last counts only while this is nil.
    @ObservationIgnored var problem: ConnectionProblem? { didSet { if problem != oldValue { refresh() } } }
    @ObservationIgnored private var threads: [String: ThreadModel] = [:]
    @ObservationIgnored private let url: URL?
    /// False while the file exists but cannot be read, as before the first unlock. Saving now would erase it.
    @ObservationIgnored private var isLoaded = true
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private var footing: Task<Void, Never>?
    /// After every change of the lists.
    @ObservationIgnored var onRefresh: () -> Void = {}
    /// Thread on screen; its messages count as read.
    @ObservationIgnored var visible: String? {
        didSet {
            guard visible != oldValue else { return }
            if let visible {
                let t = thread(visible), count = state.unread(visible)
                t.unread = state.firstUnread(visible).map { ($0, count) }
                state.markRead(visible)
            }
            // Also for the draft of the chat that was left.
            refresh()
            save()
        }
    }

    init(url: URL?, state: ChatState? = nil) {
        self.url = url
        self.state = state ?? ChatState()
        if state == nil, let url, FileManager.default.fileExists(atPath: url.path) {
            if let d = try? Data(contentsOf: url) { self.state = Self.decoded(d, url) } else { isLoaded = false }
        }
        refresh()
    }

    private static func decoded(_ d: Data, _ url: URL) -> ChatState {
        if let s = try? EraJSON.decode(ChatState.self, from: d) { return s }
        // Not even its outline can be read. Put aside, because the next save would write over it.
        let damaged = damaged(url)
        try? FileManager.default.removeItem(at: damaged)
        try? FileManager.default.moveItem(at: url, to: damaged)
        return ChatState()
    }
    private static func damaged(_ url: URL) -> URL { url.deletingPathExtension().appendingPathExtension("damaged.json") }

    /// Once the phone is unlocked and before anything can arrive.
    func loadIfNeeded() {
        guard !isLoaded, let url else { return }
        isLoaded = true
        guard let d = try? Data(contentsOf: url) else { return }
        state = Self.decoded(d, url)
        refresh()
    }

    func update(_ change: (inout ChatState) -> Void) {
        let old = state
        change(&state)
        if let visible { state.markRead(visible) }
        guard state != old else { return }
        refresh()
        save()
    }

    /// From the Mac: what lasts, and what passes.
    func receive(_ message: Message, now: Millis = .now) {
        let old = activities
        activities.apply(message, now: now)
        let revision = revision
        update { $0.apply(message, now: now) }
        if activities != old, revision == self.revision { refresh() }
    }

    /// After a while in the background: what was true then may be over.
    func look() { refresh() }

    /// Whether the chat takes a message. One without a plugin still takes the words for a question.
    func canSend(_ session: String) -> Bool { bar(status(session, .now), takesWords: state.requestInQuestion(session, quote: state.drafts[session]?.quote) != nil) == nil }

    /// The user wants the message read at once.
    func hurry(_ message: String, in session: String) {
        let t = thread(session)
        t.foot.hurry(message, now: .now)
        followFeet()
    }

    private func status(_ id: String, _ now: Millis) -> ChatStatus {
        ChatStatus(problem: problem, session: state.sessions[id], live: activities.current(id, now: now))
    }
    private func bar(_ s: ChatStatus, takesWords: Bool) -> String? { takesWords && s.kind != .refused ? nil : s.bar }

    func thread(_ id: String) -> ThreadModel {
        if let t = threads[id] { return t }
        let t = ThreadModel(id: id)
        threads[id] = t
        refresh(t, .now)
        t.replyChanged = { [weak self, weak t] in
            guard let self, let t, state.drafts[id]?.quote != $0 else { return }
            state.setQuote($0, in: id)
            refresh(t, .now)
            save()
        }
        return t
    }

    func card(_ requestId: String, now: Millis = .now) -> RequestCardModel? {
        _ = revision
        return state.requests[requestId].map { RequestCardModel(request: $0, phase: CardPhase(request: $0, sent: state.decisions[requestId], now: now)) }
    }

    /// The question a call to this chat would be about: `preferred` if it is still open, else the most urgent one.
    func openRequest(in session: String, preferred: String? = nil, now: Millis = .now) -> EraRequest? {
        let open = state.waiting(now: now).filter { $0.sessionId == session }
        return open.first { $0.id == preferred } ?? open.first
    }

    /// The user wrote something, so nothing above it is new any more.
    func forgetUnread(_ session: String) {
        guard let t = threads[session], t.unread != nil else { return }
        t.unread = nil
        refresh(t, .now)
    }

    /// As the Mac has just read it. Not kept: the next time it is asked again.
    func setGit(_ git: GitState?, of session: String) {
        let t = thread(session)
        if git != t.git { t.git = git }
    }

    func draft(_ session: String) -> String { state.drafts[session]?.text ?? "" }

    /// Called for every key, so the screens follow only when the chat is left.
    func setDraft(_ text: String, in session: String) {
        state.setDraft(text, in: session)
        save()
    }

    /// For the search field: chats by name and project, and the newest 50 messages.
    func search(_ text: String) async -> (chats: [ChatRow], messages: [SearchHit]) {
        let q = text.trimmed
        guard !q.isEmpty else { return ([], []) }
        return (rows.filter { $0.name.matches(q) || $0.project.matches(q) },
                await Self.hits(for: q, in: Array(state.messages.values.joined()), names: Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.name) })))
    }
    /// Only in one chat, where the name says who wrote it.
    func search(_ text: String, in chat: String) async -> [SearchHit] {
        let q = text.trimmed
        return q.isEmpty ? [] : await Self.hits(for: q, in: state.messages[chat] ?? [], names: [chat: name(chat)], own: String(localized: "You"))
    }
    nonisolated static let maxHits = 50

    /// Away from the main thread. Ends early when its task is cancelled.
    private nonisolated static func hits(for q: String, in messages: [ChatMessage], names: [String: String], own: String? = nil) async -> [SearchHit] {
        let words = q.split(whereSeparator: \.isWhitespace).map(String.init)
        var out: [SearchHit] = []
        for m in messages.filter({ $0.author != .system && (!$0.text.isEmpty || !$0.named.isEmpty) }).sorted(by: { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }) {
            guard out.count < maxHits, !Task.isCancelled else { break }
            // Taking the marks of Markdown away is slow, so most messages are sorted out before.
            guard let chat = names[m.sessionId] else { continue }
            let name = m.author == .user ? own ?? chat : chat
            if words.allSatisfy(m.text.matches), case let line = m.summary, line.matches(q) {
                out.append(SearchHit(id: m.id, chat: m.sessionId, name: name, at: m.createdAt, text: line.starting(near: q)))
            } else if let file = m.named.first(where: { $0.title.matches(q) }) {
                out.append(SearchHit(id: m.id, chat: m.sessionId, name: name, at: m.createdAt, text: file.title.starting(near: q), symbol: file.symbol))
            }
        }
        return out
    }

    func reset() {
        saving?.cancel()
        expiry?.cancel()
        footing?.cancel()
        state = ChatState()
        activities = ActivityStore()
        isLoaded = true
        threads = [:]
        if let url { for f in [url, Self.damaged(url)] { try? FileManager.default.removeItem(at: f) } }
        refresh()
    }

    private func refresh() {
        let now = Millis.now
        revision += 1
        macName = state.macName
        if avatars != state.avatars { avatars = state.avatars }
        let open = state.waiting(now: now)
        let questions = Dictionary(open.map { ($0.sessionId, $0) }) { first, _ in first }
        let unread = state.unreadChats(now: now)
        if unread != unreadChats { unreadChats = unread }
        let requests = Dictionary(grouping: state.requests.values.filter { !state.isDeleted($0) }, by: \.sessionId)
        let calls = Dictionary(grouping: state.calls, by: \.sessionId)
        let ids = Set(state.sessions.values.filter { $0.isEnabled && state.deletedAt[$0.id] == nil }.map(\.id))
            .union(state.messages.filter { !$0.value.isEmpty }.keys).union(calls.keys).union(requests.keys)
        let all = ids.map { row($0, requests[$0] ?? [], calls[$0]?.last, questions[$0]) }
            .sorted { $0.isPinned != $1.isPinned ? $0.isPinned : ($0.at, $0.id) > ($1.at, $1.id) }
        if all != rows { rows = all }
        let list = Self.callRows(state.calls, all)
        if list != self.calls { self.calls = list }
        for t in threads.values { refresh(t, now) }
        followFeet()
        scheduleExpiry(open, now)
        onRefresh()
    }

    private func name(_ id: String) -> String {
        state.settings(id).name ?? state.sessions[id]?.name ?? state.requests.values.first { $0.sessionId == id }?.sessionName
            ?? state.calls.last { $0.sessionId == id }?.name ?? String(localized: "Closed chat")
    }

    private func row(_ id: String, _ requests: [EraRequest], _ call: CallRecord?, _ question: EraRequest?) -> ChatRow {
        let s = state.sessions[id], message = state.messages[id]?.last
        let answered = requests.compactMap { r in state.decisions[r.id].map { SentAnswer($0, for: r, phase: CardPhase(request: r, sent: $0, now: .now), hasLeft: state.leftPhone.contains($0.id)) } }
            .max { $0.at < $1.at }
        let at = max(message?.createdAt ?? 0, call?.at ?? 0, answered?.at ?? 0, question?.createdAt ?? 0)
        let status = status(id, .now)
        var preview: ChatPreview = if let question {
            ChatPreview(kind: .question, text: question.preview)
        } else if let draft = state.drafts[id]?.text, !draft.isEmpty, visible != id {
            ChatPreview(kind: .draft, text: draft.oneLine)
        } else if let answered, answered.at == at {
            ChatPreview(kind: answered.delivery == .failed ? .failed : .own(answered.tick), text: answered.text.oneLine)
        } else if let call, call.at == at {
            ChatPreview(kind: call.isMissed ? .missedCall : .call, text: call.isMissed ? call.title : call.kind)
        } else {
            message.map { ChatPreview($0, hasLeft: state.leftPhone.contains($0.id)) } ?? ChatPreview(kind: .message, text: "")
        }
        var word = status.listWord
        if status.kind == .writing, ![.question, .draft, .failed].contains(preview.kind) {
            preview = ChatPreview(kind: .typing, text: status.header)
            word = nil
        }
        return ChatRow(id: id, name: name(id), preview: preview, at: at == 0 ? s?.lastActivityAt ?? 0 : at, unread: state.unread(id),
                       isMarkedUnread: unreadChats.contains(id), isOnline: status.isOnline, isWorking: status.isWorking, status: status.header, word: word,
                       canCall: (question != nil || state.canCall(id)) && status.kind != .refused, isPinned: state.settings(id).isPinned, isMuted: state.isMuted(id),
                       isArchived: state.settings(id).isArchived == true, project: s?.project ?? "")
    }

    private static func callRows(_ calls: [CallRecord], _ rows: [ChatRow]) -> [CallRow] {
        let chats = Dictionary(rows.map { ($0.id, $0) }) { $1 }
        var out: [CallRow] = []
        for c in calls.sorted(by: { ($0.at, $0.id) > ($1.at, $1.id) }) {
            if let last = out.last?.call, last.sessionId == c.sessionId, last.isMissed, c.isMissed, Calendar.current.isDate(last.at.date, inSameDayAs: c.at.date) {
                out[out.count - 1].ids.insert(c.id)
            } else {
                out.append(CallRow(call: c, ids: [c.id], name: chats[c.sessionId]?.name ?? c.name, canCall: chats[c.sessionId]?.canCall ?? false))
            }
        }
        return out
    }

    private func refresh(_ t: ThreadModel, _ now: Millis) {
        let messages = state.messages[t.id] ?? []
        var answers: [SentAnswer] = []
        let cards = state.requests.values.filter { $0.sessionId == t.id && !state.isDeleted($0) }.map { r in
            var card = RequestCardModel(request: r, phase: CardPhase(request: r, sent: state.decisions[r.id], now: now))
            guard let sent = state.decisions[r.id] else { return card }
            answers.append(SentAnswer(sent, for: r, phase: card.phase, hasLeft: state.leftPhone.contains(sent.id)))
            // The receipt follows the decided request within moments.
            let counts = sent.receipt?.result == .accepted || sent.receipt == nil && r.status == .decided
            if case .closed(let c) = card.phase, !counts { card.note = c.text }
            return card
        }
        // As it goes on now counts more than an end that was only assumed.
        let live = status(t.id, now).group
        let groups = (state.stepGroups[t.id] ?? []).filter { $0.id != live?.id } + [live].compactMap(\.self)
        if groups.last?.id != t.newestGroup { t.newestGroup = groups.last?.id }
        let items = ThreadItem.build(messages, cards: cards, answers: answers, calls: state.calls.filter { $0.sessionId == t.id }, unread: t.unread, leftPhone: state.leftPhone, groups: groups)
        if items != t.items { t.items = items }
        let question = openRequest(in: t.id, now: now).flatMap { card($0.id, now: now) }
        if question != t.question { t.question = question }
        let quote = state.drafts[t.id]?.quote
        if quote != t.reply { t.reply = quote }
        let takesWords = state.requestInQuestion(t.id, quote: quote, now: now) != nil
        if takesWords != t.takesWords { t.takesWords = takesWords }
        let name = name(t.id), status = status(t.id, now), bar = bar(status, takesWords: takesWords)
        if name != t.name { t.name = name }
        if status != t.status { t.status = status }
        if bar != t.bar { t.bar = bar }
        let settings = state.settings(t.id), isMuted = state.isMuted(t.id, now: now), canCall = (question != nil || state.canCall(t.id)) && status.kind != .refused, project = state.sessions[t.id]?.project ?? ""
        let pinned = settings.pinnedMessages.compactMap { state.message($0, in: t.id) }.map { PinnedMessage(id: $0.id, isMine: $0.author == .user, text: $0.summary, at: $0.createdAt) }
        if settings.isPinned != t.isPinned { t.isPinned = settings.isPinned }
        let isInBackground = state.sessions[t.id]?.isInBackground == true, permissions = state.sessions[t.id]?.permissions ?? .ask
        if permissions != t.permissions { t.permissions = permissions }
        let tuning = state.sessions[t.id]?.tuning, nextTuning = state.sessions[t.id]?.nextTuning
        if tuning != t.tuning { t.tuning = tuning }
        if nextTuning != t.nextTuning { t.nextTuning = nextTuning }
        if isInBackground != t.isInBackground { t.isInBackground = isInBackground }
        if isMuted != t.isMuted { t.isMuted = isMuted }
        if canCall != t.canCall { t.canCall = canCall }
        if project != t.project { t.project = project }
        if pinned != t.pinned { t.pinned = pinned }
        _ = follow(t, now)
    }

    /// Dots, line and waiting row of a chat. Returns when they may change without news.
    private func follow(_ t: ThreadModel, _ now: Millis) -> Millis? {
        let next = t.foot.follow(t.status, state.messages[t.id] ?? [], heardAt: activities.current(t.id, now: now)?.heardAt, now: now)
        if t.foot.showsDots != t.showsDots { t.showsDots = t.foot.showsDots }
        if t.foot.line != t.line { t.line = t.foot.line }
        if t.foot.waiting != t.waiting { t.waiting = t.foot.waiting }
        if t.group != t.status.group { t.group = t.status.group }
        if t.tasks != t.status.tasks { t.tasks = t.status.tasks }
        return next
    }

    /// One clock for all of them; it rests while nothing goes on.
    private func followFeet() {
        footing?.cancel()
        let now = Millis.now
        guard let next = threads.values.compactMap({ follow($0, now) }).min() else { return }
        footing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(max(0, next - .now) + 10))
            if !Task.isCancelled { self?.followFeet() }
        }
    }

    /// Cards must close, muted chats must sound again, and a state that nobody renews must end, on time even when nothing arrives from the Mac.
    private func scheduleExpiry(_ open: [EraRequest], _ now: Millis) {
        expiry?.cancel()
        let ends = state.sessions.keys.compactMap { state.settings($0).mutedUntil }.filter { $0 > now && $0 < now + 14 * 86_400_000 }
        guard let next = (open.map(\.expiresAt) + ends + [activities.nextEnd(after: now)].compactMap(\.self)).min() else { return }
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(max(0, next - now) + 200))
            if !Task.isCancelled { self?.refresh() }
        }
    }

    private func save() {
        guard let url else { return }
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { self?.saveNow(to: url) }
        }
    }

    func flush() { if let url { saving?.cancel(); saveNow(to: url) } }

    private func saveNow(to url: URL) {
        guard isLoaded, let d = try? EraJSON.encode(state) else { return }
        try? d.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

extension ChatMessage {
    /// Did not get through, or the Mac could not understand what was said.
    var isFailed: Bool { author == .user && (delivery == .failed || voice?.isUnclear == true) }

    /// In one line, for quotes, pinned messages and the search.
    var summary: String {
        let words = (author == .user ? text : AgentText.plain(text)).oneLine
        return !words.isEmpty ? words : voice != nil ? String(localized: "Voice message") : attachments.count == 1 && attachments[0].kind == .file ? attachments[0].title : attachments.summary
    }

    /// Those whose name stands in the chat.
    var named: [Attachment] { voice == nil ? attachments.filter { !$0.isVisual } : [] }
}

extension ChatPreview {
    init(_ m: ChatMessage, hasLeft: Bool = false) {
        // A voice message shows its length until the Mac has written down what was said.
        text = if let voice = m.voice, m.text.trimmed.isEmpty { CallTime.clock(max(1, voice.durationMs / 1000)) } else { m.summary }
        kind = m.isFailed ? .failed : m.author == .user ? .own(Tick(m, hasLeft: hasLeft)) : m.voice != nil ? .voice : m.attachments.isEmpty ? .message : .files(word: m.attachments.word)
        symbol = m.voice == nil ? m.attachments.symbol : m.author == .user ? "mic" : nil
    }
}

extension EraRequest {
    /// What the user is asked, in one line.
    var question: String { [prompt, questions.first?.id ?? "", summary, title].map(\.oneLine).first { !$0.isEmpty } ?? "" }

    /// For the chat list. Permissions and plans always ask the same, so there it says what they are about.
    var preview: String {
        let title = QuestionWords.emptyTitles.contains(title) ? nil : title.oneLine
        let about = switch kind {
        case .permission: title
        case .plan: detail.flatMap(AgentText.firstHeading) ?? title
        default: nil as String?
        }
        if let about, !about.isEmpty { return about }
        return [prompt, question].map { AgentText.plain($0).oneLine }.first { !$0.isEmpty } ?? ""
    }
}

extension String {
    var oneLine: String { trimmed.split(whereSeparator: \.isNewline).joined(separator: " ") }

    /// "KASIM", "kasım" and "kasim" are the same word to whoever searches.
    private var folded: String {
        folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "tr_TR")).replacingOccurrences(of: "ı", with: "i")
    }
    func matches(_ search: String) -> Bool { folded.contains(search.folded) }

    /// Where `search` stands, read as `matches` reads it.
    func match(_ search: String) -> Range<String.Index>? {
        let text = folded
        guard let found = text.firstRange(of: search.folded) else { return nil }
        // Letters keep their number when they are folded, but not their size.
        guard let from = index(startIndex, offsetBy: text.distance(from: text.startIndex, to: found.lowerBound), limitedBy: endIndex),
              let to = index(from, offsetBy: text.distance(from: found.lowerBound, to: found.upperBound), limitedBy: endIndex) else { return nil }
        return from..<to
    }

    /// A match far behind would be cut off at the end of the line.
    func starting(near search: String) -> String {
        guard let match = match(search) else { return self }
        let position = distance(from: startIndex, to: match.lowerBound)
        guard position > 20 else { return self }
        // From the beginning of a word.
        let before = prefix(position).suffix(16).drop { $0 != " " }.dropFirst()
        return "…" + before + dropFirst(position)
    }
}
