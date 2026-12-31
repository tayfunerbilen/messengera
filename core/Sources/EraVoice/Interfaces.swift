import EraCore
import Foundation

/// What the service does next in a call.
public struct Step: Sendable, Hashable {
    /// Spoken exactly as written, in the language of the call.
    public var text: String
    public var expects: CallSay.Expects
    /// Transcript of the utterance this step reacts to.
    public var heard: String?
    public var showImage: Int?
    /// Set only when the user has clearly decided. The service commits it first and speaks `text` after that succeeded.
    public var commit: Outcome?
    /// Which helper failed and how, for the log: "interpreter: login", "transcriber: timeout". Never holds words of the user or the request.
    public var problem: String?
    /// Nothing was said, although the phone fell silent for it: it goes on with its last sentence.
    public var resumes = false
    /// What the user has told so far. It counts when they hang up without another word. Nil when only a decision can close the request.
    public var toldSoFar: Outcome?
    /// The same words for a request that stays open: they go to the session when it closes.
    public var asideSoFar: String?
    /// The same two for whoever hangs up before `text` was said: the question that it answers is still theirs.
    public var unheard: Outcome?
    public var unheardAside: String?
    /// This step knows nothing about what was told.
    public var keepsTold = false
    /// Work the user asked for besides a decision that has no room for it, such as a permission. It goes to the session as a message.
    public var aside: String?
    /// The user does not want to talk now: no other matter is brought up either.
    public var endsCall = false
    /// Nobody asks them again for now. Kept through the call until they say something that needs Claude.
    public var putsOff: PutOff?
    /// The yes answers a question that was heard to its end and says itself what it starts, so there was nothing to read back.
    public var answersHeard = false
    /// Something is about to be done on the screen that is shown live: `text` is said meanwhile, and `Conversation.act` does it.
    public var acts = false
    /// Work for the session that starts now, while the same conversation goes on and the user looks. In their words, without what the service adds.
    public var order: String?
    /// What was done on the screen, one line for the chat: "“Ayarlar”a dokundum."
    public var done: [String] = []
    /// Decided, but something may still come: "Yes, and one more thing", or a yes that was for a part only.
    public var goesOn = false
    /// `text` only bridges the time: the answer has to be looked up. The service speaks it and then asks for `look()`.
    public var looks = false
    /// The user wants to see live what the session builds, or not any more. It decides nothing, and `text` says already what comes of it.
    public var live: Bool?
    /// How the utterance was understood, for the log: "tell", "approve, high risk". Never holds words of the user or the request.
    public var trace: String?
    /// How long writing it down and understanding it took, for the log.
    public var listenMs: Int?
    public var thinkMs: Int?
    public init(text: String, expects: CallSay.Expects, heard: String? = nil, showImage: Int? = nil, commit: Outcome? = nil, problem: String? = nil) {
        self.text = text; self.expects = expects; self.heard = heard; self.showImage = showImage; self.commit = commit; self.problem = problem
    }
}

public enum PutOff: Sendable, Hashable {
    /// "I'll check and let you know": the next word is theirs.
    case promise
    /// "I can't talk right now."
    case notNow
    /// The same in a written message, when it holds nothing else.
    public static func written(_ text: String) -> PutOff? { Lexicon.isOnlyPromise(text) ? .promise : nil }
}

/// Short names for the ways a helper can fail.
enum Problem {
    static func category(_ error: any Error) -> String {
        switch error {
        case ClaudeProcess.Failure.login: "login"
        case ClaudeProcess.Failure.refused: "refused"
        case ClaudeProcess.Failure.timeout, Tool.Failure.timeout: "timeout"
        case ClaudeProcess.Failure.ended: "ended"
        case ClaudeInterpreter.Failure.badAnswer: "badAnswer"
        case Tool.Failure.exit(let status): "exit \(status)"
        case is Wave.Unreadable: "badAudio"
        case let e as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile, .executableNotLoadable].contains(e.code): "missing"
        default: "failed"
        }
    }
}

/// The conversation about one request. Methods never throw: a failure becomes a spoken step that asks for a tap.
public protocol Conversation: Sendable {
    /// First thing to say. Also warms up the interpreter. `greets` is false when the call was already about another request.
    func open(greets: Bool) async -> Step
    /// `wav`: 16 kHz mono 16-bit PCM.
    func hear(wav: URL) async -> Step
    /// `spoken`: what the phone was saying when the user began to speak.
    func hear(wav: URL, over spoken: String) async -> Step
    /// The same, and tells what is known before the step is. `spoken` is nil when the phone was silent.
    func hear(wav: URL, over spoken: String?, early: Early) async -> Step
    /// The same for the end of a long talk. `said`: what `write` made of everything before this recording, in order.
    func hear(wav: URL, after said: String, over spoken: String?, early: Early) async -> Step
    /// Writes down a part of a long talk that still goes on. Empty: there were no words in it. Nil: nobody can say what they were.
    func write(part: URL) async -> String?
    /// The user is still talking: finds out what it is about, so that the answer can come sooner. Removes the file.
    func overhear(wav: URL, after said: String) async
    /// Looks up what the last step promised, and answers.
    func look() async -> Step
    /// The user may be done: works on what there is of the recording so far. Nothing of it counts, and the conversation stays as it is, until `hearGuessed`.
    /// Removes the file when it is done with it.
    func guess(wav: URL, over spoken: String?, early: Early) async
    func guess(wav: URL, after said: String, over spoken: String?, early: Early) async
    /// The recording ended just there. Nil when nothing was guessed.
    func hearGuessed() async -> Step?
    /// The user went on, or it was no answer.
    func dropGuess() async
    /// What will probably be said next: the replies to a plain yes and no, or to the options.
    func likelyReplies() async -> [String]
    /// What can be shown live now, and whether it is. Said again whenever it changes.
    func sees(_ live: LiveView) async
    /// What moves the screen that is shown. Nil when nothing is shown, or it can only be looked at.
    func gets(_ hands: (any Hands)?) async
    /// Does what the last step announced with `acts`. Never called for a guess. Safe to cancel between two touches.
    func act() async -> Step
    /// The user spoke into the moving. What was to come after it is not done any more; the step of `act` tells which work that was.
    func cutShort() async
    /// Ends helper processes. Safe to call twice.
    func close() async
}

/// What the service can use before a step is complete. Both may come from a guess that is dropped later, so they must have no effect on the call.
public struct Early: Sendable {
    /// True: the words sound finished and the answer to them is there. False: they end in the middle, or are still being worked on, so that waiting
    /// for more costs nothing. Nil when nobody can say. The last call counts.
    public var heard: @Sendable (Bool?) -> Void
    /// This will probably be said, at least as the beginning.
    public var reply: @Sendable (String) -> Void
    public init(heard: @escaping @Sendable (Bool?) -> Void = { _ in }, reply: @escaping @Sendable (String) -> Void = { _ in }) { self.heard = heard; self.reply = reply }
}

public extension Conversation {
    func gets(_ hands: (any Hands)?) async {}
    func act() async -> Step { Step(text: "", expects: .reply) }
    func cutShort() async {}
    func overhear(wav: URL, after said: String) async { try? FileManager.default.removeItem(at: wav) }
    func hear(wav: URL, over spoken: String) async -> Step { await hear(wav: wav) }
    func hear(wav: URL, over spoken: String?, early: Early) async -> Step { if let spoken { await hear(wav: wav, over: spoken) } else { await hear(wav: wav) } }
    func guess(wav: URL, over spoken: String?, early: Early) async { try? FileManager.default.removeItem(at: wav) }
    func hear(wav: URL, after said: String, over spoken: String?, early: Early) async -> Step { await hear(wav: wav, over: spoken, early: early) }
    func guess(wav: URL, after said: String, over spoken: String?, early: Early) async { await guess(wav: wav, over: spoken, early: early) }
    func write(part: URL) async -> String? { nil }
    func look() async -> Step { Step(text: tx("I couldn't check that just now.", tr: "Buna şu an bakamadım."), expects: .reply) }
    func hearGuessed() async -> Step? { nil }
    func dropGuess() async {}
    func likelyReplies() async -> [String] { [] }
    func sees(_ live: LiveView) async {}
}

/// Added to an instruction that touches something risky, so the agent does not read it as an approval.
/// `RequestTexts.withoutNotes` and the hook of the plugin know how these begin.
public enum ApprovalNote {
    public static var text: String {
        tx("[This is guidance, not approval for anything risky. Before you delete, publish, pay for or send anything, ask the user for approval separately.]",
           tr: "[Bu bir yönlendirme, riskli bir işlem için onay değildir. Silme, yayınlama, ödeme gibi adımlardan önce kullanıcıdan ayrıca onay al.]")
    }
    /// What was read out word for word, and what the user said yes to.
    static func confirmed(_ statements: [String]) -> String {
        let all = statements.joined(separator: " ")
        return tx("[Read out on the phone and approved by the user: “\(all)”]", tr: "[Telefonda okundu ve kullanıcı onayladı: “\(all)”]")
    }
    /// Next to `confirmed`, when there is more that nobody read out.
    static var partly: String { tx("[The approval covers only what was read out. Ask separately before any other risky step.]", tr: "[Onay yalnızca okunan işlem içindir; diğer riskli adımlar için ayrıca onay al.]") }
    /// Read out as well, but the yes was for something else.
    static func refused(_ statements: [String]) -> String {
        let all = statements.joined(separator: " ")
        return tx("[Not approved: “\(all)” Don't do this. Ask separately if it's needed.]", tr: "[Onaylanmadı: “\(all)” Bunu yapma; gerekiyorsa ayrıca sor.]")
    }
    /// The user hung up in the middle of the talk.
    static var undecided: String { tx("[The user hung up before deciding. These words don't approve what you asked for.]", tr: "[Kullanıcı karar vermeden telefonu kapattı; bu sözler sorduğun şeye onay değildir.]") }
    static var unclear: String { tx("[Said on the phone and not fully understood. The transcript may contain mistakes, so ask if you're unsure.]", tr: "[Telefonda söylendi ve tam anlaşılamadı; yazıya dökülürken hata olmuş olabilir. Emin değilsen sor.]") }
}

/// "Wants to delete build": the title of a permission request, from the same source as the spoken sentence.
public enum ActionText {
    public static func wish(tool: String?, detail: String?) -> String? {
        let actions = ActionDescriber.actions(tool: tool, detail: detail)
        let all = ActionDescriber.joined(actions)
        return actions.isEmpty ? nil : Text.withoutFinalMark(Text.asSentence(tx("Wants to \(all)", tr: "\(all) istiyor")))
    }
}

public struct VoiceConfig: Sendable, Hashable {
    public var whisperPath: String
    public var modelPath: String
    public var claudePath: String
    /// Model alias for understanding replies.
    public var claudeModel: String
    /// For finding things out, and for a talk in which nothing is decided: there speed counts most.
    public var quickModel: String
    /// Where the second recogniser lives, see `TinyEar`. Optional.
    public var earFolder: URL?
    public init(whisperPath: String = "/opt/homebrew/bin/whisper-cli", modelPath: String, claudePath: String, claudeModel: String = "opus", quickModel: String = "sonnet", earFolder: URL? = nil) {
        self.whisperPath = whisperPath; self.modelPath = modelPath; self.claudePath = claudePath; self.claudeModel = claudeModel; self.quickModel = quickModel; self.earFolder = earFolder
    }
}

public extension EraRequest {
    /// One question that a bare "evet" answers.
    var isPlainYesNo: Bool { Composer(request: self).isPlainYesNo }
    /// The call screen has something to press: yes and no, or the choices of one question. Only then may the voice speak of the screen.
    var hasButtons: Bool {
        switch kind {
        case .stopped, .talk: false
        case .question: questions.isEmpty ? !choices.isEmpty : questions.count == 1 && !questions[0].choices.isEmpty && !questions[0].allowsMultiple
        case .permission, .plan, .call: !choices.isEmpty || isPlainYesNo
        }
    }
}

public extension RequestKind {
    /// The user's words are the next message to the session; there is nothing on the screen to press.
    var isChat: Bool { self == .stopped || self == .talk }
}
