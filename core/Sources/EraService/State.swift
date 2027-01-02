import EraCore
import Foundation

/// What the plugin or the CLI sends to create a request.
public struct RequestInput: Codable, Sendable {
    /// A plain string is accepted too.
    public struct ChoiceInput: Codable, Sendable {
        public var id: String?
        public var label: String
        public var detail: String?
        public init(id: String? = nil, label: String, detail: String? = nil) { self.id = id; self.label = label; self.detail = detail }
        enum CodingKeys: String, CodingKey { case id, label, detail }
        public init(from decoder: Decoder) throws {
            if let s = try? decoder.singleValueContainer().decode(String.self) { self.init(label: s); return }
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(id: try c.decodeIfPresent(String.self, forKey: .id), label: try c.decode(String.self, forKey: .label),
                      detail: try c.decodeIfPresent(String.self, forKey: .detail))
        }
    }
    public struct QuestionInput: Codable, Sendable {
        public var id: String
        public var header: String?
        public var choices: [ChoiceInput]?
        public var allowsMultiple: Bool?
    }
    public var sessionId: String
    public var cwd: String
    public var kind: RequestKind
    public var title: String?
    public var summary: String?
    public var prompt: String?
    public var detail: String?
    public var newDetail: String?
    public var toolName: String?
    public var toolInput: JSONValue?
    public var choices: [ChoiceInput]?
    public var questions: [QuestionInput]?
    /// Paths. `era` puts the files in their place before the service sees it.
    public var images: [String]?
    public var files: [HandedFile]?
    /// Made by the caller, so that asking twice makes one request.
    public var requestId: String?
    public var risk: Risk?
    public var yesLabel: String?
    /// The call is about something to look at live.
    public var live: Bool?
    /// A later process of the session brings the answer to Claude.
    public var outlives: Bool?
    /// For a stopped session: the user was just on the phone about it, so it only waits in the chat.
    public var quiet: Bool?
    public init(sessionId: String, cwd: String, kind: RequestKind) { self.sessionId = sessionId; self.cwd = cwd; self.kind = kind }

    static func choices(_ list: [ChoiceInput]?) -> [Choice] {
        (list ?? []).enumerated().map { Choice(id: $1.id ?? String($0 + 1), label: $1.label, detail: $1.detail) }
    }
}

struct StoredRequest: Codable, Sendable {
    var request: EraRequest
    var files: [LocalFile] = []
    /// The phone has been told, attachments included.
    var isPublished = false
    /// Created by a plugin session; otherwise somebody runs `era call`.
    var isFromPlugin: Bool
    /// The caller stays connected until it has an answer. When it is gone, nobody would receive one.
    var needsWaiter = false
    var waiterGoneSince: Millis?
    /// The answer still counts when the process that asked has ended, see `takeUp`.
    var outlives: Bool?
    /// It was decided when nobody waited.
    var isUnheard: Bool?
    var outcome: Outcome?
    /// Told in a call that ended before the decision; goes to the session together with it.
    var told: String?
    var decisionId: String?
    var attempts = 0
    /// Its place in the chat, see `stamp`. `request.createdAt` stays the time of this Mac.
    var shownAt: Millis?
    /// When it was answered on the screen, by the clock of the phone: the answer stands there in the chat.
    var answeredAt: Millis?
    /// Its notification made no sound, because it was going to ring.
    var isAlertQuiet: Bool?
    /// It would have rung, had the user not said that they come back by themselves, or just talked about it.
    var isPutOff: Bool?
    /// Next ring; nil means chat only.
    var ringAt: Millis?
    var closedAt: Millis?
}

struct StoredSession: Codable, Sendable {
    /// `info.name` is what the user called the chat, if they did.
    var info: SessionInfo
    /// The session's own name.
    var ownName: String?
    var cwd: String
    var hasPlugin: Bool
    var offlineSince: Millis?
    var mutedUntil: Millis?
    /// The user said they will come back by themselves. Until they do, or for some hours, a question at the end of a turn stays in the chat; a real call still rings.
    var putOffUntil: Millis?
    /// Why it is not online; `info.absence` is what the phone gets.
    var away: SessionAbsence?
    /// Claude Code itself, for the case that it ends while this service is not running.
    var process: ProcessMark?
    /// Of `info.nextTuning`: the session says with it that it has done that.
    var tuningOrder: String?
    /// What it builds, as far as that can be shown live.
    var live: LiveNote?

    /// `/callme off` stands above everything else.
    mutating func setAway(_ reason: SessionAbsence.Reason?, at t: Millis) {
        away = reason.map { away?.reason == $0 ? away! : SessionAbsence(reason: $0, since: t) }
        if hasPlugin, !info.isEnabled { if info.absence?.reason != .off { info.absence = SessionAbsence(reason: .off, since: t) } }
        else { info.absence = away }
    }

    mutating func setOwnName(_ name: String) {
        ownName = name
        info.name = info.settings?.name ?? name
    }
    /// Calls stay away, because the user declined one or muted the chat.
    var quietUntil: Millis { max(mutedUntil ?? 0, info.settings?.mutedUntil ?? 0) }
}

struct StoredMessage: Codable, Sendable {
    var message: ChatMessage
    var files: [LocalFile] = []
    var isPublished = true
    /// Arrives without a sound: one of many that Claude writes in a row.
    var isQuiet: Bool?
    /// From the phone: its pictures or its voice are still being fetched and read.
    var isArriving: Bool?
    /// When that has taken too long.
    var arrivesBy: Millis?
    /// Pictures from the phone, in the inbox folder.
    var pictures: [String]?
    /// Videos from there.
    var videos: [PhoneVideo]?
}

struct InboxItem: Codable, Sendable {
    /// The message in the chat, or an id of its own when `text` is set.
    var messageId: String
    var sessionId: String
    /// Our own clock; the phone's may be wrong, and the message may have waited there for days.
    var receivedAt: Millis
    /// Given to the plugin, not confirmed yet.
    var handedOutAt: Millis?
    /// Instead of the text of the message: what the user asked for in a call besides the decision. It answers no request.
    var text: String?
    /// A decision that was just given has to reach the session first; until then these words would pass for the answer.
    var heldUntil: Millis?
    /// The user is in a call and waits for it, so it enters the turn that runs.
    var isNow: Bool?
}

struct PairedPhone: Codable, Sendable {
    var hello: PhoneHello
    var pairedAt: Millis
    var lastSeenAt: Millis
    /// The environment Apple accepted, when it is not the one the phone named.
    var workingEnvironment: PhoneHello.PushEnvironment?
    var card: CardState?

    /// An app that names none knows only Turkish.
    var language: Language { hello.language ?? .tr }
}

/// Kept for a decline that arrives after its ring was over.
struct RecentRing: Codable, Sendable {
    var callId: String
    var requestId: String
    var sessionId: String
    var at: Millis
}

/// An approval that was under way for a while. It counts at `until`, unless a newer decision arrives first.
struct HeldDecision: Codable, Sendable {
    var decision: Decision
    var until: Millis
}

struct ServiceState: Codable, Sendable {
    var version = 1
    var phone: PairedPhone?
    var requests: [StoredRequest] = []
    var sessions: [StoredSession] = []
    var messages: [StoredMessage] = []
    var inbox: [InboxItem] = []
    /// Known after a crash, so the phone can be told that the call is over.
    var currentCallId: String?
    /// The last rings, oldest first.
    var recentRings: [RecentRing]?
    var heldDecisions: [HeldDecision]?
    /// The account of each copy of Claude, by the folder in which it keeps its data.
    var accounts: [String: String]?
    /// Sessions that begin on the Mac come to the phone by themselves.
    var startsAutomatically: Bool?
    /// Folders that were made for new projects. Nobody was asked whether to trust them, because they began empty.
    var madeFolders: [String]?
    /// Sessions that Claude Code runs under this service, with the data folder of the copy of Claude that was chosen for them ("" for none).
    var background: [String: String]?
    /// Those of them that were at work when this service ended them, and when that was.
    var cut: [String: Millis]?
    /// As Claude Code named them last.
    var models: ModelOptions?
    /// The account of `claude` first.
    var usage: [AccountUsage]?

    static let maxMessages = 400
    static let maxClosed = 40

    mutating func prune(now: Millis) {
        let old = now - 7 * 86_400_000
        let closed = requests.filter { !$0.request.status.isOpen }.sorted { ($0.closedAt ?? 0) > ($1.closedAt ?? 0) }
        let keep = Set(closed.prefix(Self.maxClosed).filter { ($0.closedAt ?? 0) > old }.map(\.request.id))
        requests.removeAll { !$0.request.status.isOpen && !keep.contains($0.request.id) }
        let waiting = Set(inbox.map(\.messageId))
        if messages.count > Self.maxMessages {
            let cut = messages.count - Self.maxMessages
            let pinned = Set(sessions.flatMap { $0.info.settings?.pinnedMessages ?? [] })
            messages = messages.enumerated().filter { $0.offset >= cut || waiting.contains($0.element.message.id) || pinned.contains($0.element.message.id) }.map(\.element)
        }
        let used = Set(requests.map(\.request.sessionId) + inbox.map(\.sessionId))
        // One that is open on the Mac may be silent for weeks and still take messages.
        sessions.removeAll { $0.info.lastActivityAt < old && !($0.hasPlugin && $0.info.isOnline) && !used.contains($0.info.id) && $0.info.settings?.isPinned != true && $0.info.settings?.isArchived != true }
    }
}

final class StateStore: Sendable {
    let url: URL
    /// What is on the disk. The service looks around every few seconds, mostly without a change.
    private let written = Box<Data?>(nil)
    init(url: URL) { self.url = url }

    /// A damaged file is set aside instead of stopping the service. The second value tells the caller about it.
    func load() -> (ServiceState, String?) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (ServiceState(), nil) }
        do { return (try EraJSON.decode(ServiceState.self, from: Data(contentsOf: url)), nil) }
        catch {
            let aside = url.deletingPathExtension().appendingPathExtension(tx("damaged", tr: "bozuk") + "-\(Millis.now).json")
            try? FileManager.default.moveItem(at: url, to: aside)
            return (ServiceState(), aside.lastPathComponent)
        }
    }
    /// Only the service calls it, one after the other.
    func save(_ s: ServiceState) throws {
        let d = try EraJSON.encode(s)
        guard d != written.value else { return }
        try SafeFile.write(d, to: url)
        written.value = d
    }
}
