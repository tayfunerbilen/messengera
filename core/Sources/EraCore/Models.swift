import Foundation

/// Milliseconds since 1970. Every time value on the wire uses this.
public typealias Millis = Int64

public extension Millis {
    static var now: Millis { Millis(Date().timeIntervalSince1970 * 1000) }
    var date: Date { Date(timeIntervalSince1970: Double(self) / 1000) }
}

public enum Role: String, Codable, Sendable {
    case mac, phone
    public var peer: Role { self == .mac ? .phone : .mac }
}

public enum RequestKind: String, Codable, Sendable {
    /// The agent called on purpose (`call_user` tool or `era call`).
    case call
    /// Claude Code wants permission to use a tool.
    case permission
    /// AskUserQuestion.
    case question
    /// ExitPlanMode.
    case plan
    /// The turn ended and the last message seems to need an answer.
    case stopped
    /// The user called on their own to say something. Exists only during that call and never reaches the phone.
    case talk
}

/// Set by the service from the real action, never lowered because a model said so.
public enum Risk: String, Codable, Sendable, Comparable {
    /// One clear spoken answer is enough.
    case low
    /// The service reads the decision back and needs a clear spoken "yes", or a tap.
    case medium
    /// A tap needs the biometric key. In a call the service reads out exactly what will happen, and a clear spoken "yes" to that counts.
    case high

    private var rank: Int { self == .low ? 0 : self == .medium ? 1 : 2 }
    public static func < (a: Risk, b: Risk) -> Bool { a.rank < b.rank }
}

public enum RequestStatus: String, Codable, Sendable {
    case open
    /// A decision was accepted, the session has not picked it up yet.
    case decided
    /// The session received the decision.
    case applied
    /// The user answered on the Mac first.
    case resolvedLocally
    case expired
    case cancelled

    public var isOpen: Bool { self == .open }
}

public struct Choice: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var label: String
    public var detail: String?
    public init(id: String, label: String, detail: String? = nil) {
        self.id = id; self.label = label; self.detail = detail
    }
}

/// One question of AskUserQuestion. `id` is the exact question text, as Claude Code keys answers by it.
public struct Question: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var header: String?
    public var choices: [Choice]
    public var allowsMultiple: Bool
    public init(id: String, header: String? = nil, choices: [Choice], allowsMultiple: Bool = false) {
        self.id = id; self.header = header; self.choices = choices; self.allowsMultiple = allowsMultiple
    }
}

/// `id` is also the relay blob id. `number` is what the user says aloud ("the second picture"), from 1.
public struct Attachment: Codable, Sendable, Hashable, Identifiable {
    /// How the phone shows it. A picture is only what every iPhone can draw; an SVG, for example, is a file.
    public enum Kind: Sendable { case image, video, audio, file }
    public var id: String
    public var number: Int
    public var name: String
    public var mime: String
    public var size: Int
    public var width: Int?
    public var height: Int?
    /// Of a video or a sound.
    public var durationMs: Int?
    /// Loudness of a sound from 0 to 100, for the waveform; at most 60 values.
    public var levels: [Int]?
    /// The blob with a still picture (JPEG) of a video.
    public var poster: String?
    public init(id: String, number: Int, name: String, mime: String, size: Int, width: Int? = nil, height: Int? = nil,
                durationMs: Int? = nil, levels: [Int]? = nil, poster: String? = nil) {
        self.id = id; self.number = number; self.name = name; self.mime = mime
        self.size = size; self.width = width; self.height = height
        self.durationMs = durationMs; self.levels = levels; self.poster = poster
    }

    public var kind: Kind {
        switch mime {
        case "image/png", "image/jpeg": .image
        case "video/mp4": .video
        case let m where m.hasPrefix("audio/"): .audio
        default: .file
        }
    }
    /// Every blob that belongs to it.
    public var blobs: [String] { [id] + [poster].compactMap(\.self) }
}

public extension [Attachment] {
    /// "Photo", "3 videos", "report.pdf", "4 files": what stands in a chat list and a notification when there are no words.
    var summary: String {
        guard let first else { return "" }
        let kinds = Set(map(\.kind))
        let files = tx("\(count) files", tr: "\(count) dosya")
        guard kinds.count == 1 else { return files }
        guard count > 1 else {
            return switch first.kind {
            case .image: tx("Photo", tr: "Fotoğraf")
            case .video: "Video"
            case .audio: tx("Audio", tr: "Ses kaydı")
            case .file: first.name
            }
        }
        return switch first.kind {
        case .image: tx("\(count) photos", tr: "\(count) fotoğraf")
        case .video: tx("\(count) videos", tr: "\(count) video")
        case .audio: tx("\(count) audio files", tr: "\(count) ses kaydı")
        case .file: files
        }
    }
}

public struct EraRequest: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var sessionId: String
    public var sessionName: String
    public var kind: RequestKind
    public var status: RequestStatus
    public var risk: Risk
    /// Short heading, for lists and notifications.
    public var title: String
    /// Two to four sentences meant to be spoken.
    public var summary: String
    /// What the user must decide, as one spoken question.
    public var prompt: String
    /// The exact command, recipient, diff or plan. Always shown on screen, never only spoken.
    public var detail: String?
    /// What of the detail the chat does not show yet, because it arrived as messages while Claude wrote it. Nil: nothing of it did.
    /// Only for the chat: the decision is about the whole detail.
    public var newDetail: String?
    public var toolName: String?
    /// For `call` requests that offer fixed answers.
    public var choices: [Choice]
    /// For `question` requests.
    public var questions: [Question]
    public var attachments: [Attachment]
    /// Words for the yes button, such as "Yes, send it". Nil for high risk and for choices.
    public var yesLabel: String?
    /// Binds a decision to exactly this action. See `EraRequest.computeActionHash`.
    public var actionHash: String
    public var createdAt: Millis
    public var expiresAt: Millis
    /// Set once decided: what was understood, in plain words.
    public var outcome: String?
    /// It is about something to look at: the live picture comes by itself once the call is answered. No part of what is decided.
    public var isLive: Bool?

    public init(id: String = UUID().uuidString.lowercased(), sessionId: String, sessionName: String, kind: RequestKind,
                status: RequestStatus = .open, risk: Risk, title: String, summary: String, prompt: String,
                detail: String? = nil, newDetail: String? = nil, toolName: String? = nil, choices: [Choice] = [], questions: [Question] = [],
                attachments: [Attachment] = [], yesLabel: String? = nil, createdAt: Millis = .now, expiresAt: Millis, outcome: String? = nil, isLive: Bool? = nil) {
        self.isLive = isLive
        self.id = id; self.sessionId = sessionId; self.sessionName = sessionName; self.kind = kind
        self.status = status; self.risk = risk; self.title = title; self.summary = summary; self.prompt = prompt
        self.detail = detail; self.newDetail = newDetail; self.toolName = toolName; self.choices = choices; self.questions = questions
        self.attachments = attachments; self.yesLabel = yesLabel; self.createdAt = createdAt; self.expiresAt = expiresAt; self.outcome = outcome
        self.actionHash = ""
        self.actionHash = computeActionHash()
    }
}

public struct SessionInfo: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    /// Folder name of the project.
    public var project: String
    /// `/callme on` is active.
    public var isEnabled: Bool
    /// The session's plugin is connected right now, so chat messages can be delivered.
    public var isOnline: Bool
    /// For apps that do not know `activity`: words for the chat are being written now.
    public var isWorking: Bool?
    public var lastActivityAt: Millis
    /// What the user changed about the chat. `name` holds the user's own name already. Nil: nothing was changed.
    public var settings: ChatSettings?
    /// Why `isOnline` is false or the chat takes no messages. Nil: it can be reached, or an older Mac does not say.
    public var absence: SessionAbsence?
    /// Only inside a `snapshot`; between them it comes as a message of its own. Nil: the Mac does not know it.
    public var activity: SessionActivity?
    /// It was begun from the phone and runs on the Mac without the Claude app. It can be opened there.
    public var isInBackground: Bool?
    /// Only with `isInBackground`. Nil: `.ask`.
    public var permissions: PermissionMode?
    /// What Claude works with now. Nil: the session has not said it.
    public var tuning: Tuning?
    /// What the user has chosen since. It counts once Claude has finished what it does.
    public var nextTuning: Tuning?
    public init(id: String, name: String, project: String, isEnabled: Bool, isOnline: Bool, isWorking: Bool? = nil, lastActivityAt: Millis = .now, settings: ChatSettings? = nil,
                absence: SessionAbsence? = nil, activity: SessionActivity? = nil) {
        self.id = id; self.name = name; self.project = project; self.isEnabled = isEnabled
        self.isOnline = isOnline; self.isWorking = isWorking; self.lastActivityAt = lastActivityAt; self.settings = settings
        self.absence = absence; self.activity = activity
    }
}

/// What the user changed about one chat. The phone sends all of it with every change; the Mac keeps it, so a new installation of the app finds it again.
public struct ChatSettings: Codable, Sendable, Hashable {
    /// Replaces the name of the session everywhere: in the lists, for the caller, in notifications. Nil: the session's own name.
    public var name: String?
    public var isPinned: Bool
    /// Out of the chat list, and kept for good. Nothing else changes: its questions still arrive and ring. Nil: no.
    public var isArchived: Bool?
    /// No rings and no sound until then. Requests still arrive in the chat.
    public var mutedUntil: Millis?
    /// Ids, the one pinned last at the end.
    public var pinnedMessages: [String]
    /// The clock of the phone. An older change never replaces a newer one.
    public var changedAt: Millis
    public static let maxName = 40, maxPinnedMessages = 20
    public init(name: String? = nil, isPinned: Bool = false, isArchived: Bool? = nil, mutedUntil: Millis? = nil, pinnedMessages: [String] = [], changedAt: Millis = .now) {
        self.name = name; self.isPinned = isPinned; self.isArchived = isArchived; self.mutedUntil = mutedUntil; self.pinnedMessages = pinnedMessages; self.changedAt = changedAt
    }
}

/// The message that another one answers, with enough of its text to show and pass on when the message itself is gone.
public struct Quote: Codable, Sendable, Hashable {
    public var messageId: String
    public var author: ChatMessage.Author
    /// At most `maxText` characters.
    public var text: String
    public static let maxText = 300
    public init(messageId: String, author: ChatMessage.Author, text: String) {
        self.messageId = messageId; self.author = author; self.text = text.count > Self.maxText ? text.prefix(Self.maxText - 1) + "…" : text
    }
}

/// Makes a message a voice message. Its only attachment is the recording (AAC in an m4a file); `text` is empty until the Mac has written down what was said.
public struct VoiceNote: Codable, Sendable, Hashable {
    public var durationMs: Int
    /// Loudness from 0 to 100 over the recording, for the waveform; at most 60 values.
    public var levels: [Int]
    /// The Mac could not understand it; nothing went to the session.
    public var isUnclear: Bool?
    public static let maxDurationMs = 300_000, mime = "audio/mp4"
    public init(durationMs: Int, levels: [Int], isUnclear: Bool? = nil) { self.durationMs = durationMs; self.levels = levels; self.isUnclear = isUnclear }
}

public struct ChatMessage: Codable, Sendable, Hashable, Identifiable {
    public enum Author: String, Codable, Sendable { case agent, user, system }
    public enum Delivery: String, Codable, Sendable {
        /// Written on the phone, not yet confirmed by the Mac.
        case sending
        /// The Mac has it; Claude has not read it yet.
        case queued
        /// Claude has read it: it entered the conversation, and the next step began with it.
        case delivered
        case failed
    }
    /// Why it failed. Nil: not known.
    public enum Failure: String, Sendable, OpenWord {
        /// `/callme off`, or calls were never on in that session.
        case off
        /// Nobody opened the session on the Mac for a week.
        case expired
        /// The picture or the recording did not reach the Mac.
        case file
        /// Nobody could understand the recording.
        case unclear
        case tooLarge
        /// Claude Code did not take it.
        case refused
    }
    /// What a `queued` message is still waiting for before Claude could read it.
    public enum Stage: String, Sendable, OpenWord {
        /// Its files are on their way to the Mac.
        case file
        /// The recording is being written down.
        case transcribing
    }
    public var id: String
    public var sessionId: String
    public var author: Author
    public var text: String
    public var attachments: [Attachment]
    public var requestId: String?
    /// True when the text is a transcript of something said during a call.
    public var isSpoken: Bool
    public var delivery: Delivery
    public var createdAt: Millis
    public var quote: Quote?
    public var voice: VoiceNote?
    public var failure: Failure?
    public var stage: Stage?
    /// Characters of `text`. The Mac cuts what is longer, so the phone does not send it.
    public static let maxText = 20_000
    public init(id: String = UUID().uuidString.lowercased(), sessionId: String, author: Author, text: String,
                attachments: [Attachment] = [], requestId: String? = nil, isSpoken: Bool = false,
                delivery: Delivery = .delivered, createdAt: Millis = .now, quote: Quote? = nil, voice: VoiceNote? = nil,
                failure: Failure? = nil, stage: Stage? = nil) {
        self.id = id; self.sessionId = sessionId; self.author = author; self.text = text
        self.attachments = attachments; self.requestId = requestId; self.isSpoken = isSpoken
        self.delivery = delivery; self.createdAt = createdAt; self.quote = quote; self.voice = voice
        self.failure = failure; self.stage = stage
    }
}

/// A decision made by touching the screen. Spoken decisions are made inside the service.
public struct Decision: Codable, Sendable, Hashable, Identifiable {
    public enum Verdict: String, Codable, Sendable {
        /// Approve a permission, a plan or a yes/no call.
        case allow
        case deny
        /// Answer with `answers` (question) or `choiceId` (call with choices).
        case answer
        /// Free text the agent should follow instead.
        case instruct
    }
    public enum Channel: String, Codable, Sendable { case tap, biometric }

    public var id: String
    public var requestId: String
    public var actionHash: String
    public var verdict: Verdict
    public var choiceId: String?
    /// Question id (its text) to chosen labels or free text.
    public var answers: [String: [String]]
    public var text: String?
    public var channel: Channel
    public var createdAt: Millis
    /// P-256 ECDSA over `signingPayload`, DER, base64. Made with the key that matches `channel`.
    public var signature: String

    public init(id: String = UUID().uuidString.lowercased(), requestId: String, actionHash: String, verdict: Verdict,
                choiceId: String? = nil, answers: [String: [String]] = [:], text: String? = nil,
                channel: Channel, createdAt: Millis = .now, signature: String = "") {
        self.id = id; self.requestId = requestId; self.actionHash = actionHash; self.verdict = verdict
        self.choiceId = choiceId; self.answers = answers; self.text = text; self.channel = channel
        self.createdAt = createdAt; self.signature = signature
    }
}

public struct DecisionReceipt: Codable, Sendable, Hashable {
    public enum Result: String, Codable, Sendable {
        case accepted, alreadyDecided, expired, rejected
    }
    public var decisionId: String
    public var requestId: String
    public var result: Result
    /// In the language of the phone, ready to show.
    public var message: String
    public init(decisionId: String, requestId: String, result: Result, message: String) {
        self.decisionId = decisionId; self.requestId = requestId; self.result = result; self.message = message
    }
}

/// The final answer to a request, as the waiting session receives it.
public struct Outcome: Codable, Sendable, Hashable {
    public var verdict: Decision.Verdict
    public var choiceId: String?
    public var choiceLabel: String?
    /// Question id (its text) to chosen labels or free text.
    public var answers: [String: [String]]?
    /// The user's own words when they spoke or typed.
    public var text: String?
    public var spoken: Bool
    public init(verdict: Decision.Verdict, choiceId: String? = nil, choiceLabel: String? = nil,
                answers: [String: [String]]? = nil, text: String? = nil, spoken: Bool) {
        self.verdict = verdict; self.choiceId = choiceId; self.choiceLabel = choiceLabel
        self.answers = answers; self.text = text; self.spoken = spoken
    }
}
