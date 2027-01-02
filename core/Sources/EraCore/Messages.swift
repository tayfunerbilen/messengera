import Foundation

/// Also the encrypted content of a VoIP push, so the phone can show the caller before it is connected.
public struct CallRing: Codable, Sendable, Hashable {
    public var callId: String
    public var requestId: String
    public var sessionId: String
    /// Caller name: the Claude session's name.
    public var callerName: String
    /// True opens the app on answer, so images can be seen.
    public var hasImages: Bool
    /// After this time the phone must not ring.
    public var expiresAt: Millis
    public init(callId: String, requestId: String, sessionId: String, callerName: String, hasImages: Bool, expiresAt: Millis) {
        self.callId = callId; self.requestId = requestId; self.sessionId = sessionId
        self.callerName = callerName; self.hasImages = hasImages; self.expiresAt = expiresAt
    }
}

/// The service speaks. The phone reads `text` aloud exactly as written.
public struct CallSay: Codable, Sendable, Hashable {
    public enum Expects: String, Codable, Sendable {
        /// Listen for an answer after speaking.
        case reply
        /// Listen for yes or no to the read-back in `text`.
        case confirmation
        /// Do not listen: the voice did not help, the answer is given on the screen. The call stays open.
        case screenApproval
        /// Speak, then hang up.
        case nothing
    }
    public var callId: String
    /// The request this sentence is about. It changes when one call moves on to the next waiting request. Empty while the user talks about a matter of their own.
    public var requestId: String
    /// Increases by one with every CallSay of the call. An utterance answers one turn.
    public var turn: Int
    public var text: String
    public var expects: Expects
    /// What the service heard last, to show on screen.
    public var heard: String?
    /// Attachment number to bring to the front.
    public var showImage: Int?
    /// The interruption was no answer: the phone goes on with the sentence where it stopped. `text` is all of it, in case that is lost.
    public var resumes: Bool?
    /// The Mac reads the text itself: `callSpeech` messages with this turn follow. The phone's own voice only steps in when they do not come.
    public var voice: String?
    /// The Mac understands `callAudio`: the phone sends the answer while it is being spoken. Otherwise it sends a `callUtterance`.
    public var listensLive: Bool?
    /// The Mac looks something up and goes on by itself with the next turn: nobody listens after this text. `expects` is `reply`, for a phone that does not know this.
    public var goesOn: Bool?
    public init(callId: String, requestId: String, turn: Int, text: String, expects: Expects, heard: String? = nil, showImage: Int? = nil, resumes: Bool? = nil, voice: String? = nil, listensLive: Bool? = nil, goesOn: Bool? = nil) {
        self.callId = callId; self.requestId = requestId; self.turn = turn; self.text = text; self.expects = expects
        self.heard = heard; self.showImage = showImage; self.resumes = resumes; self.voice = voice; self.listensLive = listensLive; self.goesOn = goesOn
    }
}

/// A piece of the sound of a `CallSay`, in order.
public struct CallSpeech: Codable, Sendable, Hashable {
    public var callId: String
    public var turn: Int
    /// `VoiceCodec` packets. Empty when there was nothing left to say.
    public var audio: Data
    public var isLast: Bool
    /// The Mac could not go on; the phone reads the text itself.
    public var isBroken: Bool?
    /// So many characters of `CallSay.text` have been said at the end of this piece. Set where a part of the text ends, so that the phone can read the rest itself.
    public var textEnd: Int?
    public init(callId: String, turn: Int, audio: Data, isLast: Bool = false, isBroken: Bool? = nil, textEnd: Int? = nil) {
        self.callId = callId; self.turn = turn; self.audio = audio; self.isLast = isLast; self.isBroken = isBroken; self.textEnd = textEnd
    }
}

/// A voice that the Mac can speak with.
public struct MacVoice: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var isFemale: Bool
    /// Nil: Turkish, from a Mac that knew nothing else.
    public var language: Language?
    public init(id: String, name: String, isFemale: Bool, language: Language? = nil) { self.id = id; self.name = name; self.isFemale = isFemale; self.language = language }
}

public struct CallUtterance: Codable, Sendable, Hashable {
    public var callId: String
    /// The `CallSay.turn` being answered. The service ignores utterances for older turns.
    public var turn: Int
    /// Blob with a WAV file: 16 kHz, mono, 16-bit PCM. Above 90 seconds it is packed by `VoiceCodec`.
    public var audioBlobId: String
    public var durationMs: Int
    /// The user began to speak while the phone was still talking, so the recording may hold the phone's own voice.
    public var interrupts: Bool?
    /// As in `CallVoice`.
    public var heardChars: Int?
    public init(callId: String, turn: Int, audioBlobId: String, durationMs: Int, interrupts: Bool? = nil, heardChars: Int? = nil) {
        self.callId = callId; self.turn = turn; self.audioBlobId = audioBlobId; self.durationMs = durationMs; self.interrupts = interrupts; self.heardChars = heardChars
    }
}

/// What the user is saying, piece by piece. Only sent when `CallSay.listensLive` is set.
public struct CallVoice: Codable, Sendable, Hashable {
    public var callId: String
    /// The `CallSay.turn` being answered.
    public var turn: Int
    /// Which recording of this turn, from 1. Pieces of two recordings must never be put together.
    public var take: Int
    /// Place in the recording, from 0 without a gap.
    public var seq: Int
    /// `VoiceCodec` packets made with `VoiceCodec.micRate`, about 200 ms. Empty when only the marks below matter.
    public var audio: Data
    /// Silence has begun after speech, so the user may be done. Speech that follows goes on in the same recording.
    public var isPause: Bool
    /// The recording is over.
    public var isLast: Bool
    /// Length of the recording up to the end of this piece.
    public var durationMs: Int
    /// As in `CallUtterance`, the same in every piece.
    public var interrupts: Bool?
    /// Set when the user did not hear the text to its end: so many characters of it, at most. With `interrupts` up to where they began to speak;
    /// without it, an earlier answer over the text was lost and this one is asked for again. The same in every piece.
    public var heardChars: Int?
    /// Together with `isLast`: it was noise or is no longer wanted. Nothing in it counts.
    public var isCancelled: Bool?
    public init(callId: String, turn: Int, take: Int, seq: Int, audio: Data, isPause: Bool = false, isLast: Bool = false, durationMs: Int,
                interrupts: Bool? = nil, heardChars: Int? = nil, isCancelled: Bool? = nil) {
        self.callId = callId; self.turn = turn; self.take = take; self.seq = seq; self.audio = audio; self.isPause = isPause; self.isLast = isLast
        self.durationMs = durationMs; self.interrupts = interrupts; self.heardChars = heardChars; self.isCancelled = isCancelled
    }
}

/// What the Mac knows about a recording that it gets as `callAudio`.
public struct CallHint: Codable, Sendable, Hashable {
    public var callId: String
    public var turn: Int
    public var take: Int
    /// The newest piece this is based on. What it says about a pause is void once the user has gone on.
    public var seq: Int
    /// The words up to this pause sound finished, or end in the middle. Nil: not known.
    public var isComplete: Bool?
    /// True: the whole recording is here, up to its last piece. False: something is missing, and the phone sends it as a `callUtterance`.
    public var isReceived: Bool?
    public init(callId: String, turn: Int, take: Int, seq: Int, isComplete: Bool? = nil, isReceived: Bool? = nil) {
        self.callId = callId; self.turn = turn; self.take = take; self.seq = seq; self.isComplete = isComplete; self.isReceived = isReceived
    }
}

/// How one text of the Mac was heard on the phone, for the log of the service.
public struct CallStats: Codable, Sendable, Hashable {
    public var callId: String
    /// The `CallSay.turn` of that text.
    public var turn: Int
    /// From the last sound of the user's voice to the first sound of this text. Nil when it was no answer.
    public var waitMs: Int?
    /// The part of `waitMs` before the phone took the answer for finished.
    public var silenceMs: Int?
    /// How often, and how long in all, the sound was missing in the middle of the text.
    public var gaps: Int
    public var gapMs: Int
    /// How often the text was put on hold because somebody spoke, and how often it then went on because that was no answer.
    public var holds: Int
    public var falseHolds: Int
    /// The phone could tell voices from noise while it said the text. False: only by how loud they were. Nil: it did not listen, or is an older one.
    public var tellsVoices: Bool?
    /// How loud the microphone had the user before this text, and the loudest of everything else. Decibels.
    public var voiceDb: Int?
    public var aroundDb: Int?
    public init(callId: String, turn: Int, waitMs: Int? = nil, silenceMs: Int? = nil, gaps: Int = 0, gapMs: Int = 0, holds: Int = 0, falseHolds: Int = 0, tellsVoices: Bool? = nil, voiceDb: Int? = nil, aroundDb: Int? = nil) {
        self.voiceDb = voiceDb; self.aroundDb = aroundDb
        self.tellsVoices = tellsVoices
        self.callId = callId; self.turn = turn; self.waitMs = waitMs; self.silenceMs = silenceMs
        self.gaps = gaps; self.gapMs = gapMs; self.holds = holds; self.falseHolds = falseHolds
    }
}

public struct CallEnd: Codable, Sendable, Hashable {
    public enum Reason: String, Codable, Sendable {
        case hungUp, declined, unanswered, answeredOnMac, finished, failed, busy
        /// Focus or a system rule stopped the phone from ringing.
        case filtered
    }
    public var callId: String
    public var reason: Reason
    public init(callId: String, reason: Reason) { self.callId = callId; self.reason = reason }
}

public struct CallRef: Codable, Sendable, Hashable {
    public var callId: String
    public init(callId: String) { self.callId = callId }
}

/// The user calls a session. The phone makes the call id; the first `callSay` connects the call.
public struct CallRequest: Codable, Sendable, Hashable {
    public var callId: String
    public var sessionId: String
    /// The open request the call is about. Nil: the user has something to say; what waits for them in that chat is still brought up first.
    public var requestId: String?
    public init(callId: String, sessionId: String, requestId: String? = nil) { self.callId = callId; self.sessionId = sessionId; self.requestId = requestId }
}

/// The user changed something about a chat.
public struct ChatChange: Codable, Sendable, Hashable {
    public var sessionId: String
    public var settings: ChatSettings
    public init(sessionId: String, settings: ChatSettings) { self.sessionId = sessionId; self.settings = settings }
}

public struct PhoneHello: Codable, Sendable, Hashable {
    public enum PushEnvironment: String, Codable, Sendable { case sandbox, production }
    public var deviceName: String
    public var appVersion: String
    public var bundleId: String
    public var voipToken: String?
    public var alertToken: String?
    public var pushEnvironment: PushEnvironment
    /// P-256 public keys, x9.63, base64. The Mac pins them at pairing and refuses changes until re-pairing.
    public var tapKey: String
    public var biometricKey: String
    /// The `MacVoice` the user chose. Nil: the phone speaks with a voice of its own.
    public var voice: String?
    /// Everything that the Mac says and writes for this phone is in this language. Nil: an app from before 2027, which only knew Turkish.
    public var language: Language?
    /// Nil: an app that cannot ask for it yet.
    public var manner: Manner?
    /// The app can play live pictures in a call. Nil: an older one.
    public var showsLive: Bool?
    /// It knows `callWork`.
    public var showsWork: Bool?
    /// The user has a widget, which wants to know how things stand.
    public var showsGlance: Bool?
    public init(deviceName: String, appVersion: String, bundleId: String, voipToken: String?, alertToken: String?,
                pushEnvironment: PushEnvironment, tapKey: String, biometricKey: String, voice: String? = nil, language: Language? = nil, manner: Manner? = nil) {
        self.deviceName = deviceName; self.appVersion = appVersion; self.bundleId = bundleId
        self.voipToken = voipToken; self.alertToken = alertToken; self.pushEnvironment = pushEnvironment
        self.tapKey = tapKey; self.biometricKey = biometricKey; self.voice = voice; self.language = language; self.manner = manner
    }
}

public struct Snapshot: Codable, Sendable, Hashable {
    public var macName: String
    public var sessions: [SessionInfo]
    /// Open requests plus the most recent closed ones.
    public var requests: [EraRequest]
    /// Newest 200 at most, oldest first.
    public var messages: [ChatMessage]
    /// Voices of the Mac, for the settings of the phone.
    public var voices: [MacVoice]?
    /// Nil: an older Mac, which cannot start sessions either.
    public var starts: StartSettings?
    public init(macName: String, sessions: [SessionInfo], requests: [EraRequest], messages: [ChatMessage], voices: [MacVoice]? = nil, starts: StartSettings? = nil) {
        self.macName = macName; self.sessions = sessions; self.requests = requests; self.messages = messages; self.voices = voices; self.starts = starts
    }
}

/// What a notification offers.
public enum AlertKind: String, Codable, Sendable {
    /// Something Claude wrote; also a session that stopped.
    case message
    /// A question with choices, a form or an open question.
    case question
    /// Yes or no with low or medium risk, and nothing left out.
    case yesno
    /// Yes or no with high risk, or with more to read than the notification shows: decided in the chat.
    case decide
    /// The phone rang and nobody answered.
    case missedCall

    /// A kind of a newer service still shows as a notification, without buttons.
    public init(from decoder: any Decoder) throws {
        self = AlertKind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .message
    }
}

/// Encrypted content of an ordinary notification.
public struct AlertContent: Codable, Sendable, Hashable {
    public var title: String
    public var body: String
    public var sessionId: String
    public var requestId: String?
    /// Nil, from an older Mac: `message`.
    public var kind: AlertKind?
    /// The body holds everything the user decides about; nothing was cut.
    public var isComplete: Bool?
    /// Of the request, for a decision from the notification.
    public var actionHash: String?
    /// Words for the yes button.
    public var yesTitle: String?
    public init(title: String, body: String, sessionId: String, requestId: String? = nil, kind: AlertKind? = nil,
                isComplete: Bool? = nil, actionHash: String? = nil, yesTitle: String? = nil) {
        self.title = title; self.body = body; self.sessionId = sessionId; self.requestId = requestId
        self.kind = kind; self.isComplete = isComplete; self.actionHash = actionHash; self.yesTitle = yesTitle
    }
}

/// Everything the two devices say to each other. Encoded as {"type": "...", "body": {...}}.
public enum Message: Sendable, Hashable {
    // Mac to phone
    case snapshot(Snapshot)
    /// Insert or replace by id, as are `request` and `chat`.
    case session(SessionInfo)
    case request(EraRequest)
    case callRing(CallRing)
    case callSay(CallSay)
    case callSpeech(CallSpeech)
    case callHint(CallHint)
    case callLive(CallLive)
    case callWork(CallWork)
    case receipt(DecisionReceipt)
    /// What a session does now.
    case activity(SessionActivity)
    case startOptions(StartOptions)
    case startState(StartState)
    // Phone to Mac
    case hello(PhoneHello)
    case callRequest(CallRequest)
    case callAnswer(CallRef)
    case callUtterance(CallUtterance)
    case callAudio(CallVoice)
    case callStats(CallStats)
    case callShow(CallShow)
    case decision(Decision)
    case syncRequest
    case chatChange(ChatChange)
    case chatUrgent(ChatUrgent)
    /// What can be started? Answered with `startOptions`.
    case startQuery
    case start(StartRequest)
    /// Go on in the Claude app.
    case openOnMac(SessionRef)
    case setPermissions(PermissionChange)
    case setTuning(TuningChange)
    /// How much have the accounts used? Answered with `usageReport`.
    case usageQuery
    /// From the Mac: the answer, and again when something changes while the user looks.
    case usageReport(UsageReport)
    /// From the Mac, for the widgets.
    case glance(Glance)
    /// From the phone, for the card on the lock screen.
    case cardTokens(CardTokens)
    /// Which models are there? Answered with `modelOptions`.
    case modelQuery
    /// The answer of the Mac.
    case modelOptions(ModelOptions)
    /// One that is over.
    case steps(StepGroup)
    case stepPreview(StepPreview)
    case stepQuery(StepQuery)
    /// The answer of the Mac.
    case stepDetail(StepDetail)
    case gitQuery(GitQuery)
    /// The answer of the Mac.
    case gitReport(GitReport)
    case fileQuery(FileQuery)
    /// The answer of the Mac.
    case fileReport(FileReport)
    // Both ways
    case startSettings(StartSettings)
    case chat(ChatMessage)
    /// From the Mac: stop ringing or hang up. From the phone: declined, missed or hung up. Never a decision.
    case callEnd(CallEnd)
}

extension Message: Codable {
    private enum Key: String, CodingKey { case type, body }
    private enum Kind: String, Codable {
        case snapshot, session, request, callRing, callSay, callSpeech, callHint, callLive, callWork, receipt, activity
        case hello, callRequest, callAnswer, callUtterance, callAudio, callStats, callShow, decision, syncRequest, chatChange, chatUrgent, chat, callEnd
        case startOptions, startState, startQuery, start, startSettings, openOnMac, setPermissions, steps, stepPreview, stepQuery, stepDetail, gitQuery, gitReport, fileQuery, fileReport,
             setTuning, modelQuery, modelOptions, usageQuery, usageReport, glance, cardTokens
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        func body<T: Decodable>(_ type: T.Type) throws -> T { try c.decode(T.self, forKey: .body) }
        switch try c.decode(Kind.self, forKey: .type) {
        case .snapshot: self = .snapshot(try body(Snapshot.self))
        case .session: self = .session(try body(SessionInfo.self))
        case .request: self = .request(try body(EraRequest.self))
        case .callRing: self = .callRing(try body(CallRing.self))
        case .callSay: self = .callSay(try body(CallSay.self))
        case .callSpeech: self = .callSpeech(try body(CallSpeech.self))
        case .callHint: self = .callHint(try body(CallHint.self))
        case .callLive: self = .callLive(try body(CallLive.self))
        case .callWork: self = .callWork(try body(CallWork.self))
        case .receipt: self = .receipt(try body(DecisionReceipt.self))
        case .activity: self = .activity(try body(SessionActivity.self))
        case .hello: self = .hello(try body(PhoneHello.self))
        case .callRequest: self = .callRequest(try body(CallRequest.self))
        case .callAnswer: self = .callAnswer(try body(CallRef.self))
        case .callUtterance: self = .callUtterance(try body(CallUtterance.self))
        case .callAudio: self = .callAudio(try body(CallVoice.self))
        case .callStats: self = .callStats(try body(CallStats.self))
        case .callShow: self = .callShow(try body(CallShow.self))
        case .decision: self = .decision(try body(Decision.self))
        case .syncRequest: self = .syncRequest
        case .chatChange: self = .chatChange(try body(ChatChange.self))
        case .chatUrgent: self = .chatUrgent(try body(ChatUrgent.self))
        case .chat: self = .chat(try body(ChatMessage.self))
        case .callEnd: self = .callEnd(try body(CallEnd.self))
        case .startOptions: self = .startOptions(try body(StartOptions.self))
        case .startState: self = .startState(try body(StartState.self))
        case .startQuery: self = .startQuery
        case .start: self = .start(try body(StartRequest.self))
        case .openOnMac: self = .openOnMac(try body(SessionRef.self))
        case .setPermissions: self = .setPermissions(try body(PermissionChange.self))
        case .setTuning: self = .setTuning(try body(TuningChange.self))
        case .modelQuery: self = .modelQuery
        case .usageQuery: self = .usageQuery
        case .usageReport: self = .usageReport(try body(UsageReport.self))
        case .glance: self = .glance(try body(Glance.self))
        case .cardTokens: self = .cardTokens(try body(CardTokens.self))
        case .modelOptions: self = .modelOptions(try body(ModelOptions.self))
        case .steps: self = .steps(try body(StepGroup.self))
        case .stepPreview: self = .stepPreview(try body(StepPreview.self))
        case .stepQuery: self = .stepQuery(try body(StepQuery.self))
        case .stepDetail: self = .stepDetail(try body(StepDetail.self))
        case .gitQuery: self = .gitQuery(try body(GitQuery.self))
        case .gitReport: self = .gitReport(try body(GitReport.self))
        case .fileQuery: self = .fileQuery(try body(FileQuery.self))
        case .fileReport: self = .fileReport(try body(FileReport.self))
        case .startSettings: self = .startSettings(try body(StartSettings.self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        func put<T: Encodable>(_ kind: Kind, _ body: T) throws {
            try c.encode(kind, forKey: .type); try c.encode(body, forKey: .body)
        }
        switch self {
        case .snapshot(let b): try put(.snapshot, b)
        case .session(let b): try put(.session, b)
        case .request(let b): try put(.request, b)
        case .callRing(let b): try put(.callRing, b)
        case .callSay(let b): try put(.callSay, b)
        case .callSpeech(let b): try put(.callSpeech, b)
        case .callHint(let b): try put(.callHint, b)
        case .callLive(let b): try put(.callLive, b)
        case .callWork(let b): try put(.callWork, b)
        case .receipt(let b): try put(.receipt, b)
        case .activity(let b): try put(.activity, b)
        case .hello(let b): try put(.hello, b)
        case .callRequest(let b): try put(.callRequest, b)
        case .callAnswer(let b): try put(.callAnswer, b)
        case .callUtterance(let b): try put(.callUtterance, b)
        case .callAudio(let b): try put(.callAudio, b)
        case .callStats(let b): try put(.callStats, b)
        case .callShow(let b): try put(.callShow, b)
        case .decision(let b): try put(.decision, b)
        case .syncRequest: try c.encode(Kind.syncRequest, forKey: .type)
        case .chatChange(let b): try put(.chatChange, b)
        case .chatUrgent(let b): try put(.chatUrgent, b)
        case .chat(let b): try put(.chat, b)
        case .callEnd(let b): try put(.callEnd, b)
        case .startOptions(let b): try put(.startOptions, b)
        case .startState(let b): try put(.startState, b)
        case .startQuery: try c.encode(Kind.startQuery, forKey: .type)
        case .start(let b): try put(.start, b)
        case .openOnMac(let b): try put(.openOnMac, b)
        case .setPermissions(let b): try put(.setPermissions, b)
        case .setTuning(let b): try put(.setTuning, b)
        case .modelQuery: try c.encode(Kind.modelQuery, forKey: .type)
        case .usageQuery: try c.encode(Kind.usageQuery, forKey: .type)
        case .usageReport(let b): try put(.usageReport, b)
        case .glance(let b): try put(.glance, b)
        case .cardTokens(let b): try put(.cardTokens, b)
        case .modelOptions(let b): try put(.modelOptions, b)
        case .steps(let b): try put(.steps, b)
        case .stepPreview(let b): try put(.stepPreview, b)
        case .stepQuery(let b): try put(.stepQuery, b)
        case .stepDetail(let b): try put(.stepDetail, b)
        case .gitQuery(let b): try put(.gitQuery, b)
        case .gitReport(let b): try put(.gitReport, b)
        case .fileQuery(let b): try put(.fileQuery, b)
        case .fileReport(let b): try put(.fileReport, b)
        case .startSettings(let b): try put(.startSettings, b)
        }
    }
}
