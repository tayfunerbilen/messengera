import EraCore
import Foundation

/// A decision made on this phone and what the Mac said about it.
struct SentDecision: Codable, Hashable, Sendable {
    var id: String
    var verdict: Decision.Verdict
    var sentAt: Millis
    var receipt: DecisionReceipt?
    /// The user wants to answer again. This one still counts until the Mac has a newer one.
    var isChanging: Bool?
    /// What the user answered, in their own bubble.
    var text: String?
}

/// The picture of a chat, chosen on this phone. Without one it shows the initials on a colour of its own.
struct ChatAvatar: Codable, Hashable, Sendable {
    /// A file of `AvatarStore`.
    var photo: String?
    var emoji: String?
    /// Index into `AvatarColor.all`.
    var color: Int?
}

/// What is written and not sent: the text, and the message it answers.
struct Draft: Codable, Equatable, Sendable {
    var text = ""
    var quote: Quote?
}

/// Everything the app knows about sessions, requests and messages. The Mac is the authority; the phone keeps a copy.
struct ChatState: Codable, Equatable, Sendable {
    var macName = ""
    private(set) var sessions: [String: SessionInfo] = [:]
    private(set) var requests: [String: EraRequest] = [:]
    /// Per session, oldest first.
    private(set) var messages: [String: [ChatMessage]] = [:]
    private(set) var decisions: [String: SentDecision] = [:]
    /// Per session, oldest first: what Claude did between its messages.
    private(set) var stepGroups: [String: [StepGroup]] = [:]
    private(set) var lastRead: [String: Millis] = [:]
    /// Marked by hand, until the chat is opened.
    private(set) var markedUnread: Set<String> = []
    private(set) var drafts: [String: Draft] = [:]
    /// Oldest first.
    private(set) var calls: [CallRecord] = []
    /// Chats the user deleted; only what is newer shows up again.
    private(set) var deletedAt: [String: Millis] = [:]
    private(set) var avatars: [String: ChatAvatar] = [:]
    /// What the user changed about chats and the Mac has not confirmed.
    private(set) var changes: [String: ChatSettings] = [:]
    /// Messages that wait for the upload of their files, or for one before them. Oldest first.
    private(set) var unsent: [String] = []
    /// Messages that were sent again under a new id. The Mac still has the old ones and would bring them back.
    private(set) var removed: [String] = []
    /// Own messages and answers that the relay has, so they are not on this phone any more. The Mac has not confirmed them.
    private(set) var leftPhone: Set<String> = []

    static let keptMessages = 300
    static let keptCalls = 200
    static let keptGroups = 100
    static let keptRemoved = 200

    // MARK: From the Mac

    mutating func apply(_ message: Message, now: Millis = .now) {
        switch message {
        case .snapshot(let s): apply(s, now)
        case .session(let s):
            sessions[s.id] = s.lasting
            dropConfirmedChanges()
        case .request(let r): requests[r.id] = r
        case .chat(let m): receive(m)
        case .steps(let g):
            guard g.since > deletedAt[g.sessionId] ?? 0 else { return }
            let others = (stepGroups[g.sessionId] ?? []).filter { $0.id != g.id }
            stepGroups[g.sessionId] = Array((others.filter { $0.since <= g.since } + [g] + others.filter { $0.since > g.since }).suffix(Self.keptGroups))
        case .receipt(let r):
            if decisions[r.requestId]?.id == r.decisionId { decisions[r.requestId]?.receipt = r }
        case .hello, .callRing, .callSay, .callSpeech, .callHint, .callLive, .callWork, .callShow, .callRequest, .callAnswer, .callUtterance, .callAudio, .callStats, .callEnd, .decision, .syncRequest, .chatChange, .activity, .chatUrgent,
             .startOptions, .startState, .startQuery, .start, .startSettings, .openOnMac, .setPermissions, .stepPreview, .stepQuery, .stepDetail, .gitQuery, .gitReport, .fileQuery, .fileReport,
             .setTuning, .modelQuery, .modelOptions, .usageQuery, .usageReport, .glance, .cardTokens: break
        }
    }

    private mutating func apply(_ s: Snapshot, _ now: Millis) {
        macName = s.macName
        sessions = Dictionary(s.sessions.map { ($0.id, $0.lasting) }) { $1 }
        dropConfirmedChanges()
        let known = Set(s.requests.map(\.id))
        for (id, r) in requests where r.status == .open && !known.contains(id) {
            // The Mac no longer has it open, and this phone missed why.
            requests[id]?.status = r.expiresAt <= now ? .expired : .cancelled
        }
        for r in s.requests { requests[r.id] = r }
        for m in s.messages { receive(m) }
        prune(now)
    }

    private mutating func receive(_ m: ChatMessage) {
        if removed.contains(m.id) { return }
        // What the user said in a call comes from the Mac: they have answered what stands above it. Later copies only bring new ticks.
        if m.author == .user, messages[m.sessionId]?.contains(where: { $0.id == m.id }) != true {
            lastRead[m.sessionId] = max(m.createdAt, lastRead[m.sessionId] ?? 0)
        }
        // The clock of the phone is far ahead and the Mac has corrected the time: what Claude writes next would count as read.
        if m.author == .user, let mine = message(m.id, in: m.sessionId), m.createdAt < mine.createdAt, lastRead[m.sessionId] == mine.createdAt {
            lastRead[m.sessionId] = m.createdAt
        }
        // The Mac has it, for example because the app was stopped right after it had gone out.
        if m.author == .user, m.delivery != .sending { markSent(m.id); leftPhone.remove(m.id) }
        upsert(m)
    }

    private mutating func upsert(_ m: ChatMessage) {
        guard m.createdAt > deletedAt[m.sessionId] ?? 0 else { return }
        var list = messages[m.sessionId] ?? []
        if let i = list.firstIndex(where: { $0.id == m.id }) { list.remove(at: i) }
        let at = list.lastIndex { $0.createdAt <= m.createdAt }.map { $0 + 1 } ?? 0
        list.insert(m, at: at)
        let old = max(0, list.count - Self.keptMessages)
        if old > 0 {
            let kept = Set(settings(m.sessionId).pinnedMessages + unsent)
            list = list.prefix(old).filter { kept.contains($0.id) } + list.dropFirst(old)
        }
        messages[m.sessionId] = list
    }

    private mutating func dropConfirmedChanges() {
        changes = changes.filter { id, mine in (sessions[id]?.settings?.changedAt ?? 0) < mine.changedAt }
    }

    private mutating func prune(_ now: Millis) {
        let old = now - 14 * 86_400_000
        requests = requests.filter { $0.value.createdAt > old || $0.value.status == .open }
        decisions = decisions.filter { requests[$0.key] != nil }
        for (id, list) in messages {
            messages[id] = list.map { m in
                // The relay keeps nothing longer than a week, so this one can no longer arrive.
                guard m.author == .user, m.delivery == .sending, m.createdAt < now - 7 * 86_400_000 else { return m }
                var f = m; f.delivery = .failed; f.failure = .expired; return f
            }
        }
        let waiting = Set(messages.values.joined().lazy.filter { $0.delivery == .sending }.map(\.id))
        unsent.removeAll { !waiting.contains($0) }
        leftPhone.formIntersection(waiting.union(decisions.values.lazy.filter { $0.receipt == nil }.map(\.id)))
    }

    // MARK: From the user

    mutating func add(_ m: ChatMessage) { upsert(m) }
    /// Sent later, in this order.
    mutating func addUnsent(_ m: ChatMessage) { upsert(m); unsent.append(m.id) }
    /// One of its files has reached the relay and has a new id there.
    mutating func replaceAttachment(_ old: String, with new: String, of id: String, in session: String) {
        guard let i = messages[session]?.firstIndex(where: { $0.id == id }), let n = messages[session]?[i].attachments.firstIndex(where: { $0.blobs.contains(old) }) else { return }
        if messages[session]?[i].attachments[n].id == old { messages[session]?[i].attachments[n].id = new } else { messages[session]?[i].attachments[n].poster = new }
    }
    mutating func markSent(_ id: String) { unsent.removeAll { $0 == id } }
    /// The relay has it.
    mutating func markLeft(_ id: String) { leftPhone.insert(id) }
    mutating func removeMessage(_ id: String, in session: String) {
        messages[session]?.removeAll { $0.id == id }
        unsent.removeAll { $0 == id }
        leftPhone.remove(id)
        removed = Array((removed + [id]).suffix(Self.keptRemoved))
    }
    mutating func markFailed(_ id: String, in session: String, _ why: ChatMessage.Failure? = nil) {
        unsent.removeAll { $0 == id }
        leftPhone.remove(id)
        guard let i = messages[session]?.firstIndex(where: { $0.id == id }) else { return }
        messages[session]?[i].delivery = .failed
        messages[session]?[i].failure = why
    }
    mutating func decided(_ d: Decision) {
        guard let r = requests[d.requestId] else { return }
        // Below the question also when the clock of the Mac is ahead.
        let at = max(nextTime(r.sessionId, now: d.createdAt), r.createdAt + 1)
        decisions[r.id] = SentDecision(id: d.id, verdict: d.verdict, sentAt: at, text: r.words(for: d))
        markRead(r.sessionId)
    }
    mutating func changeDecision(on request: String) { decisions[request]?.isChanging = true }
    /// `upTo`: also what arrives later but was written before.
    mutating func markRead(_ session: String, upTo: Millis = 0) {
        // A question may have no message of its own.
        let asked = requests.values.lazy.filter { $0.sessionId == session && $0.status == .open }.map(\.createdAt).max()
        let last = max(messages[session]?.last?.createdAt ?? 0, asked ?? 0, upTo)
        if last > 0 { lastRead[session] = max(last, lastRead[session] ?? 0) }
        markedUnread.remove(session)
    }
    mutating func markUnread(_ session: String) { markedUnread.insert(session) }
    mutating func setAvatar(_ a: ChatAvatar, of session: String) { avatars[session] = a == ChatAvatar() ? nil : a }

    /// Returns all settings of the chat, for the Mac.
    mutating func change(_ session: String, now: Millis = .now, _ edit: (inout ChatSettings) -> Void) -> ChatSettings {
        var s = settings(session)
        edit(&s)
        s.changedAt = max(now, s.changedAt + 1)
        changes[session] = s
        return s
    }

    mutating func setDraft(_ text: String, in session: String) { edit(session) { $0.text = text.trimmed.isEmpty ? "" : text } }
    mutating func setQuote(_ quote: Quote?, in session: String) { edit(session) { $0.quote = quote } }
    private mutating func edit(_ session: String, _ change: (inout Draft) -> Void) {
        var d = drafts[session] ?? Draft()
        change(&d)
        drafts[session] = d == Draft() ? nil : d
    }

    /// Only on this phone. An open question stays with the Mac, which may call about it again.
    mutating func delete(_ session: String) {
        let newest = max(messages[session]?.last?.createdAt ?? 0, requests.values.filter { $0.sessionId == session }.map(\.createdAt).max() ?? 0)
        // Not the time of deleting: a question may be on its way for a while, because its pictures are sent first.
        deletedAt[session] = max(newest, deletedAt[session] ?? 0)
        let gone = Set(messages[session]?.map(\.id) ?? [])
        unsent.removeAll { gone.contains($0) }
        messages[session] = nil
        stepGroups[session] = nil
        lastRead[session] = nil
        drafts[session] = nil
        avatars[session] = nil
        markedUnread.remove(session)
        calls.removeAll { $0.sessionId == session }
        requests = requests.filter { $0.value.sessionId != session || $0.value.status == .open }
        decisions = decisions.filter { requests[$0.key] != nil }
    }

    mutating func add(_ call: CallRecord) {
        guard !calls.contains(where: { $0.id == call.id }) else { return }
        calls = Array((calls + [call]).suffix(Self.keptCalls))
        // The Mac called about a question from a deleted chat: the question comes back with the call.
        if let r = requests[call.requestId], r.status == .open, isDeleted(r) { deletedAt[r.sessionId] = r.createdAt - 1 }
    }
    mutating func removeCalls(_ ids: Set<String>) { calls.removeAll { ids.contains($0.id) } }

    // MARK: Derived

    /// The newest of what the Mac knows and what was changed here.
    func settings(_ session: String) -> ChatSettings {
        let macs = sessions[session]?.settings
        guard let mine = changes[session], mine.changedAt > macs?.changedAt ?? 0 else { return macs ?? ChatSettings(changedAt: 0) }
        return mine
    }
    func isMuted(_ session: String, now: Millis = .now) -> Bool { settings(session).mutedUntil ?? 0 > now }

    /// A session that is over, or where calls were turned off, cannot be called.
    func canCall(_ session: String) -> Bool { sessions[session]?.isEnabled == true }

    func message(_ id: String, in session: String) -> ChatMessage? { messages[session]?.first { $0.id == id } }
    /// An own message that the Mac has not confirmed.
    func onItsWay(_ id: String) -> ChatMessage? { messages.values.lazy.compactMap { $0.last { $0.id == id && $0.author == .user && $0.delivery == .sending } }.first }

    /// Went out a while ago, and the Mac does not have it: it got lost on the way. Oldest first.
    func lost(notIn known: Set<String>, now: Millis = .now) -> [ChatMessage] {
        messages.values.joined()
            .filter { $0.author == .user && $0.delivery == .sending && $0.createdAt < now - 10_000 && !known.contains($0.id) && !unsent.contains($0.id) }
            .sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    var nextUnsent: ChatMessage? { unsent.lazy.compactMap { id in messages.values.lazy.compactMap { $0.first { $0.id == id } }.first }.first }

    /// The time of a new message of the user. It belongs below everything in the chat, also when the clock of the Mac is ahead.
    func nextTime(_ session: String, now: Millis = .now) -> Millis {
        max(now, (messages[session]?.last?.createdAt ?? 0) + 1, (deletedAt[session] ?? 0) + 1)
    }

    /// What Claude wrote, and lines about the chat such as a usage limit. A line about a question belongs to that one.
    private func isNew(_ m: ChatMessage) -> Bool {
        (m.author == .agent || m.author == .system && m.requestId == nil) && m.createdAt > lastRead[m.sessionId] ?? 0
    }

    func firstUnread(_ session: String) -> String? { messages[session]?.first(where: isNew)?.id }

    func isDeleted(_ r: EraRequest) -> Bool { r.createdAt <= deletedAt[r.sessionId] ?? 0 }

    func unread(_ session: String) -> Int { messages[session]?.count(where: isNew) ?? 0 }

    /// The request a chat message is about: the one whose message is quoted. Without a quote the one that waits in this session, if there is only one and it has no answer yet.
    func requestInQuestion(_ session: String, quote: Quote? = nil, now: Millis = .now) -> String? {
        let open = requests.values.filter { $0.sessionId == session && $0.status == .open && $0.expiresAt > now && !isDeleted($0) }
        let quoted = quote.flatMap { message($0.messageId, in: session) }.flatMap { $0.author == .agent ? $0.requestId : nil }
        guard let r = quote == nil ? (open.count == 1 ? open.first : nil) : open.first(where: { $0.id == quoted }), CardPhase(request: r, sent: decisions[r.id], now: now).isActionable else { return nil }
        return r.id
    }

    /// Chats with something the user has not seen; a question counts as seen without an answer.
    func unreadChats(now: Millis = .now) -> Set<String> {
        markedUnread.union(messages.keys.filter { unread($0) > 0 }).union(waiting(now: now).filter { $0.createdAt > lastRead[$0.sessionId] ?? 0 }.map(\.sessionId))
    }

    /// Most urgent first, the same order in which the Mac calls.
    func waiting(now: Millis) -> [EraRequest] {
        requests.values
            .filter { !isDeleted($0) && CardPhase(request: $0, sent: decisions[$0.id], now: now).isActionable }
            .sorted { ($1.risk, $0.createdAt, $0.id) < ($0.risk, $1.createdAt, $1.id) }
    }
}

extension ChatState {
    /// Decodes to nil instead of failing.
    private struct Entry<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) { value = try? T(from: decoder) }
    }

    /// Every field may be missing, so that a file from an older version still opens. An entry that is damaged, or that only a newer version knows,
    /// is left out; it must not take the others with it.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, or empty: T) -> T { (try? c.decode(T.self, forKey: key)) ?? empty }
        func list<T: Decodable>(_ key: CodingKeys) -> [T] { read(key, or: [Entry<T>]()).compactMap(\.value) }
        func entries<T: Decodable>(_ key: CodingKeys) -> [String: T] { read(key, or: [String: Entry<T>]()).compactMapValues(\.value) }
        self.init()
        macName = read(.macName, or: "")
        sessions = (entries(.sessions) as [String: SessionInfo]).mapValues(\.lasting)
        requests = entries(.requests)
        messages = (entries(.messages) as [String: [Entry<ChatMessage>]]).mapValues { $0.compactMap(\.value) }
        decisions = entries(.decisions)
        stepGroups = (entries(.stepGroups) as [String: [Entry<StepGroup>]]).mapValues { $0.compactMap(\.value) }
        lastRead = entries(.lastRead)
        markedUnread = Set(list(.markedUnread))
        // Until December 2026 a draft was only its text.
        drafts = (entries(.drafts) as [String: String]).mapValues { Draft(text: $0) }.merging(entries(.drafts)) { $1 }
        calls = list(.calls)
        deletedAt = entries(.deletedAt)
        avatars = entries(.avatars)
        changes = entries(.changes)
        unsent = list(.unsent)
        removed = list(.removed)
        leftPhone = Set(list(.leftPhone))
    }
}

/// What a request card shows below the question.
enum CardPhase: Equatable, Sendable {
    /// Can be answered. `notice` tells what became of an earlier answer.
    case open(notice: String?)
    /// Signed on this phone, the Mac has not confirmed it.
    case sent(Decision.Verdict, at: Millis)
    case closed(Closed)

    struct Closed: Equatable, Sendable {
        enum Tone: Equatable, Sendable { case positive, negative, neutral }
        var text: String
        var symbol: String
        var tone: Tone
    }

    var isActionable: Bool { if case .open = self { true } else { false } }

    init(request r: EraRequest, sent: SentDecision?, now: Millis) {
        switch r.status {
        case .open:
            if r.expiresAt <= now {
                self = .closed(.init(text: String(localized: "Expired"), symbol: "clock.badge.xmark", tone: .neutral))
            } else if let sent {
                switch sent.receipt?.result {
                case nil where sent.isChanging == true:
                    self = .open(notice: String(localized: "Your last answer hasn't arrived yet."))
                case nil: self = .sent(sent.verdict, at: sent.sentAt)
                case .accepted: self = .closed(Self.result(sent.verdict, r.outcome))
                case .rejected: self = .open(notice: sent.receipt?.message)
                case .alreadyDecided, .expired:
                    self = .closed(.init(text: sent.receipt?.message ?? "", symbol: "info.circle", tone: .neutral))
                }
            } else {
                self = .open(notice: nil)
            }
        case .decided, .applied:
            self = .closed(Self.result(sent?.receipt?.result == .accepted ? sent?.verdict : nil, r.outcome))
        case .resolvedLocally:
            // The Mac says so when the answer came from somewhere else, such as the chat.
            self = .closed(.init(text: r.outcome ?? String(localized: "Answered on your Mac"), symbol: r.outcome == nil ? "desktopcomputer" : "text.bubble", tone: .neutral))
        case .expired: self = .closed(.init(text: String(localized: "Expired"), symbol: "clock.badge.xmark", tone: .neutral))
        case .cancelled: self = .closed(.init(text: String(localized: "No longer waiting for an answer"), symbol: "xmark.circle", tone: .neutral))
        }
    }

    private static func result(_ verdict: Decision.Verdict?, _ outcome: String?) -> Closed {
        let plain = switch verdict {
        case .allow: String(localized: "You approved")
        case .deny: String(localized: "You declined")
        case .answer, .instruct: String(localized: "You answered")
        case nil: String(localized: "Answered")
        }
        let text = outcome ?? plain
        return verdict == .deny
            ? Closed(text: text, symbol: "hand.raised.fill", tone: .negative)
            : Closed(text: text, symbol: "checkmark.circle.fill", tone: .positive)
    }
}

/// What the user did on a request card.
enum Answer: Equatable, Sendable {
    case allow, deny
    case choice(Choice)
    case form([String: [String]])
    case text(String)
}

extension EraRequest {
    /// The Mac gives a label only for yes or no questions below high risk; checked again, because the button must not promise less than it does.
    var yesTitle: String {
        if risk == .high || kind == .plan { return String(localized: "Approve") }
        if let yesLabel, !yesLabel.isEmpty { return yesLabel }
        return kind == .permission ? String(localized: "Allow") : String(localized: "Yes")
    }

    /// A decision in the words of the button that made it.
    func words(for d: Decision) -> String {
        switch d.verdict {
        case .allow: risk == .high || kind == .plan ? String(localized: "I approve") : yesTitle
        case .deny: d.text ?? String(localized: "No")
        case .instruct: d.text ?? ""
        case .answer:
            choices.first { $0.id == d.choiceId }?.label
                ?? questions.compactMap { d.answers[$0.id]?.joined(separator: ", ") }.joined(separator: "\n")
        }
    }

    /// High risk approvals need Face ID; refusing or redirecting never does.
    func channel(for answer: Answer) -> Decision.Channel {
        switch answer {
        case .deny, .text: .tap
        case .allow, .choice, .form: risk == .high ? .biometric : .tap
        }
    }

    func decision(_ answer: Answer, now: Millis = .now) -> Decision {
        var d = Decision(requestId: id, actionHash: actionHash, verdict: .allow, channel: channel(for: answer), createdAt: now)
        switch answer {
        case .allow: break
        case .deny: d.verdict = .deny
        case .choice(let c): d.verdict = .answer; d.choiceId = c.id
        case .form(let a): d.verdict = .answer; d.answers = a
        case .text(let t): d.verdict = .instruct; d.text = t
        }
        return d
    }
}

/// Selections in a multi-question form.
struct QuestionDraft: Equatable, Sendable {
    let questions: [Question]
    private(set) var picked: [String: [String]] = [:]

    init(_ questions: [Question]) { self.questions = questions }

    func isPicked(_ label: String, in q: Question) -> Bool { picked[q.id]?.contains(label) ?? false }

    mutating func toggle(_ label: String, in q: Question) {
        var list = picked[q.id] ?? []
        if let i = list.firstIndex(of: label) {
            list.remove(at: i)
        } else if q.allowsMultiple {
            list.append(label)
        } else {
            list = [label]
        }
        picked[q.id] = list
    }

    /// Nil until every question has an answer. Labels keep the order in which they were offered.
    var answers: [String: [String]]? {
        var out: [String: [String]] = [:]
        for q in questions {
            let list = q.choices.map(\.label).filter { isPicked($0, in: q) }
            guard !list.isEmpty else { return nil }
            out[q.id] = list
        }
        return out
    }
}

extension SessionInfo {
    /// Without what passes: `ActivityStore` has that.
    var lasting: SessionInfo {
        var i = self
        i.isWorking = nil
        i.activity = nil
        return i
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension EraRequest {
    /// Whether two buttons can answer this. A session that merely stopped takes words: "Yes" may mean nothing to its last sentence.
    var takesYesNo: Bool { choices.isEmpty && questions.isEmpty && kind != .stopped }
}
