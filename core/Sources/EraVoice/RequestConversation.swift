import EraCore
import Foundation

/// The call about one request. The model proposes, this code decides.
/// `whisper`: a warm server, shared by all calls.
public func makeConversation(request: EraRequest, history: [ChatMessage], config: VoiceConfig, whisper: WhisperServer? = nil) -> any Conversation {
    RequestConversation(
        request: request,
        transcriber: WhisperTranscriber(whisperPath: config.whisperPath, modelPath: config.modelPath, server: whisper),
        interpreter: ClaudeInterpreter(claudePath: config.claudePath, model: config.claudeModel, request: request, history: history),
        secondEar: config.earFolder.flatMap(TinyEar.init),
        written: written(before: request, history))
}

/// The first words of a call about this request, before there is a conversation.
public func opening(of request: EraRequest) -> String { Composer(request: request).opening(greets: true) }

/// In a call of the user's own: the last messages. Otherwise those of the turn that ended with the request; the danger may stand in one of them.
func written(before request: EraRequest, _ history: [ChatMessage]) -> String {
    let messages: [ChatMessage]
    switch request.kind {
    case .talk: messages = history.filter { $0.author == .agent }.suffix(10)
    case .stopped:
        // By place, not by time: with a phone clock that is ahead, the chat runs ahead of the request's own time.
        let end = history.firstIndex { $0.requestId == request.id && $0.author == .agent }
        let before = (end.map { Array(history[..<$0]) } ?? history.filter { $0.createdAt <= request.createdAt }).filter { $0.author != .system }
        messages = before.reversed().prefix { $0.author == .agent }.reversed()
    default: messages = []
    }
    return messages.map(\.text).joined(separator: "\n")
}

public actor RequestConversation: Conversation {
    private struct Pending {
        var outcome: Outcome
        /// What would be done, in plain Turkish.
        var statement: String
        /// The question after it.
        /// Neither this nor the statement holds a word like "evet" or "doğru": heard while the phone speaks, it has to be the user's.
        var ask = "Onaylıyor musun?"
        /// Said after the commit succeeded.
        var done: String
        /// What the user told in this very sentence. It joins the other notes with the yes, and is gone with the no.
        var fresh: [Note] = []
        /// No decision: the notes are the message.
        var isWords = false
        /// The call continues after the yes.
        var goesOn = false
        /// A yes to something risky takes along what was read out, word for word.
        var isReadOut = false
        /// Read out as well, but the user named only a part. A stopped session and a call do that part alone.
        var left: [String] = []
        /// All that was asked, in case "yalnızca bunu mu?" gets the answer "ikisini de". Holds one or nothing.
        var whole: [Pending] = []
        /// The user was asked about these once more, because they cannot be left out.
        var steps: [String]?
        /// The phone has said all of the statement; what it says after that may be shorter.
        var isHeard = false
    }
    /// Something the user told that will be passed on, whatever is decided.
    private struct Note {
        /// Our own question, when the words mean nothing without it: "Evet."
        var asked: String?
        var said: [String]
        /// The wish in full; nil for a report or an opinion, where the user's own words say it best.
        var wish: String?
        /// It was read out and the user said yes.
        var isConfirmed = false
        /// Said along with an approval that was read out and never got its yes.
        var isBesideOpenApproval = false
        var text: String { wish ?? (asked.map { "“\($0)” soruna cevabım: " } ?? "") + said.map(Text.asSentence).joined(separator: " ") }
        var isRisky: Bool { wish.map(WordRisk.isRiskyInstruction) ?? false }
    }
    private enum Stage { case reply, confirming(Pending), finished }

    private let request: EraRequest
    private let transcriber: any Transcriber
    private let interpreter: any Interpreter
    private let secondEar: (any SecondEar)?
    private let composer: Composer
    private let terms: [String]
    /// What the session wrote lately, next to the request itself.
    private let written: String

    /// All that a turn of the call may change. One value, so that a guess can work on a copy of it.
    private struct Memory {
        var stage = Stage.reply
        var lastSpoken = ""
        var notes: [Note] = []
        /// How often the model kept the call going.
        var turnsBack = 0
        var failures = 0
        /// The words being answered were also among those the phone was saying.
        var mayBeEcho = false
        /// What the phone can have said at most when the user spoke into it.
        var cutAt: String?
        /// The first words of the call, and whether the phone got to say what they are about.
        var opening = ""
        var isMatterHeard = false
        /// What the user said about coming back, until they ask for something.
        var putsOff: PutOff?
        /// What the second recogniser made of the last words, when it differs.
        var also: String?
        /// The question of `request.questions` that is being asked.
        var current = 0
        var answers: [String: [String]] = [:]
        /// What the user said to each question.
        var ownWords: [String] = []
        /// The way of the last utterance, for the log.
        var trace = ""
    }
    private var memory = Memory()
    private var stage: Stage { get { memory.stage } set { memory.stage = newValue } }
    private var lastSpoken: String { get { memory.lastSpoken } set { memory.lastSpoken = newValue } }
    private var notes: [Note] { get { memory.notes } set { memory.notes = newValue } }
    private var turnsBack: Int { get { memory.turnsBack } set { memory.turnsBack = newValue } }
    private var failures: Int { get { memory.failures } set { memory.failures = newValue } }
    private var mayBeEcho: Bool { get { memory.mayBeEcho } set { memory.mayBeEcho = newValue } }
    private var cutAt: String? { get { memory.cutAt } set { memory.cutAt = newValue } }
    private var current: Int { get { memory.current } set { memory.current = newValue } }
    private var answers: [String: [String]] { get { memory.answers } set { memory.answers = newValue } }
    private var ownWords: [String] { get { memory.ownWords } set { memory.ownWords = newValue } }
    private var trace: String { get { memory.trace } set { memory.trace = newValue } }

    /// Work on a recording that may go on: another conversation with a copy of the memory, so that it leaves no trace when it is dropped.
    private struct Guess { let copy: RequestConversation; let work: Task<Step, Never> }
    private var guess: Guess?
    /// The model is at work. Its number changes with every turn, for what comes late.
    private var thinking: Int?
    private var turnsAsked = 0
    private var lastAsked: UUID?

    /// The last thing said ended with the request's own question, so a bare "evet" answers that question.
    private var hasJustAsked: Bool { lastSpoken.hasSuffix(question) }
    /// It ended with another question, so an "evet" may be about that one.
    private var hasAskedElse: Bool { ownQuestion != nil && !lastSpoken.hasSuffix(shortQuestion) }
    /// The user is not asked for leave to do anything. Whatever they say is simply the next message to the session.
    private let isReport: Bool
    private static let maxTurnsBack = 12

    public init(request: EraRequest, transcriber: any Transcriber, interpreter: any Interpreter, secondEar: (any SecondEar)? = nil, written: String = "") {
        self.request = request; self.transcriber = transcriber; self.interpreter = interpreter; self.secondEar = secondEar; self.written = written
        composer = Composer(request: request, written: written)
        terms = Vocabulary.terms(for: request)
        isReport = request.kind == .talk || request.kind == .stopped && RiskPolicy.isReport(prompt: request.prompt, detail: "\(request.detail ?? "")\n\(request.summary)")
    }

    private var isQuestionnaire: Bool { request.kind == .question && !request.questions.isEmpty }
    private var choices: [Choice] { isQuestionnaire ? request.questions[current].choices : request.choices }
    private var allowsMultiple: Bool { isQuestionnaire && request.questions[current].allowsMultiple }
    private var question: String { isQuestionnaire ? composer.question(current) : composer.question() }
    /// Nobody repeats a long question word for word.
    private var shortQuestion: String {
        if request.kind == .talk { return notes.isEmpty ? "Ne yapmamı istersin?" : "Başka bir şey var mı?" }
        guard question.count > 120 else { return question }
        let last = Text.sentences(Text.speakable(isQuestionnaire ? request.questions[current].id : request.prompt, limit: .max)).last { $0.hasSuffix("?") }
        return last.flatMap { $0.count <= 120 ? $0 : nil } ?? "Ne diyorsun?"
    }
    /// The session reads the user's words like a message; there is nothing on the screen to press.
    private var isChat: Bool { request.kind.isChat }
    /// The words themselves are the answer: they need no decision and start nothing on their own.
    private var takesWords: Bool { isChat || request.kind == .call }

    // MARK: Conversation

    public func open(greets: Bool = true) -> Step {
        let (transcriber, interpreter) = (transcriber, interpreter)
        // Both warm up while the phone reads the opening.
        Task { await interpreter.warmUp() }
        Task { await transcriber.prepare() }
        memory.opening = composer.opening(greets: greets)
        return say(memory.opening, .reply, image: request.attachments.first { $0.kind == .image }?.number)
    }

    public func hear(wav: URL) async -> Step { await hear(wav: wav, over: nil, early: Early()) }
    public func hear(wav: URL, over spoken: String) async -> Step { await hear(wav: wav, over: spoken, early: Early()) }

    public func hear(wav: URL, over spoken: String?, early: Early) async -> Step {
        await dropGuess()
        let started = ContinuousClock.now
        var step = await react(to: wav, over: spoken, early)
        if step.commit == nil { (step.toldSoFar, step.asideSoFar) = soFar }
        step.thinkMs = max(0, Self.ms(since: started) - (step.listenMs ?? 0))
        return step
    }

    private static func ms(since t: ContinuousClock.Instant) -> Int { Int((ContinuousClock.now - t) / .milliseconds(1)) }

    // MARK: Guessing

    public func guess(wav: URL, over spoken: String?, early: Early) async {
        await dropGuess()
        let copy = RequestConversation(request: request, transcriber: transcriber, interpreter: interpreter, secondEar: secondEar, written: written)
        await copy.take(memory)
        let choices = choices
        guess = Guess(copy: copy, work: Task {
            defer { try? FileManager.default.removeItem(at: wav) }
            let step = await copy.hear(wav: wav, over: spoken, early: early)
            guard !Task.isCancelled else { return step }
            // It was no answer, and the voice rests until the phone knows.
            if step.resumes { early.heard(true) } else if !step.text.isEmpty { early.reply(step.text) }
            if let words = step.heard, await copy.hasAskedTheModel, Completeness.of(words, choices: choices) != false { early.heard(true) }
            return step
        })
    }

    public func hearGuessed() async -> Step? {
        guard let g = guess else { return nil }
        guess = nil
        let step = await g.work.value
        memory = await g.copy.memory
        return step
    }

    public func dropGuess() async {
        guard let g = guess else { return }
        guess = nil
        g.work.cancel()
        // The model has read those words, or is about to.
        if let turn = await g.copy.lastAsked { await interpreter.forget(turn) }
    }

    private func take(_ m: Memory) { memory = m }
    private var hasAskedTheModel: Bool { turnsAsked > 0 }

    /// Runs `work` and forgets what it did.
    private func trial(_ work: () -> Step?) -> Step? {
        let before = memory
        defer { memory = before }
        return work()
    }

    public func likelyReplies() async -> [String] {
        let said = choices.isEmpty ? ["Evet.", "Hayır."] : choices.prefix(3).map(\.label)
        // Most answers come after the question.
        return said.compactMap { words in trial { memory.isMatterHeard = true; return if case .step(let s) = plain(words, also: nil) { s } else { nil } }?.text }
    }

    /// Intent and reply are known, the rest is not. Only what then can be said without a read-back is worth making.
    private func foresee(_ i: Interpretation, _ text: String, _ turn: Int, _ early: Early) {
        guard thinking == turn, let step = trial({ decide(i, text) }), step.expects != .confirmation, step.expects != .screenApproval else { return }
        early.reply(step.text)
    }

    // MARK: Hearing

    private func react(to wav: URL, over spoken: String?, _ early: Early) async -> Step {
        if case .finished = stage { return Step(text: "Cevabını zaten aldım.", expects: .nothing) }
        async let second = secondEar?.hear(wav: wav)
        let started = ContinuousClock.now
        let heard: Heard
        do { heard = try await transcriber.transcribe(wav: wav, terms: terms) } catch {
            var step = again("Sesini yazıya dökemedim.")
            step.problem = "transcriber: \(Problem.category(error))"
            return step
        }
        let listenMs = Self.ms(since: started)
        noteHeard(over: spoken)
        switch heard {
        case .silence, .unclear:
            if spoken != nil { return resumed }
            // Nothing more came after the decision.
            if request.kind == .talk, notes.isEmpty, heard == .silence, lastSpoken.hasSuffix("Başka bir şey var mı?") {
                var step = say("Tamam.", .nothing)
                step.endsCall = true
                return step
            }
            // They have told everything and only did not say goodbye.
            if hasOnlyNotes, !isConfirming { return commit(told("Tamam, hepsini aldım.")) }
            return again(heard == .silence ? "Seni duyamadım." : "Söylediğini duyamadım.")
        case .text(let text):
            mayBeEcho = spoken.map { Self.isPart(text, of: $0) || Self.isOurAsk(text, in: $0) } ?? false
            cutAt = spoken
            defer { mayBeEcho = false; cutAt = nil }
            // The phone may have heard itself. Only the name of an option can also come from the user, and it is read back then.
            if mayBeEcho {
                if case .confirming = stage { return resumed }
                if ChoiceMatcher.exact(text, choices: choices) == nil { return resumed }
            }
            let also = await second.flatMap { Text.words($0).isEmpty || Text.words($0) == Text.words(text) ? nil : $0 }
            memory.also = also
            var step = await answer(to: text, also: also, early)
            step.putsOff = step.commit?.verdict == .allow || step.commit?.verdict == .answer ? nil : memory.putsOff
            step.heard = text
            step.listenMs = listenMs
            // They may have meant all of it, or are about to say more: the call does not end on that.
            if step.commit != nil { step.goesOn = step.goesOn || Lexicon.endsWithMore(text) }
            step.trace = [trace, step.commit.map { "commits \($0.verdict.rawValue)" } ?? (step.endsCall ? "ends" : step.expects.rawValue)].joined(separator: ", ")
            if let n = ChoiceMatcher.imageNumber(text), request.attachments.contains(where: { $0.number == n && $0.kind == .image }) { step.showImage = n }
            return step
        }
    }

    /// Keeps what the phone has said to its end.
    private func noteHeard(over spoken: String?) {
        if lastSpoken == memory.opening {
            // The words "İzin veriyor musun?" tell nothing; what it is about stands before them.
            let end = request.kind == .permission || request.kind == .plan ? question.count + 1 : 0
            // Compared by its words: the phone may have said something else before it. A question that was too long to be spoken whole was not heard.
            if composer.asksAll, spoken?.contains(String(lastSpoken.dropLast(end))) ?? true { memory.isMatterHeard = true }
        }
        if case .confirming(var p) = stage, !p.isHeard, lastSpoken.contains(p.statement), spoken?.contains(p.statement) ?? true {
            p.isHeard = true
            stage = .confirming(p)
        }
    }

    private var resumed: Step {
        var step = Step(text: lastSpoken, expects: .reply)
        step.resumes = true
        return step
    }

    static func isPart(_ text: String, of spoken: String) -> Bool {
        let words = Text.words(text), all = Text.words(spoken)
        guard !words.isEmpty, words.count <= all.count else { return words.isEmpty }
        return (0...(all.count - words.count)).contains { Array(all[$0..<$0 + words.count]) == words }
    }

    /// Whisper makes "Onaylıyorum" of our own "Onaylıyor musun?" when the sound breaks off in the middle. The same goes for "İzin veriyor musun?".
    static func isOurAsk(_ text: String, in spoken: String) -> Bool {
        let words = Text.words(text)
        let said = words.joined(separator: " "), ours = Text.words(spoken).joined(separator: " ")
        for ask in ["izin veriyor", "kabul ediyor"] where ours.contains(ask) && Text.matches(said, "^\(ask)(um|uz)?( mu(sun(uz)?)?)?$") { return true }
        return words.contains { $0.hasPrefix("onayliyor") } && words.allSatisfy { Text.matches($0, "^(onayliyor(um|uz)?|mu(sun(uz)?)?)$") } && Text.words(spoken).contains("onayliyor")
    }

    public func close() async {
        guess?.work.cancel()
        guess = nil
        await interpreter.close()
    }

    // MARK: Understanding

    /// A clear answer needs no model: faster, and nothing to misread. `ask`: only the model can say what it means; `isYes` when only what the yes starts is missing.
    private enum Plain { case step(Step), ask(isYes: Bool) }

    private func plain(_ text: String, also: String?) -> Plain {
        trace = "matched"
        var isYes = false
        /// Not when the other recogniser heard the opposite.
        func match(about: String) -> YesNo {
            let first = YesNo.match(text, about: about), second = also.map { YesNo.match($0, about: about) } ?? .other
            // "Evet, silme" is no plain "no", but it is no yes either.
            if first == .yes, let also, Lexicon.hasNegation(also) { return .other }
            return first != .other && second != .other && first != second ? .other : first
        }
        // "Evet" to "Başka bir şey var mı?" only says that more is coming.
        if !isConfirming, Text.folded(ownQuestion ?? lastSpoken).contains("baska bir sey var mi"), Lexicon.announcesMore(text) {
            failures = 0
            return .step(say("Dinliyorum.", .reply))
        }
        if case .confirming(let pending) = stage {
            // "Yalnızca bunu mu onaylıyorsun?" "Hayır, ikisini de."
            if var whole = pending.whole.first, Lexicon.meansAll(text) || pending.left.contains(where: { ReadBack.alsoNames($0, text) }) {
                whole.outcome.text = [whole.outcome.text, Text.asSentence(text)].compactMap { $0 }.joined(separator: " ")
                return .step(confirm(whole))
            }
            switch match(about: pending.statement) {
            case .yes: return .step(confirmed(pending, text))
            case .no: return .step(pending.outcome.verdict == .allow && pending.fresh.isEmpty ? refuse(pending, text) : startOver())
            case .other:
                if Lexicon.missedIt(text) { return .step(say("\(pending.statement) \(pending.ask)", .confirmation)) }
                if isPlainPart(text, also, of: pending.statement, { divided(pending, $0) }) { return .step(confirmed(pending, text)) }
            }
        } else if request.risk == .high, !isReport, !isQuestionnaire, choices.isEmpty,
                  case let all = composer.riskyApproval(), isPlainPart(text, also, of: all, { ReadBack.divide(composer.steps(all), by: $0) }) {
            // They approve one of several things before anything was read out.
            return .step(approve(text, isCertain: true))
        } else if composer.isPlainYesNo, hasJustAsked, !isReport {
            switch match(about: composer.approval()) {
            // "Devam edeyim mi?" and "Bu adımları uygulayayım mı?" hide what is dangerous: the model can say best what the yes would start.
            case .yes where request.risk == .high && isChat && !WordRisk.actions(composer.approval()): isYes = true
            case .yes: return .step(approve(text, isCertain: true))
            case .no: return .step(deny(text, reason: nil))
            case .other: break
            }
        } else if let i = ChoiceMatcher.exact(text, choices: choices) {
            return .step(choose([i], text, note: nil))
        }
        return .ask(isYes: isYes)
    }

    private func answer(to text: String, also: String?, _ early: Early) async -> Step {
        let isYes: Bool
        let isGrave = if case .confirming(let p) = stage { needsAllHeard(p) } else { request.risk == .high }
        switch plain(text, also: also) {
        case .step(let s):
            let isComplete = Completeness.of(text, choices: choices)
            if isGrave, isComplete == true, let o = s.commit, o.verdict != .deny {
                // It cannot be taken back, so an "ama" after a breath still gets its time: the phone ends after about 0.9 s instead of 0.5 s.
                Task { try? await Task.sleep(for: .milliseconds(350)); early.heard(true) }
            } else { early.heard(isComplete) }
            return s
        case .ask(let yes):
            // The model needs longer than any pause in a sentence, so leaving the user that time costs nothing. `guess` says when it is ready.
            early.heard(false)
            isYes = yes
        }
        let readBack: String? = if case .confirming(let p) = stage { p.statement } else { nil }
        // While several answers are confirmed, a correction may be about any of the questions.
        let isReview = readBack != nil && isQuestionnaire && request.questions.count > 1
        let turn = InterpreterTurn(
            question: isReview ? "Cevapların doğru mu?" : question, options: isReview ? [] : choices, allowsMultiple: allowsMultiple,
            readBack: readBack, review: isReview ? request.questions.map { ReviewedAnswer(question: $0, answer: (answers[$0.id] ?? []).joined(separator: ", ")) } : [], lastSpoken: lastSpoken,
            heardOnly: cutAt.flatMap { $0.count < lastSpoken.count ? $0 : nil },
            saidBefore: notes.flatMap(\.said), mayAskBack: turnsBack < Self.maxTurnsBack, userSaid: text, alsoHeard: also)
        turnsAsked += 1
        lastAsked = turn.id
        let number = turnsAsked
        thinking = number
        defer { thinking = nil }
        do {
            let i = try await interpreter.interpret(turn) { i in Task { await self.foresee(i, text, number, early) } }
            thinking = nil
            trace = i.intent.rawValue + (i.isDone ? "" : "+")
            return isYes ? approve(text, action: trusted(i.action), isCertain: true) : decide(i, text)
        } catch {
            trace = "failed"
            // The session understands the words itself.
            var step = isYes ? approve(text, isCertain: true) : isChat ? passOn(text, "Tamam, söylediklerini aynen iletiyorum.") : again("Cevabını şu an yorumlayamıyorum.")
            step.problem = "interpreter: \(Problem.category(error))"
            return step
        }
    }

    /// "Silme işlemini onaylıyorum" after a deletion and a publication needs no model, unless the other recogniser heard something else.
    private func isPlainPart(_ text: String, _ also: String?, of statement: String, _ divide: (String) -> (yes: [String], rest: [String])?) -> Bool {
        let words = ReadBack.withoutOnly(text)
        guard Text.words(text).count <= 8, !text.contains("?"), Lexicon.confirms(words, statement), !Lexicon.changesTheAction(words), !Lexicon.hasCondition(words),
              !Lexicon.postpones(words, statement), let part = divide(text) else { return false }
        return also.map { !Lexicon.hasNegation($0) && divide($0)?.yes == part.yes } ?? true
    }

    private func decide(_ i: Interpretation, _ text: String) -> Step {
        switch i.intent {
        case .tell, .deny: if Lexicon.promises(text) { memory.putsOff = .promise }
        case .later: memory.putsOff = memory.putsOff == .promise || Lexicon.promises(text) || Lexicon.willLook(text) ? .promise : .notNow
        // Claude has something to do, and they wait for it.
        case .instruct, .approve, .choose: memory.putsOff = nil
        case .ask, .unclear: break
        }
        switch i.intent {
        case .unclear:
            // Asking a second time helps nobody; the session has the whole story and can make sense of it.
            if isChat, failures >= 1, !isConfirming { return passOn(text, "Tamam, söylediklerini aynen iletiyorum.") }
            return again("Bunu tam anlayamadım.")
        case .later:
            // Like hanging up: nothing is decided, and the session gets what was told right away.
            if takesWords, let words = soFar.0 {
                stage = .finished
                var step = say("Tamam, söylediklerini ilettim.", .nothing)
                step.commit = words
                step.endsCall = true
                return step
            }
            var step = say(request.kind == .talk ? "Tamam." : sentence(i.reply, text) ?? "Tamam, sonra bakarsın. Cevabını sohbetten de yazabilirsin.", .nothing)
            step.endsCall = true
            return step
        case .ask: return reply(to: i, text)
        case .tell: return tell(i, text)
        case .deny:
            if isReport { return tell(i, text) }
            return deny(text, reason: i.instruction, reply: i.reply)
        case .choose:
            guard select(i.question) else { return again("Hangi soruyu değiştirmek istediğini anlayamadım.") }
            let picked = i.choices.map { $0 - 1 }
            guard !picked.isEmpty, Set(picked).count == picked.count, picked.allSatisfy(choices.indices.contains), picked.count == 1 || allowsMultiple else {
                return again("Hangi seçeneği istediğini anlayamadım.")
            }
            let note = i.instruction.flatMap { restates($0, picked) ? nil : $0 }
            return choose(picked, text, note: note)
        case .instruct:
            guard select(i.question) else { return again("Hangi soruyu değiştirmek istediğini anlayamadım.") }
            return instruct(i, text)
        case .approve:
            // "Tamam ama önce rengi mavi yap" and "sakın silme" are no approval, whatever the model says.
            let words = if case .confirming(let p) = stage { Lexicon.withoutOnlyThat(text, p.statement) } else { text }
            let asked = if case .confirming(let p) = stage { p.statement } else { "\(request.prompt) \(request.summary) \(request.detail ?? "")" }
            let isPlain = !Lexicon.changesTheAction(words) && !Lexicon.postpones(words, asked) && (i.instruction != nil || !Lexicon.hasCondition(words))
            let extra = i.instruction.map { Note(said: [text], wish: checked($0, text).wish) }
            if case .confirming(var pending) = stage {
                // Two have to agree that it was a yes: the model and the words.
                // "Yayınlamayı da onaylıyorum" is no yes to a mere deletion.
                if ReadBack.addsDanger(text, to: pending.isWords ? pending.fresh.last?.wish ?? "" : pending.statement), i.instruction == nil { return pending.isWords ? instruct(i, text) : again("Emin olamadım.") }
                guard isPlain, Lexicon.confirms(words, pending.statement) else { return i.instruction != nil ? instruct(i, text) : again("Emin olamadım.") }
                if let extra {
                    guard pending.outcome.verdict == .allow else { return instruct(i, text) }
                    pending.fresh.append(extra)
                    if extra.isRisky {
                        pending.statement += " Ayrıca şunu iletiyorum: \(extra.text)"
                        return confirm(pending)
                    }
                    pending.done = "Tamam, onayını aldım, diğerini de not ettim."
                }
                return confirmed(pending, text)
            }
            // Praise for something that asked for no leave. Only what the model can name, and what is risky, counts as waiting for a yes.
            if isReport {
                if isPlain, let action = trusted(i.action), WordRisk.actions(action) { return approve(text, action: action, extra: extra, isCertain: false) }
                // The model names nothing, but the chat does. Better read out than passed on as a yes that does not count.
                if isPlain, request.kind == .talk, Text.matches(Text.folded(text), "\\bonay(l|im)\\w*|\\bizin ver"),
                   case let all = Text.sentences(Text.speakable(written, limit: .max)), let i = all.lastIndex(where: { WordRisk.actions($0) && WordRisk.asksForGoAhead($0) }) {
                    // "Yeni sürüm hazır. Canlıya almak için onayını bekliyorum.": the sentence before says what.
                    return approve(text, action: "Şunun için onay veriyorsun: \(all[max(0, i - 1)...i].map(Text.asSentence).joined(separator: " "))", extra: extra, isCertain: false)
                }
                // "Sil o tabloyu" is an order of its own, whatever the model calls it.
                return WordRisk.isRiskyInstruction(text) ? instruct(Interpretation(.instruct, reply: i.reply, isDone: i.isDone), text) : tell(i, text)
            }
            guard choices.isEmpty, !isQuestionnaire else { return again("Hangi seçeneği istediğini anlayamadım.") }
            guard isPlain else { return i.instruction != nil ? instruct(i, text) : again("Onay mı verdin, emin olamadım.") }
            return approve(text, action: trusted(i.action), extra: extra, isCertain: Lexicon.hasAffirmation(text) && !hasAskedElse)
        }
    }

    private var isConfirming: Bool { if case .confirming = stage { true } else { false } }

    // MARK: What the user tells

    /// A report, an opinion, an answer with content.
    private func tell(_ i: Interpretation, _ text: String) -> Step {
        // They look at it while the line stays open: no word of that is an answer, and the same question again would only push them.
        if !i.isDone, turnsBack < Self.maxTurnsBack, Lexicon.asksToWait(text) {
            failures = 0
            turnsBack += 1
            // A read-back that was cut off is not waiting for a yes any more: it comes again after it.
            if case .confirming(let p) = stage, !p.isHeard { stage = .reply }
            return say("Tamam, bekliyorum.", isConfirming ? .confirmation : .reply)
        }
        if isQuestionnaire { return instruct(i, text) }
        if case .confirming(let p) = stage {
            // "Yanlış anladın, sorun yok" takes back what was read out.
            stage = .reply
            if !isReport, p.outcome.verdict == .allow, !i.isDone { return say("\(sentence(i.reply, text) ?? "Anladım.") \(shortQuestion)", .reply) }
        }
        // "Yok, bu kadar" to "Başka bir şey var mı?" is only a goodbye. "Tamam, sağ ol" to a question of the session is its answer.
        let asked = ownQuestion
        let isGoodbye = !notes.isEmpty && i.isDone && Text.words(text).count <= 4 && Text.folded(asked ?? "").contains("baska")
            || (request.kind == .talk || !notes.isEmpty) && Lexicon.isGoodbye(text)
        if isGoodbye, i.isDone, notes.isEmpty {
            var step = say(sentence(i.reply, text) ?? "Tamam.", .nothing)
            step.endsCall = true
            return step
        }
        if !isGoodbye { notes.append(Note(asked: Text.words(text).count <= 4 ? asked : nil, said: [text])) }
        // A permission or a plan needs its own yes or no.
        guard takesWords else { return goOn(i.reply, text, orAsk: true) }
        return i.isDone ? commit(told(sentence(i.reply, text) ?? "Tamam, ilettim.")) : goOn(i.reply, text, orAsk: !isReport)
    }

    /// The question of our own that the last sentence ended with.
    private var ownQuestion: String? {
        guard !hasJustAsked, let last = Text.sentences(lastSpoken).last, last.hasSuffix("?") else { return nil }
        return last
    }

    /// The call continues. `orAsk`: something is still to be decided.
    private func goOn(_ reply: String?, _ text: String, orAsk: Bool) -> Step {
        stage = .reply
        failures = 0
        turnsBack += 1
        let said = sentence(reply, text, mayAsk: true) ?? "Anladım."
        if said.hasSuffix("?") || !orAsk && Text.folded(said).contains("dinliyorum") { return say(said, .reply) }
        return say("\(said) \(orAsk ? shortQuestion : "Başka bir şey var mı?")", .reply)
    }

    /// Words of the model that may be spoken. Never a claim that something risky happens, never a request for leave.
    private func sentence(_ reply: String?, _ text: String, mayAsk: Bool = false, limit: Int = 260) -> String? {
        guard let reply else { return nil }
        let kept = Text.sentences(Text.speakable(reply, limit: limit)).filter { !$0.contains("?") || mayAsk && !WordRisk.asksForGoAhead($0) }.joined(separator: " ")
        let folded = Text.folded(kept)
        guard !kept.isEmpty, !WordRisk.actions(kept), !WordRisk.invented(in: kept, notIn: text), !Text.matches(folded, "\\b(onay|izin|izn)") else { return nil }
        return Text.asSentence(kept)
    }

    /// Everything told so far as one message to the session.
    private func told(_ done: String) -> Pending {
        Pending(outcome: Outcome(verdict: .instruct, spoken: true), statement: "", done: done, isWords: true)
    }

    private func message(_ notes: [Note]) -> String {
        let text = notes.map(\.text).joined(separator: " ")
        // Where the user's own words are the note, they stand there already.
        let own = notes.filter { $0.wish != nil }.map { ($0.wish ?? "", $0.said.map(Text.asSentence).joined(separator: " ")) }.filter { Text.words($0) != Text.words($1) }.map(\.1)
        return own.isEmpty ? text : compose(text, own.joined(separator: " "))
    }

    /// Words must not become an approval by the back door. What was read out and confirmed is one; the rest is marked.
    /// The session reads this, the user does not have to hear it. `isApproved`: the request itself has its yes.
    private func marked(_ notes: [Note], isApproved: Bool = false) -> String {
        let read = notes.filter { $0.isConfirmed && $0.isRisky }.map(\.text), rest = message(notes.filter { !($0.isConfirmed && $0.isRisky) })
        let isOpen = !isApproved && !isReport
        // In a free call nothing is open, but something that the session wrote may wait: "Onaylıyorum" alone must not start it.
        let isDangerous = isOpen && request.risk == .high || request.kind == .talk && WordRisk.actions(written) && Lexicon.confirms(rest, written) || notes.contains(where: \.isBesideOpenApproval) || WordRisk.isRiskyInstruction(rest) || isOpen && Lexicon.hasAffirmation(rest) && WordRisk.actions(request.detail ?? "")
        let words = message(notes)
        // Their own words hold the yes to the request too, and that one counts.
        if read.isEmpty { return isDangerous ? "\(words) \(isApproved ? ApprovalNote.partly : ApprovalNote.text)" : words }
        return "\(words) \(ApprovalNote.confirmed(read))" + (isDangerous ? " " + ApprovalNote.partly : "")
    }

    /// Counts when the user hangs up now, or decides on the screen: as the answer, and as a message of its own.
    private var soFar: (Outcome?, String?) {
        let all = notes + unconfirmed
        guard !all.isEmpty else { return (nil, nil) }
        let words = marked(all)
        return (takesWords ? Outcome(verdict: .instruct, text: hasOnlyNotes || isReport ? words : "\(words) \(ApprovalNote.undecided)", spoken: true) : nil, words)
    }

    /// Words that were being read back were said, even if nobody confirmed them.
    private var unconfirmed: [Note] {
        guard case .confirming(let p) = stage else { return [] }
        return p.fresh.map { var n = $0; n.isBesideOpenApproval = p.isReadOut; return n }
    }
    private func keepUnconfirmed() {
        notes += unconfirmed
        stage = .reply
    }

    private func passOn(_ text: String, _ done: String) -> Step {
        keepUnconfirmed()
        notes.append(Note(said: [text]))
        var step = commit(told(done))
        if var outcome = step.commit {
            outcome.text = "\(outcome.text ?? "") \(ApprovalNote.unclear)"
            step.commit = outcome
        }
        return step
    }

    /// "Veritabanı olarak SQLite kullan" next to the choice SQLite says nothing new.
    private func restates(_ note: String, _ picked: [Int]) -> Bool {
        let known = Text.words(picked.map { choices[$0].label }.joined(separator: " ") + " " + question) + ["olarak", "ve", "olsun", "kullan", "sec", "secenek", "yap", "ile", "icin"]
        return Text.words(note).allSatisfy { w in known.contains { $0.prefix(4) == w.prefix(4) } }
    }

    /// Moves to the question the user is correcting. False when that is not clear.
    private func select(_ number: Int?) -> Bool {
        guard case .confirming = stage, isQuestionnaire, request.questions.count > 1 else { return true }
        guard let number, request.questions.indices.contains(number - 1) else { return false }
        current = number - 1
        return true
    }

    // MARK: Decisions

    /// The model names what waits. It may only repeat what the session wrote, never add a danger of its own.
    private func trusted(_ action: String?) -> String? {
        guard isChat, let action else { return nil }
        let known = request.kind == .talk ? written : "\(request.detail ?? "")\n\(request.summary)\n\(request.prompt)\n\(written)"
        return WordRisk.invented(in: action, notIn: known, mayRename: true) ? nil : Text.asSentence(Text.speakable(action, limit: 400))
    }

    /// Below high risk a clear yes to what was heard is enough. Anything that cannot be taken back is read out once, and the yes to that counts.
    private func approve(_ text: String, action: String? = nil, extra: Note? = nil, isCertain: Bool) -> Step {
        let own = composer.approval(), names = action.map(WordRisk.actions) ?? false
        let isRisky = request.risk == .high || isChat && (names || WordRisk.actions(own))
        // The model's sentence counts where ours says less. Before something risky it has to name the danger too.
        let better = action.flatMap { isReport || composer.namesNothing || names && !WordRisk.actions(own) ? $0 : nil }
        let statement = request.risk == .high && !names ? composer.riskyApproval() : better.map { isRisky ? composer.complete($0) : $0 } ?? own
        var pending = Pending(outcome: Outcome(verdict: .allow, text: Text.asSentence(text), spoken: true), statement: statement,
                              done: isChat ? "Tamam, devam ediyorum." : "Tamam, onayını aldım.", isReadOut: isRisky)
        // They have named one of several things already: only that is read out, and the rest is not done.
        func withExtra(_ p: Pending) -> Pending {
            guard let extra else { return p }
            var p = p
            p.fresh = [extra]
            p.statement += " Ayrıca şunu iletiyorum: \(extra.text)"
            return p
        }
        if isRisky, takesWords, extra?.isRisky != true, let part = ReadBack.divide(composer.steps(statement), by: text) {
            let whole = withExtra(pending)
            pending = narrowed(pending, part)
            pending.whole = [whole]
        }
        pending = withExtra(pending)
        guard extra?.isRisky != true, isCertain, isUndisputed else { return confirm(pending) }
        // The question was heard to its end and says itself what goes. Whoever says yes to that has decided, also about a deletion.
        if memory.isMatterHeard, !isRisky || request.choices.isEmpty && pending.left.isEmpty && statement == own && !composer.namesNothing {
            var step = commit(pending, isConfirmed: isRisky)
            step.answersHeard = true
            return step
        }
        return !isRisky && (request.risk == .low || request.kind == .stopped) ? commit(pending) : confirm(pending)
    }

    /// The other recogniser heard no "do not".
    private var isUndisputed: Bool { !(memory.also.map(Lexicon.hasNegation) ?? false) }

    /// What a yes to the read-back names, when it leaves something dangerous out.
    private func divided(_ p: Pending, _ text: String) -> (yes: [String], rest: [String])? {
        guard p.left.isEmpty, p.outcome.verdict == .allow ? p.isReadOut : p.isWords else { return nil }
        // "Silmeyi onaylıyorum." "Yayınlamayı da onaylıyorum.": the second goes with the first.
        let text = !p.isWords && Text.matches(Text.folded(text), "\\bd[ea]\\b") ? "\(p.outcome.text ?? "") \(text)" : text
        return ReadBack.divide(p.steps ?? (p.isWords ? ReadBack.steps(p.fresh.last?.wish ?? "", isOrder: true) : composer.steps(p.statement)), by: text)
    }

    /// The pending yes, for the named part alone.
    private func narrowed(_ p: Pending, _ part: (yes: [String], rest: [String])) -> Pending {
        var p = p
        p.statement = part.yes.joined(separator: " ")
        p.left = part.rest
        p.ask = "Yalnızca bunu mu onaylıyorsun?"
        p.done = "Tamam, yalnızca şunu onayladın: \(p.statement) Gerisini yapmıyorum."
        return p
    }

    private func needsAllHeard(_ p: Pending) -> Bool { p.isReadOut || request.risk == .high || p.fresh.contains(where: \.isRisky) }

    /// The yes to a read-back. One that names only a part of it counts for that part. What cannot be divided, such as a permission, is asked once more for the rest.
    private func confirmed(_ p: Pending, _ text: String) -> Step {
        // An early "evet" was not for what the phone had yet to say. It goes on, and asks at the end.
        // When the read-back only turns the question around that they have heard to its end, there is nothing new to wait for.
        let isKnown = memory.isMatterHeard && p.fresh.isEmpty && p.left.isEmpty && p.steps == nil && p.outcome.verdict == .allow && p.statement == composer.approval() && !composer.namesNothing
        if !p.isHeard, !isKnown, needsAllHeard(p) { return cutAt != nil && lastSpoken.contains(p.statement) ? resumed : confirm(p) }
        guard let part = divided(p, text) else {
            var p = p
            if !p.isWords, let first = p.outcome.text, ReadBack.divide(composer.steps(p.statement), by: first) != nil { p.outcome.text = "\(first) \(Text.asSentence(text))" }
            return commit(p, isConfirmed: true)
        }
        if p.isWords || takesWords && !p.fresh.contains(where: \.isRisky) {
            var only = narrowed(p, part)
            only.goesOn = false
            if p.isWords { only.fresh[only.fresh.count - 1].wish = only.statement }
            return commit(only, isConfirmed: true)
        }
        var again = p
        again.steps = part.rest
        again.statement = "Bunlar ayrılamıyor, şunu da onaylaman gerekiyor: \(request.kind == .permission ? Text.asSentence(ActionDescriber.joined(part.rest)) : part.rest.joined(separator: " "))"
        again.ask = "Onu da onaylıyor musun?"
        again.outcome.text = [p.outcome.text, Text.asSentence(text)].compactMap { $0 }.joined(separator: " ")
        return confirm(again)
    }

    /// "Hayır" to what a yes would have started.
    private func refuse(_ p: Pending, _ text: String) -> Step {
        guard isReport else { return deny(text, reason: nil) }
        // Nobody asked for leave in this call, so the bare word would mean nothing to the session.
        notes.append(Note(asked: "\(p.statement) \(p.ask)", said: [text]))
        stage = .reply
        return say("Tamam, yapmıyorum. Başka bir şey var mı?", .reply)
    }

    /// Saying no starts nothing, so it needs no confirmation.
    private func deny(_ text: String, reason: String?, reply: String? = nil) -> Step {
        // "Silme, arşivle" may come back as a refusal although it asks for work.
        if let reason, WordRisk.isRiskyInstruction(reason) || WordRisk.invented(in: reason, notIn: text) {
            return instruct(Interpretation(.instruct, instruction: reason), text)
        }
        return commit(Pending(outcome: Outcome(verdict: .deny, text: noted(compose(reason, text), text), spoken: true), statement: "",
                              done: sentence(reply, text) ?? "Tamam, yapmıyorum."))
    }

    /// The model may tidy up the words, not turn them around. If it seems to have, the user's own words count.
    private func checked(_ proposed: String?, _ said: String) -> (wish: String, isDoubtful: Bool) {
        let wish = Text.asSentence(proposed ?? said)
        if WordRisk.invented(in: wish, notIn: said) || Lexicon.reportsAboutTheUser(wish) && !Lexicon.reportsAboutTheUser(said) || Lexicon.hasProhibition(said) != Lexicon.hasProhibition(wish) {
            // Their own words cannot be wrong. Only dangerous ones have to be heard again.
            return (Text.asSentence(said), false)
        }
        // "Rengi mavi yaptım" is no order. When it became one, it was probably misheard, so let the user check it.
        let orders = Set(Text.words(wish))
        let isPast = Text.words(said).contains { w in ["dim", "tim", "dum", "tum"].contains { w.hasSuffix($0) && w.count > 4 && orders.contains(String(w.dropLast(3))) } }
        return (wish, isPast)
    }

    private func instruct(_ i: Interpretation, _ text: String) -> Step {
        // "Bir de özgeçmişi çıkar" adds to the instruction that was just read back.
        var earlier: Note?
        if case .confirming(let p) = stage { earlier = p.fresh.last }
        let said = [earlier?.wish, text].compactMap { $0 }.map(Text.asSentence).joined(separator: " ")
        var (wish, isDoubtful) = checked(i.instruction ?? text, said)
        // Without a usable sentence of the model a correction stands alone: "Eski formu sil. Hayır, kalsın." would order the opposite.
        if earlier != nil, i.instruction != nil, wish == said, Lexicon.takesBack(text) { wish = Text.asSentence(text) }
        if isQuestionnaire { return record([wish], text, isDoubtful: isDoubtful) }

        let note = Note(said: (earlier?.said ?? []) + [text], wish: wish)
        let goesOn = !i.isDone && takesWords
        if note.isRisky || isDoubtful {
            var p = told(note.isRisky ? "Tamam, iletiyorum." : "Tamam, ilettim.")
            p.statement = "Şunu iletiyorum: \(wish)"
            p.fresh = [note]
            p.goesOn = goesOn
            return confirm(p)
        }
        notes.append(note)
        stage = .reply
        let reply = sentence(i.reply, text, mayAsk: !i.isDone) ?? "Tamam, iletiyorum: \(wish)"
        return goesOn ? goOn(i.reply ?? reply, text, orAsk: false) : commit(told(reply))
    }

    private func choose(_ picked: [Int], _ text: String, note: String?) -> Step {
        let labels = picked.map { choices[$0].label }
        let mentioned = ChoiceMatcher.ordinalsMentioned(text)
        let isDoubtful = mayBeEcho || ChoiceMatcher.isPlaceOrNumber(text, choices: choices) || !mentioned.isEmpty && mentioned != Set(picked) || WordRisk.invented(in: note ?? "", notIn: text)
        if isQuestionnaire { return record(labels + (note.map { [Text.asSentence($0)] } ?? []), text, isDoubtful: isDoubtful) }

        let c = choices[picked[0]]
        let isRefusal = YesNo.match(c.label) == .no
        let extra = note.map { Note(said: [text], wish: checked($0, text).wish) }
        var pending = Pending(outcome: Outcome(verdict: request.risk == .high && isRefusal ? .deny : .answer, choiceId: c.id, choiceLabel: c.label, text: Text.asSentence(text), spoken: true),
                              statement: "“\(composer.label(c))” seçeneğini seçiyorsun.", done: "Tamam, “\(composer.label(c))” seçimini ilettim.")
        if let extra {
            pending.fresh = [extra]
            pending.statement += " Ayrıca şunu iletiyorum: \(extra.text)"
        }
        // "Hayır, yedek almadan gönder" is heard once more, however it was picked.
        let isRisky = !isRefusal && (request.risk == .high || request.risk == .medium && (Lexicon.hasNegation(c.label) || WordRisk.actions(c.label))) || extra?.isRisky == true
        return !isRisky && !isDoubtful && (request.risk == .low || isRefusal || memory.isMatterHeard) ? commit(pending) : confirm(pending)
    }

    /// Stores the answer to the current question and moves on.
    private func record(_ given: [String], _ text: String, isDoubtful: Bool) -> Step {
        let q = request.questions[current]
        answers[q.id] = given
        ownWords.append(text)
        failures = 0
        if let next = request.questions.indices.first(where: { answers[request.questions[$0].id] == nil }) {
            current = next
            stage = .reply
            return say("\(isDoubtful ? "Şöyle anladım" : "Tamam"): \(given.map(Text.withoutFinalMark).joined(separator: ", ")). \(question)", .reply)
        }
        // One of them may have been dangerous some answers ago.
        let isRisky = request.risk == .high || request.questions.contains { q in answers[q.id]?.contains { !q.choices.map(\.label).contains($0) && WordRisk.isRiskyInstruction($0) } ?? false }
        let list = answersInWords().joined(separator: " ")
        var pending = Pending(outcome: Outcome(verdict: .answer, answers: answers, text: ownWords.joined(separator: " / "), spoken: true), statement: list, done: "Tamam, cevaplarını ilettim.")
        // Several answers are always read back: one of them may have been misheard long ago.
        if request.risk == .low, request.questions.count == 1, !isDoubtful, !isRisky {
            pending.done = "Tamam, ilettim: \(given.map(Text.withoutFinalMark).joined(separator: ", "))."
            return commit(pending)
        }
        return confirm(pending)
    }

    private func answersInWords() -> [String] {
        request.questions.enumerated().compactMap { i, q in
            answers[q.id].map { a in
                let words = a.map(Text.withoutFinalMark).joined(separator: ", ")
                return request.questions.count > 1 ? "\(Composer.ordinal(i + 1)) soru için: \(words)." : "Cevabın: \(words)."
            }
        }
    }

    // MARK: Talking

    /// The user asked something back, or did not catch what was said. They may have asked for work in the same breath.
    private func reply(to i: Interpretation, _ text: String) -> Step {
        failures = 0
        // Its own question changes nothing: a yes counts for what the request asks, and that is read back unless it was asked word for word.
        let answer = Text.sentences(Text.speakable(i.reply ?? "", limit: 700)).filter { !$0.contains("?") || !WordRisk.actions($0) }.joined(separator: " ")
        let unknown = "Bunu şu an bilmiyorum, not aldım. Kapatınca bakıp sana yazarım."
        if let wish = i.instruction, takesWords {
            // A question that is only passed on starts nothing, so nobody has to say yes to "Eski kayıtlar ne zaman silinecek?". Dangerous words in it are marked.
            let isUnknown = Text.matches(Text.folded(answer), "\\bbilmiyorum\\b")
            if !answer.isEmpty, !isUnknown, WordRisk.isRiskyInstruction(checked(wish, text).wish) {
                // The work has to be read out first; the answer comes along.
                var step = instruct(i, text)
                step.text = "\(answer) \(step.text)"
                lastSpoken = step.text
                return step
            }
            notes.append(Note(said: [text], wish: answer.isEmpty ? "Sorum: \(Text.asSentence(wish))" : checked(wish, text).wish))
            if answer.isEmpty, !isReport || i.isDone { return commit(told(unknown)) }
            // They have said goodbye in the same breath.
            if i.isDone, !isConfirming, !answer.hasSuffix("?"), Text.sentences(text).last.map(Lexicon.isGoodbye) == true { return commit(told(answer)) }
        } else if answer.isEmpty {
            let asked = Text.asSentence(i.instruction ?? text)
            let outcome = Outcome(verdict: .instruct, text: "Karar vermeden önce kullanıcının sorusu var, cevapla ve tekrar sor: \(noted(compose(asked, text), text))", spoken: true)
            return confirm(Pending(outcome: outcome, statement: "Bunun cevabı bende yok. Soruyu iletebilirim: \(asked)", ask: "İleteyim mi?", done: "Tamam, sorunu ilettim."))
        } else if let wish = i.instruction {
            // A condition next to a question about a permission must not get lost.
            notes.append(Note(said: [text], wish: checked(wish, text).wish))
        }
        let said = answer.isEmpty ? unknown : answer
        if case .confirming(let p) = stage { return say("\(said) \(p.statement) \(p.ask)", .confirmation) }
        if said.hasSuffix("?") { return say(said, .reply) }
        return say("\(said) \(hasOnlyNotes ? "Başka bir şey var mı?" : shortQuestion)", .reply)
    }

    /// The user has told something, and no leave is waited for: asking the same once more would sound as if nobody had listened.
    private var hasOnlyNotes: Bool {
        !notes.isEmpty && (isReport || request.kind == .call && choices.isEmpty && RiskPolicy.isReport(prompt: request.prompt, detail: "\(request.detail ?? "")\n\(request.summary)"))
    }

    private func confirm(_ p: Pending) -> Step {
        failures = 0
        // The statement may be a new one.
        var p = p
        p.isHeard = false
        stage = .confirming(p)
        return say("\(p.statement) \(p.ask)", .confirmation)
    }

    private func commit(_ p: Pending, isConfirmed: Bool = false) -> Step {
        var fresh = p.fresh
        for i in fresh.indices { fresh[i].isConfirmed = isConfirmed }
        let all = notes + fresh
        if p.isWords, p.goesOn {
            notes = all
            return goOn(p.done, "", orAsk: false)
        }
        stage = .finished
        var step = say(p.done, .nothing), outcome = p.outcome
        let isYes = outcome.verdict == .allow || outcome.verdict == .answer
        if p.left.isEmpty {
            if p.isReadOut, isChat { outcome.text = "\(outcome.text ?? "") \(ApprovalNote.confirmed([p.statement]))" }
        } else if !p.isWords {
            // No yes to what was asked, only to the part that the note quotes.
            outcome.verdict = .instruct
            outcome.text = "\(outcome.text ?? "") \(ApprovalNote.confirmed([p.statement])) \(ApprovalNote.refused(p.left))"
        }
        if p.isWords { outcome.text = marked(all) } else if !all.isEmpty {
            let words = marked(all, isApproved: isYes)
            // A permission, a plan and a questionnaire have no room for them.
            if isYes, !takesWords { step.aside = words } else { outcome.text = "\(outcome.text ?? "") Ayrıca: \(words)" }
        }
        if p.isWords, !p.left.isEmpty { outcome.text = "\(outcome.text ?? "") \(ApprovalNote.refused(p.left))" }
        step.commit = outcome
        step.goesOn = !p.left.isEmpty
        return step
    }

    /// "Hayır" to a read-back.
    private func startOver() -> Step {
        stage = .reply
        ownWords = []
        if isQuestionnaire {
            answers = [:]
            current = 0
            return say("Tamam, baştan alalım. \(question)", .reply)
        }
        // What the session asked is still open.
        return say("Tamam, onu iletmiyorum. \(isReport ? "Ne yapmamı istersin?" : shortQuestion)", .reply)
    }

    private func again(_ reason: String) -> Step {
        failures += 1
        if failures >= 3 { return giveUp(reason) }
        // What they have heard to its end need not be read again.
        if case .confirming(let p) = stage { return say(p.isHeard ? "\(reason) \(p.ask)" : "\(reason) \(p.statement) \(p.ask)", .confirmation) }
        return say("\(reason) \(shortQuestion)", .reply)
    }

    /// The voice does not get through. Where the screen has buttons the call stays open for them; otherwise the chat is the place.
    private func giveUp(_ reason: String) -> Step {
        if isChat {
            keepUnconfirmed()
            if !notes.isEmpty { return commit(told("\(reason) Şimdiye kadar söylediklerini ilettim.")) }
            var step = say("\(reason) İstersen sohbete yazabilirsin.", .nothing)
            step.endsCall = true
            return step
        }
        // If the phone still sends something, the conversation continues from the question. The words wait for the tap.
        keepUnconfirmed()
        failures = 0
        return say("\(reason) \(request.hasButtons ? "Cevabını ekrandan verebilirsin." : "Cevabını sohbete yazabilirsin.")", .screenApproval)
    }

    private func say(_ text: String, _ expects: CallSay.Expects, image: Int? = nil) -> Step {
        lastSpoken = text
        return Step(text: text, expects: expects, showImage: image)
    }

    /// A refusal or a question may still carry an order: "Yok arşivleme, sil hepsini."
    private func noted(_ words: String, _ text: String) -> String {
        WordRisk.isRiskyInstruction(text) ? words + " " + ApprovalNote.text : words
    }

    /// The understood sentence plus the user's own words, when they differ.
    private func compose(_ understood: String?, _ text: String) -> String {
        let own = Text.asSentence(text)
        guard let understood, Text.words(understood) != Text.words(text) else { return own }
        return "\(Text.asSentence(understood)) [Kullanıcının kendi sözleri: “\(own)”]"
    }
}
