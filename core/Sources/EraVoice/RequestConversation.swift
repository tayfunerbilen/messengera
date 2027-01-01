import EraCore
import Foundation
import os

/// The call about one request. The model proposes, this code decides.
/// `whisper`: a warm server, shared by all calls.
public func makeConversation(request: EraRequest, history: [ChatMessage], config: VoiceConfig, whisper: WhisperServer? = nil, place: LookPlace? = nil) -> any Conversation {
    let request = Manner.current.style == .formal ? request.polite : request
    return RequestConversation(
        request: request,
        transcriber: WhisperTranscriber(whisperPath: config.whisperPath, modelPath: config.modelPath, server: whisper),
        interpreter: ClaudeInterpreter(claudePath: config.claudePath, model: request.kind == .talk ? config.quickModel : config.claudeModel, request: request, history: history, memory: { await place?.memory() ?? Memory() }),
        secondEar: Language.current == .tr ? config.earFolder.flatMap(TinyEar.init) : nil,
        written: written(before: request, history),
        looker: place.map { ClaudeLooker(claudePath: config.claudePath, model: config.quickModel, place: $0) },
        driver: ClaudeDriver(claudePath: config.claudePath, model: config.quickModel))
}

/// The first words of a call about this request, before there is a conversation.
public func opening(of request: EraRequest) -> String { Composer(request: Manner.current.style == .formal ? request.polite : request).opening(greets: true) }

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
        /// What would be done, in plain words.
        var statement: String
        /// The question after it.
        /// Neither this nor the statement holds a word like "yes", "right", "okay" or "go ahead": heard while the phone speaks, it has to be the user's.
        var ask = tx("Do you approve?", tr: "Onaylıyor musun?")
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
        /// All that was asked, in case "only this?" gets the answer "both". Holds one or nothing.
        var whole: [Pending] = []
        /// Work that starts with the yes, while the user goes on looking.
        var isOrder = false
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
        /// Such words are never read back: nobody listens to their own ten minutes again. What is risky in them is marked as not approved.
        var isLong: Bool { text.count > InterpreterTurn.long }
        var text: String { wish ?? (asked.map { tx("My answer to “\($0)”: ", tr: "“\($0)” soruna cevabım: ") } ?? "") + said.map(Text.asSentence).joined(separator: " ") }
        var isRisky: Bool { !isLong && wish.map(WordRisk.isRiskyInstruction) ?? false }
    }
    private enum Stage { case reply, confirming(Pending), finished }

    private let request: EraRequest
    private let transcriber: any Transcriber
    private let interpreter: any Interpreter
    private let secondEar: (any SecondEar)?
    private let looker: (any Looker)?
    private let driver: (any ScreenDriver)?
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
        /// The words being answered, when somebody has told them for long.
        var longTalk: String?
        var isLong: Bool { longTalk != nil }
        /// A long talk that did not say that this was all: they may only be catching their breath.
        var goesOnTalking = false
        /// What has to be looked up before the answer.
        var looking: Looking?
        /// Said right before `lastSpoken`, as the first part of the same answer.
        var toldBefore: String?
        var hasAskedForMore = false
        /// Both sides of the call, the newest last.
        var talk: [String] = []
        /// What the last words asked of the live picture.
        var wantsLive: Bool?
        /// They look, and since then nothing but sounds has come.
        var quietSince: ContinuousClock.Instant?

        /// What stood on the screen when they spoke.
        var screen: ScreenState?
        /// Waits for a yes of its own, see `PendingTouch`.
        var touch: PendingTouch?
        /// "Hangi Kaydet?"
        var which: (all: [ScreenElement], isLong: Bool, wish: Wish, screen: ScreenState?)?
        /// What `act` will do.
        var moving: Movement?
        /// The driver works on the words that the interpreter still reads.
        var ahead: Movement.Ahead?
        /// For "biraz daha".
        var lastTouch: ScreenAct?
        /// Something was touched, or was asked about, since the request was read out: a yes may be about that, so the request is read out again first.
        var hasMoved = false
        /// What was said last about the touching, where nothing was asked. A bare "evet" after it answers nothing.
        var ofScreen: String?
        /// They spoke into the touching, so a "dur" is about that.
        var wasCut = false
        /// The notes without the work that comes after the touching. It is noted in case they hang up before.
        var notesBefore: [Note]?
        /// A password was said aloud.
        var isSecret = false
    }
    private struct Looking {
        var question: String
        /// How the user's words were understood, and the words.
        var meant: Interpretation
        var said: String
        /// Without the question: that one is noted only as long as nobody has answered it.
        var notes: [Note]
        /// Somebody has been looking since the user's last word.
        var ahead: Ahead?
        /// The user has heard this much of the answer.
        var told: String?
    }
    private struct Ahead {
        let look: Task<Found, Error>, opening: Opening
        func cancel() { look.cancel() }
    }
    /// What comes first when several work on the same words.
    private enum Soonest { case opening(String), found, nothing }
    private var memory = Memory()
    /// Not part of the memory: it changes while somebody speaks, and a guess must not bring back the old one.
    private var view = LiveView()
    /// Nor is this. Nil: there is nothing to move.
    private var hands: (any Hands)?
    /// Changes with everything the user says, so that what is still going on stops.
    private var acting = 0
    /// As long as the service waits for somebody who looks.
    private let quietLimit: Duration
    /// Works on words that may go on.
    private var isGuess = false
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
    private static let maxTurnsBack = 30
    private static var anythingElse: String { tx("Anything else?", tr: "Başka bir şey var mı?") }
    /// "Is there something else you need?", in our words or those of the model.
    private static func asksForMore(_ s: String) -> Bool { Text.matches(Text.folded(s), tx("\\b(any|some)(thing| ?one) else\\b", tr: "baska")) }

    public init(request: EraRequest, transcriber: any Transcriber, interpreter: any Interpreter, secondEar: (any SecondEar)? = nil, written: String = "", looker: (any Looker)? = nil, quietLimit: Duration = .seconds(600)) {
        self.init(request: request, transcriber: transcriber, interpreter: interpreter, secondEar: secondEar, written: written, looker: looker, driver: nil, quietLimit: quietLimit)
    }

    init(request: EraRequest, transcriber: any Transcriber, interpreter: any Interpreter, secondEar: (any SecondEar)? = nil, written: String = "", looker: (any Looker)? = nil, driver: (any ScreenDriver)?, quietLimit: Duration = .seconds(600)) {
        self.driver = driver
        self.request = request; self.transcriber = transcriber; self.interpreter = interpreter; self.secondEar = secondEar; self.written = written; self.looker = looker; self.quietLimit = quietLimit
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
        if request.kind == .talk { return notes.isEmpty ? tx("What would you like me to do?", tr: "Ne yapmamı istersin?") : Self.anythingElse }
        guard question.count > 120 else { return question }
        let last = Text.sentences(Text.speakable(isQuestionnaire ? request.questions[current].id : request.prompt, limit: .max)).last { $0.hasSuffix("?") }
        return last.flatMap { $0.count <= 120 ? $0 : nil } ?? tx("What do you say?", tr: "Ne diyorsun?")
    }
    /// The session reads the user's words like a message; there is nothing on the screen to press.
    private var isChat: Bool { request.kind.isChat }
    /// The words themselves are the answer: they need no decision and start nothing on their own.
    private var takesWords: Bool { isChat || request.kind == .call }

    // MARK: Conversation

    public func open(greets: Bool = true) -> Step {
        let (transcriber, interpreter, looker) = (transcriber, interpreter, looker)
        // Both warm up while the phone reads the opening.
        Task { await interpreter.warmUp() }
        Task { await transcriber.prepare() }
        Task { await looker?.prepare() }
        memory.opening = composer.opening(greets: greets)
        return say(memory.opening, .reply, image: request.attachments.first { $0.kind == .image }?.number)
    }

    public func hear(wav: URL) async -> Step { await hear(wav: wav, over: nil, early: Early()) }
    public func hear(wav: URL, over spoken: String) async -> Step { await hear(wav: wav, over: spoken, early: Early()) }

    public func hear(wav: URL, over spoken: String?, early: Early) async -> Step { await hear(wav: wav, after: "", over: spoken, early: early) }

    public func hear(wav: URL, after said: String, over spoken: String?, early: Early) async -> Step {
        await dropGuess()
        let started = ContinuousClock.now
        var step = await react(to: wav, after: said, over: spoken, early)
        if step.commit == nil { (step.toldSoFar, step.asideSoFar) = soFar }
        step.thinkMs = max(0, Self.ms(since: started) - (step.listenMs ?? 0))
        return step
    }

    private static func ms(since t: ContinuousClock.Instant) -> Int { Int((ContinuousClock.now - t) / .milliseconds(1)) }

    public func write(part: URL) async -> String? {
        switch try? await transcriber.transcribe(wav: part, terms: terms) {
        case .text(let t): t
        case .silence: ""
        case .unclear, nil: nil
        }
    }

    // MARK: Looking up

    public func overhear(wav: URL, after said: String) async {
        defer { try? FileManager.default.removeItem(at: wav) }
        // Half a sentence does not tell yet whether a password is in it.
        if looker != nil, let hands, await Steering.look(hands)?.elements.contains(where: \.isSecret) == true { return }
        guard let looker, case .text(let words)? = try? await transcriber.transcribe(wav: wav, terms: terms) else { return }
        guard !Task.isCancelled else { return }
        await looker.overhear(Text.trimmed("\(said) \(words)"), said: memory.talk + ["Agent: \(lastSpoken)"])
    }

    /// Nobody asks "Anything else?" after every sentence. In a call of the user's own it is asked once they stay silent.
    private func asking(_ said: String, _ question: String) -> String { request.kind == .talk || view.isShown && question == Self.anythingElse ? said : "\(said) \(question)" }

    private static func asking(_ question: String) -> String { tx("My question: ", tr: "Sorum: ") + Text.asSentence(question) }

    /// The user hears at once that somebody looks. When they hang up meanwhile, the question goes to the session like everything else they told.
    private func promise(_ i: Interpretation, _ question: String, _ text: String) -> Step {
        failures = 0
        memory.looking = Looking(question: question, meant: i, said: text, notes: notes)
        notes.append(Note(said: [text], wish: [Self.asking(question), i.instruction.map(Text.asSentence)].compactMap { $0 }.joined(separator: " ")))
        let said = sentence(i.reply, text, limit: 120).flatMap { Text.matches(Text.folded($0), tx("\\b(not(e|ed)|write|message you|hang up|after the call|(don't|do not) know|not sure)\\b", tr: "\\b(not al|yaza|kapat|bilmiyor)")) ? nil : $0 }
        var step = say(said ?? tx("Let me check.", tr: "Hemen bakıyorum."), .reply)
        step.looks = true
        return step
    }

    public func look() async -> Step {
        guard let l = memory.looking, let looker else { return again(tx("I couldn't check that.", tr: "Buna bakamadım.")) }
        memory.looking = nil
        let started = ContinuousClock.now
        var found: Found?, problem: String?
        do { found = try await l.ahead?.look.value } catch ClaudeProcess.Failure.timeout { problem = "looker: timeout" } catch ClaudeProcess.Failure.login { problem = "looker: login" } catch {}
        // Whoever has waited that long in vain does not wait as long again.
        if found?.isFound != true, problem == nil, l.told == nil {
            // Now the question is put in full. Whoever found nothing looks again before the user hears a no.
            do {
                var second = try await looker.look(l.question, said: memory.talk)
                if !second.isFound, l.ahead == nil, ContinuousClock.now - started < .seconds(15) { second = try await looker.look(Self.lookAgain(l.question), said: memory.talk) }
                found = second
            } catch { problem = "looker: \(Problem.category(error))" }
        }
        notes = l.notes
        if let told = l.told { return goOn(after: told, with: found, started) }
        var meant = l.meant
        let answer = found.flatMap { $0.answer.isEmpty ? nil : Text.asSentence($0.answer) }
        if let answer, found?.isFound == true { meant.reply = answer } else {
            // The session finds it out after the call. Where only a decision counts, the user is asked whether to pass it on.
            meant.instruction = [l.question, meant.instruction].compactMap { $0 }.map(Text.asSentence).joined(separator: " ")
            let later = startsNow ? tx("I'm finding out now.", tr: "Şimdi araştırıyorum.") : tx("I made a note, and I'll look into it after the call.", tr: "Not aldım, kapatınca araştırıp sana yazarım.")
            meant.reply = takesWords ? "\(answer ?? (problem == nil ? tx("I looked but couldn't find it.", tr: "Baktım ama bulamadım.") : tx("I couldn't check that just now.", tr: "Buna şu an bakamadım."))) \(later)" : nil
        }
        var step = reply(to: meant, l.said, isLookedUp: true)
        step.trace = "looked up, \(found.map { $0.isFound ? "found" : "not found" } ?? "failed")"
        step.problem = problem
        if step.commit == nil { (step.toldSoFar, step.asideSoFar) = soFar }
        step.thinkMs = Self.ms(since: started)
        return step
    }

    /// The rest of an answer whose first sentence was said already.
    private func goOn(after told: String, with found: Found?, _ started: ContinuousClock.Instant) -> Step {
        let whole = found.map { Text.asSentence($0.answer) } ?? ""
        let rest = whole.hasPrefix(told) ? Text.trimmed(String(whole.dropFirst(told.count))) : Text.sentences(whole).dropFirst().joined(separator: " ")
        let more = Text.sentences(Text.speakable(rest, limit: 700)).filter { !$0.contains("?") || !WordRisk.actions($0) }.joined(separator: " ")
        var step = say(more.isEmpty ? view.isShown && takesWords ? tx("I'm listening.", tr: "Dinliyorum.") : hasOnlyNotes || request.kind == .talk ? Self.anythingElse : shortQuestion : asking(more, hasOnlyNotes ? Self.anythingElse : shortQuestion), .reply)
        memory.toldBefore = told
        step.trace = "looked up, \(found == nil ? "broke off" : "found")"
        (step.toldSoFar, step.asideSoFar) = soFar
        step.thinkMs = Self.ms(since: started)
        return step
    }

    private static func lookAgain(_ question: String) -> String {
        "\(question)\n(You found nothing sure. Look once more, in other places and with other words: the code, the documents, the older parts of the story.)"
    }

    /// They seem to want to know something. Whoever looks begins at the same time as the one who understands the words, and stops when it was no question.
    private func lookAhead(_ text: String) -> Ahead? {
        guard let looker, !memory.isLong, Lexicon.seemsToAsk(text) else { return nil }
        let said = memory.talk, opening = Opening()
        return Ahead(look: Task { try await looker.look(text, said: said, opening: opening) }, opening: opening)
    }

    /// Waits for the first sentence, for the answer, or for the end of `work`, whichever comes first.
    private func soonest(_ ahead: Ahead, before work: @escaping @Sendable () async -> Void) async -> Soonest {
        // A task group would wait for the slower one too.
        let first = First()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                first.wait(c)
                ahead.opening.then { first.say(.opening($0)) }
                // Nobody waits any longer for somebody who found nothing.
                Task { if (try? await ahead.look.value)?.isFound == true { first.say(.found) } }
                Task { await work(); first.say(.nothing) }
            }
        } onCancel: { first.say(.nothing) }
    }

    /// Whoever has to search says so at once. An answer that is being written is worth a moment of silence.
    private static func patience(_ opening: Opening) async {
        let end = ContinuousClock.now + .milliseconds(700), search = OSAllocatedUnfairLock(initialState: false)
        opening.whenSearching { search.withLock { $0 = true } }
        while !search.withLock({ $0 }), ContinuousClock.now < (opening.isWriting ? end + .milliseconds(800) : end), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
    }

    /// Instead of the promise to look: the answer is there, or at least its beginning. Nil: there is none yet.
    private func answerNow(_ soonest: Soonest) async -> Step? {
        switch soonest {
        case .nothing: return nil
        case .opening(let sentence) where takesWords && !isConfirming && memory.looking?.meant.instruction == nil && !(sentence.contains("?") || WordRisk.asksForGoAhead(sentence)):
            memory.looking?.told = sentence
            var step = say(sentence, .reply)
            step.looks = true
            return step
        case .opening, .found:
            let (told, aside) = soFar
            var answer = await look()
            (answer.unheard, answer.unheardAside) = (told, aside)
            return answer
        }
    }

    /// Only the first word counts.
    private final class First: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: CheckedContinuation<Soonest, Never>?, said: Soonest?

        func wait(_ c: CheckedContinuation<Soonest, Never>) {
            let already: Soonest? = lock.withLock { if said == nil { waiting = c }; return said }
            if let already { c.resume(returning: already) }
        }

        func say(_ word: Soonest) {
            let c: CheckedContinuation<Soonest, Never>? = lock.withLock {
                guard said == nil else { return nil }
                said = word
                defer { waiting = nil }
                return waiting
            }
            c?.resume(returning: word)
        }
    }

    private func stopLooking() {
        memory.looking?.ahead?.cancel()
        memory.looking = nil
    }

    // MARK: Guessing

    public func guess(wav: URL, over spoken: String?, early: Early) async { await guess(wav: wav, after: "", over: spoken, early: early) }

    public func guess(wav: URL, after said: String, over spoken: String?, early: Early) async {
        await dropGuess()
        let copy = RequestConversation(request: request, transcriber: transcriber, interpreter: interpreter, secondEar: secondEar, written: written, looker: looker, driver: driver, quietLimit: quietLimit)
        await copy.take(memory, view, hands)
        let choices = choices, began = ContinuousClock.now
        guess = Guess(copy: copy, work: Task {
            defer { try? FileManager.default.removeItem(at: wav) }
            let step = await copy.hear(wav: wav, after: said, over: spoken, early: early)
            guard !Task.isCancelled else { return step }
            // It was no answer, and the voice rests until the phone knows.
            if step.resumes { early.heard(true) } else if !step.text.isEmpty { early.reply(step.text) }
            if let words = step.heard, await copy.hasAskedTheModel, case let isWhole = Completeness.of(words, choices: choices), isWhole != false, Completeness.handsOver(words) {
                // An answer that needed no understanding is there within a pause for thought.
                if isWhole == nil, await copy.trace == "asked" { try? await Task.sleep(for: .milliseconds(1200) - (.now - began)) }
                if !Task.isCancelled { early.heard(true) }
            }
            return step
        })
    }

    public func hearGuessed() async -> Step? {
        guard let g = guess else { return nil }
        guess = nil
        let step = await g.work.value
        memory = await g.copy.memory
        acting += 1
        // The picture may have ended meanwhile.
        if hands == nil { forgetScreen() }
        return step
    }

    public func dropGuess() async {
        guard let g = guess else { return }
        guess = nil
        g.work.cancel()
        await g.copy.stopLooking()
        await g.copy.stopThinking()
        // The model has read those words, or is about to.
        if let turn = await g.copy.lastAsked { await interpreter.forget(turn) }
    }

    private func take(_ m: Memory, _ v: LiveView, _ h: (any Hands)?) { memory = m; view = v; hands = h; isGuess = true }

    public func sees(_ live: LiveView) async {
        if live.isShown != view.isShown {
            memory.quietSince = nil
            // The button on the phone says nothing, so it is not in `picture`.
            looked()
        }
        view = live
    }

    public func gets(_ new: (any Hands)?) async {
        hands = new
        guard new != nil else {
            acting += 1
            return forgetScreen()
        }
        if let driver { Task { await driver.prepare() } }
    }

    private func forgetScreen() {
        stopThinking()
        (memory.screen, memory.touch, memory.which, memory.moving, memory.lastTouch, memory.notesBefore) = (nil, nil, nil, nil, nil, nil)
    }

    private func stopThinking() {
        memory.moving?.ahead?.move.cancel()
        memory.ahead?.move.cancel()
        memory.ahead = nil
    }

    private var hasAskedTheModel: Bool { turnsAsked > 0 }

    /// Runs `work` and forgets what it did.
    private func trial(_ work: () -> Step?) -> Step? {
        let before = memory
        defer { memory = before }
        return work()
    }

    public func likelyReplies() async -> [String] {
        let said = choices.isEmpty ? [tx("Yes.", tr: "Evet."), tx("No.", tr: "Hayır.")] : choices.prefix(3).map(\.label)
        // Most answers come after the question.
        return said.compactMap { words in trial { memory.isMatterHeard = true; return if case .step(let s) = plain(words, also: nil) { s } else { nil } }?.text }
    }

    /// Intent and reply are known, the rest is not. Only what then can be said without a read-back is worth making.
    private func foresee(_ i: Interpretation, _ text: String, _ turn: Int, _ early: Early) {
        guard thinking == turn, let step = trial({ decide(i, text) }), step.expects != .confirmation, step.expects != .screenApproval else { return }
        early.reply(step.text)
        // The phone may end the take while the rest is still being written.
        if isGuess, !memory.isLong, Completeness.of(text, choices: choices) != false, Completeness.handsOver(text) { early.heard(true) }
    }

    // MARK: Hearing

    private func react(to wav: URL, after said: String, over spoken: String?, _ early: Early) async -> Step {
        if case .finished = stage { return Step(text: tx("I already have your answer.", tr: "Cevabını zaten aldım."), expects: .nothing) }
        memory.longTalk = nil
        memory.goesOnTalking = false
        memory.wantsLive = nil
        memory.isSecret = false
        async let second = secondEar?.hear(wav: wav)
        // Read while the words are being written down. It touches nothing.
        let screen = hands.map { h in Task { await Steering.look(h) } }
        let started = ContinuousClock.now
        var heard: Heard, problem: String?
        do { heard = try await transcriber.transcribe(wav: wav, terms: terms) } catch where !said.isEmpty && !Task.isCancelled {
            heard = .unclear
            problem = "transcriber: \(Problem.category(error))"
        } catch {
            var step = again(tx("I had trouble hearing that.", tr: "Sesini yazıya dökemedim."))
            step.problem = "transcriber: \(Problem.category(error))"
            return step
        }
        let listenMs = Self.ms(since: started)
        // Only the end of a long talk is in the recording.
        if !said.isEmpty {
            heard = switch heard {
            case .text(let end): .text("\(said) \(end)")
            case .silence: .text(said)
            case .unclear: .text("\(said) […]")
            }
            // Nothing but gaps.
            if case .text(let all) = heard, Text.words(all).isEmpty { heard = .unclear }
        }
        noteHeard(over: spoken)
        switch heard {
        case .silence, .unclear:
            if spoken != nil { return resumed }
            // They are looking. A sound of the room ends nothing, and nobody is asked again, unless there has been nothing else for so long that they may have left.
            if view.isShown, case let since = memory.quietSince ?? .now, ContinuousClock.now - since < quietLimit {
                memory.quietSince = since
                looked()
                return say(tx("I'm here.", tr: "Buradayım."), isConfirming ? .confirmation : .reply)
            }
            // Nothing more came after the decision.
            if request.kind == .talk, notes.isEmpty, heard == .silence, lastSpoken.hasSuffix(Self.anythingElse) {
                var step = say(tx("Okay.", tr: "Tamam."), .nothing)
                step.endsCall = true
                return step
            }
            if request.kind == .talk, !isConfirming, heard == .silence, !memory.talk.isEmpty, failures == 0, !lastSpoken.hasSuffix(Self.anythingElse) { return say(Self.anythingElse, .reply) }
            // They have told everything and only did not say goodbye.
            if hasOnlyNotes, !isConfirming { return commit(told(tx("Okay, I got all of that.", tr: "Tamam, hepsini aldım."))) }
            var step = again(heard == .silence ? tx("I didn't hear you.", tr: "Seni duyamadım.") : problem == nil ? tx("I couldn't make that out.", tr: "Söylediğini duyamadım.") : tx("I had trouble hearing that.", tr: "Sesini yazıya dökemedim."))
            step.problem = problem
            return step
        case .text(var text):
            mayBeEcho = spoken.map { Self.isPart(text, of: $0) || Self.isOurAsk(text, in: $0) } ?? false
            cutAt = spoken
            defer { mayBeEcho = false; cutAt = nil }
            // The phone may have heard itself. Only the name of an option can also come from the user, and it is read back then.
            if mayBeEcho {
                if case .confirming = stage { return resumed }
                if ChoiceMatcher.exact(text, choices: choices) == nil { return resumed }
            }
            memory.quietSince = nil
            // Half a minute of street noise around an "evet" is no long talk. With words missing nothing in it is certain.
            memory.longTalk = text.count > InterpreterTurn.long || text.contains("[…]") || !said.isEmpty && Text.words(text).count > 15 ? text : nil
            memory.goesOnTalking = memory.isLong && !Lexicon.closes(text)
            // The second one heard only the end of it.
            let also = memory.isLong || !said.isEmpty ? nil : await second.flatMap { Text.words($0).isEmpty || Text.words($0) == Text.words(text) ? nil : $0 }
            memory.also = also
            if let screen { memory.screen = await screen.value }
            // The whole of a long talk is read by a model, and noted.
            if memory.isLong, hands != nil {
                text = ScreenSecret.removed(from: text, on: memory.screen, Self.unwritten)
                memory.longTalk = text
            }
            // Whoever speaks wants something else than what is still going on.
            acting += 1
            memory.moving?.ahead?.move.cancel()
            memory.moving = nil
            // What waited behind a touch that never came stays among the notes.
            if memory.touch == nil, memory.which == nil { memory.notesBefore = nil }
            var step = await answer(to: text, also: also, early)
            step.putsOff = step.commit?.verdict == .allow || step.commit?.verdict == .answer ? nil : memory.putsOff
            step.heard = memory.isSecret ? Self.unwritten : text
            step.live = memory.wantsLive
            if step.problem == nil { step.problem = problem }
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
            // The words "Do you allow it?" tell nothing; what it is about stands before them.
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
        // English turns "Do you approve" into nothing but a part of itself, which `isPart` finds.
        guard Language.current == .tr else { return false }
        let words = Text.words(text)
        let said = words.joined(separator: " "), ours = Text.words(spoken).joined(separator: " ")
        for ask in ["izin veriyor", "kabul ediyor"] where ours.contains(ask) && Text.matches(said, "^\(ask)(um|uz)?( mu(sun(uz)?)?)?$") { return true }
        return words.contains { $0.hasPrefix("onayliyor") } && words.allSatisfy { Text.matches($0, "^(onayliyor(um|uz)?|mu(sun(uz)?)?)$") } && Text.words(spoken).contains("onayliyor")
    }

    public func close() async {
        guess?.work.cancel()
        await guess?.copy.stopLooking()
        guess = nil
        stopLooking()
        await interpreter.close()
        await looker?.close()
        acting += 1
        stopThinking()
        await driver?.close()
    }

    // MARK: Understanding

    /// A clear answer needs no model: faster, and nothing to misread. `ask`: only the model can say what it means; `isYes` when only what the yes starts is missing.
    private enum Plain { case step(Step), ask(isYes: Bool) }

    private func plain(_ text: String, also: String?) -> Plain {
        trace = "matched"
        if memory.isLong { return .ask(isYes: false) }
        if let on = LiveWish.match(text, hasImages: request.attachments.contains { $0.kind == .image }), on || view.isShown, ChoiceMatcher.exact(text, choices: choices) == nil {
            // "What should a tap on it do?" "Show the app." is an answer, and only the model can tell.
            let mayAnswer = on && hasJustAsked && !isReport && !isConfirming && choices.isEmpty && !composer.isPlainYesNo && !LiveWish.isForNow(text)
            return mayAnswer ? .ask(isYes: false) : .step(picture(on))
        }
        var isYes = false
        /// Not when the other recogniser heard the opposite.
        func match(about: String) -> YesNo {
            let first = YesNo.match(text, about: about), second = also.map { YesNo.match($0, about: about) } ?? .other
            // "Evet, silme" is no plain "no", but it is no yes either.
            if first == .yes, let also, Lexicon.hasNegation(also) { return .other }
            return first != .other && second != .other && first != second ? .other : first
        }
        // "Yes" to "Anything else?" only says that more is coming.
        if !isConfirming, Text.folded(ownQuestion ?? lastSpoken).contains(tx("anything else", tr: "baska bir sey var mi")), Lexicon.announcesMore(text) {
            failures = 0
            return .step(say(tx("I'm listening.", tr: "Dinliyorum."), .reply))
        }
        if case .confirming(let pending) = stage {
            // "Do you approve only this?" "No, both."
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
            // "Should I go on?" and "Should I carry out these steps?" hide what is dangerous: the model can say best what the yes would start.
            case .yes where request.risk == .high && isChat && !WordRisk.actions(composer.approval()): isYes = true
            // "You can do that" may have been "you can't".
            case .yes: return .step(approve(text, isCertain: request.risk != .high || !Lexicon.isEnglish(text) || !English.restsOnCan(text)))
            case .no: return .step(deny(text, reason: nil))
            case .other: break
            }
        } else if composer.isPlainYesNo, !isReport, memory.hasMoved, memory.ofScreen == lastSpoken, !(request.risk == .high && isChat && !WordRisk.actions(composer.approval())),
                  match(about: composer.approval()) == .yes {
            // It may have been about the screen. What it would start is read out, and the yes to that counts.
            return .step(approve(text, isCertain: false))
        } else if let i = ChoiceMatcher.exact(text, choices: choices) {
            return .step(choose([i], text, note: nil))
        }
        return .ask(isYes: isYes)
    }

    private func answer(to text: String, also: String?, _ early: Early) async -> Step {
        let isYes: Bool
        let isGrave = if case .confirming(let p) = stage { needsAllHeard(p) } else { request.risk == .high }
        // Asked, and answered with something that is no clear yes or no.
        let doubted = memory.touch, waiting = memory.notesBefore
        let told = lastSpoken
        if let s = steer(text, also, early) {
            // Whoever reads the next sentence has to know what "there" is.
            memory.talk = (memory.talk + (told.isEmpty ? [] : ["Agent: \(told)"]) + ["User: \(memory.isSecret ? Self.unwritten : text)"]).suffix(12)
            return s
        }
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
        let readBack: String? = if let doubted { doubted.question } else if case .confirming(let p) = stage { p.statement } else { nil }
        // While several answers are confirmed, a correction may be about any of the questions.
        let isReview = doubted == nil && readBack != nil && isQuestionnaire && request.questions.count > 1
        let turn = InterpreterTurn(
            question: isReview ? tx("Are your answers correct?", tr: "Cevapların doğru mu?") : question, options: isReview ? [] : choices, allowsMultiple: allowsMultiple,
            readBack: readBack, review: isReview ? request.questions.map { ReviewedAnswer(question: $0, answer: (answers[$0.id] ?? []).joined(separator: ", ")) } : [], lastSpoken: [memory.toldBefore, lastSpoken].compactMap { $0 }.joined(separator: " "),
            heardOnly: cutAt.flatMap { $0.count < lastSpoken.count ? $0 : nil },
            saidBefore: notes.flatMap(\.said).map { $0.count > InterpreterTurn.long ? "\($0.prefix(300)) […] \($0.suffix(200))" : $0 },
            mayAskBack: turnsBack < Self.maxTurnsBack, mayLook: looker != nil, userSaid: text, alsoHeard: also, live: view, screen: hands == nil ? nil : memory.screen, startsNow: startsNow)
        let spoken = [memory.toldBefore, lastSpoken].compactMap { $0 }.joined(separator: " "), before = memory.talk + ["Agent: \(spoken)"]
        memory.toldBefore = nil
        memory.talk = (before + ["User: \(text)"]).suffix(12)
        if let looker, Text.words(text).count > 2 { await looker.overhear(text, said: before) }
        let ahead = lookAhead(text)
        if let hands, let driver, let screen = memory.screen, !memory.isLong, doubted == nil, ScreenWish.mayMove(text) { memory.ahead = Steering.thinkAhead(text, screen, hands, driver) }
        // Whoever needs it has taken it.
        defer { memory.ahead?.move.cancel(); memory.ahead = nil }
        // Who tells much rests often. Not every breath is worth reading all of it, and the phone waits longer then.
        if isGuess, memory.isLong { try? await Task.sleep(for: .milliseconds(text.count > 3000 ? 1200 : 600)) }
        turnsAsked += 1
        lastAsked = turn.id
        let number = turnsAsked
        thinking = number
        defer { thinking = nil }
        do {
            let work = Task { try await interpreter.interpret(turn) { i in Task { await self.foresee(i, text, number, early) } } }
            // Nobody has to understand a plain question before it is answered.
            if let ahead, takesWords, !isConfirming, !isYes, !memory.isLong, Lexicon.onlyAsks(text), !LiveWish.isMentioned(in: text) {
                let first = await soonest(ahead) { _ = try? await work.value }
                if case .nothing = first {} else {
                    thinking = nil
                    trace = "asked"
                    _ = promise(Interpretation(.ask, isDone: false, look: text), text, text)
                    memory.looking?.ahead = ahead
                    if let step = await answerNow(first) { return step }
                }
            }
            let i = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            thinking = nil
            trace = i.intent.rawValue + (i.isDone ? "" : "+")
            if let doubted, let step = doubt(doubted, waiting, i, text) { ahead?.cancel(); return step }
            let step = isYes ? approve(text, action: trusted(i.action), isCertain: true) : decide(i, text)
            guard step.looks else { ahead?.cancel(); return step }
            memory.looking?.ahead = ahead
            if let ahead, let answer = await answerNow(await soonest(ahead) { await Self.patience(ahead.opening) }), !Task.isCancelled {
                guard let on = i.live else { return answer }
                // The answer stands in for the promise to look, and what was said of the picture stood there.
                var both = answer
                both.text = "\(aboutPicture(on)) \(answer.text)"
                lastSpoken = both.text
                return both
            }
            if Task.isCancelled { ahead?.cancel() }
            return step
        } catch {
            ahead?.cancel()
            trace = "failed"
            if memory.isLong, !Task.isCancelled {
                var step = keepAll(text)
                step.problem = "interpreter: \(Problem.category(error))"
                return step
            }
            // The session understands the words itself.
            var step = isYes ? approve(text, isCertain: true) : isChat ? passOn(text, tx("Okay, I'll pass that on word for word.", tr: "Tamam, söylediklerini aynen iletiyorum.")) : again(tx("I can't work out your answer just now.", tr: "Cevabını şu an yorumlayamıyorum."))
            step.problem = "interpreter: \(Problem.category(error))"
            return step
        }
    }

    /// "I approve the deletion" after a deletion and a publication needs no model, unless the other recogniser heard something else.
    private func isPlainPart(_ text: String, _ also: String?, of statement: String, _ divide: (String) -> (yes: [String], rest: [String])?) -> Bool {
        let words = ReadBack.withoutOnly(text)
        guard Text.words(text).count <= 8, !text.contains("?"), Lexicon.confirms(words, statement), !Lexicon.changesTheAction(words), !Lexicon.hasCondition(words),
              !Lexicon.postpones(words, statement), !Lexicon.givesNoLeave(text, statement, isGrave: true), let part = divide(text) else { return false }
        return also.map { !Lexicon.hasNegation($0) && divide($0)?.yes == part.yes } ?? true
    }

    private func decide(_ understood: Interpretation, _ text: String) -> Step {
        var meant = understood
        if let goal = meant.screen {
            meant.screen = nil
            if hands != nil, meant.live != false, !memory.isLong { return moves(to: goal, besides: meant, text) }
        }
        guard let on = meant.live else { return judge(meant, text) }
        var i = meant
        i.live = nil
        i.reply = i.reply.map { Text.sentences($0).filter { !Self.tellsOfThePicture($0) }.joined(separator: " ") }.flatMap { $0.isEmpty ? nil : $0 }
        // The wish is no work for the session.
        let isOnlyWish = i.instruction.map { LiveWish.match($0) != nil } ?? false
        if isOnlyWish { i.instruction = nil }
        // Whoever wants to look stays on the line.
        if on { i.isDone = false }
        // "Open it, I'll look and let you know": they look in this call. Claude does not ring again after it all the same.
        if on, i.intent == .later, !memory.isLong {
            if Lexicon.promises(text) || Lexicon.willLook(text) { memory.putsOff = .promise }
            return picture(true)
        }
        if i.instruction == nil, i.look == nil, isOnlyWish && i.intent == .instruct || i.reply == nil && [.ask, .tell, .unclear].contains(i.intent) { return picture(on) }
        // The rest of the answer is for somebody who is about to look, or no longer does.
        let before = view
        view.isShown = on && before.problem == nil
        var step = judge(i, text)
        view = before
        if step.resumes { return step }
        step.text = "\(aboutPicture(on)) \(step.text)"
        lastSpoken = step.text
        if on, step.commit != nil { step.goesOn = true }
        return step
    }

    /// Only the picture comes or goes. What was asked stays open, and what was read back still waits for its yes.
    private func picture(_ on: Bool) -> Step {
        failures = 0
        looked()
        let said = aboutPicture(on)
        guard case .confirming(let p) = stage else { return say(said, .reply) }
        return say(p.isHeard ? "\(said) \(p.ask)" : "\(said) \(p.statement) \(p.ask)", .confirmation)
    }

    /// Looking takes a while. A yes after it does not start what cannot be taken back without a read-back.
    private func looked() {
        guard request.risk == .high else { return }
        memory.isMatterHeard = false
        // Nor does the first sentence count that they had heard before it.
        memory.opening = ""
    }

    private func aboutPicture(_ on: Bool) -> String {
        memory.wantsLive = on
        guard on else { return view.isShown ? tx("Okay, I turned it off.", tr: "Tamam, kapattım.") : tx("Nothing is being shown right now.", tr: "Şu an açık bir görüntü yok.") }
        return view.problem ?? (view.isShown ? tx("The picture is on your phone.", tr: "Görüntü telefonunda açık.") : LiveView.opens)
    }

    /// The model says it although this is said for it.
    private static func tellsOfThePicture(_ s: String) -> Bool {
        Text.words(s).count <= 7 && Text.matches(Text.folded(s), tx("\\b(opening|showing|turning|turned|closing|closed|here (it is|you go)|on your (phone|screen)|let me show)\\b", tr: "\\b(aciyorum|actim|gosteriyorum|kapatiyorum|kapattim|gosteremiyorum|acamiyorum|goruntuyu|ekrani)\\b"))
    }

    private func judge(_ meant: Interpretation, _ text: String) -> Step {
        var i = meant
        if isReport, i.look != nil, looker != nil, i.intent == .deny || i.intent == .approve && !(trusted(i.action).map(WordRisk.actions) ?? false) {
            // Nothing is decided here. "No problem. Check if the tests passed."
            i.intent = .tell
        }
        if memory.isLong {
            // Whoever talks for minutes is only catching their breath, unless they say that this was all.
            if memory.goesOnTalking { i.isDone = false }
            if i.intent == .unclear || i.intent == .later { return keepAll(text) }
            // A decision would end the matter, and perhaps the call, in the middle of what they are saying. It is asked for again when they have finished.
            let isWish = i.intent == .instruct && !takesWords && !isQuestionnaire
            if memory.goesOnTalking, i.intent == .deny && !isReport || isWish && i.look == nil { return keepAll(text) }
            // Every word stays, whatever becomes of the decision. The model's one sentence about them is not needed.
            if i.intent == .approve && !isReport || i.intent == .choose || i.intent == .deny && !isReport {
                notes.append(Note(said: [text]))
                if !isQuestionnaire { i.instruction = nil }
                i.look = nil
            } else if !isQuestionnaire { i.instruction = nil }
        } else if let question = i.look, [.approve, .choose, .deny].contains(i.intent) {
            // The decision goes first, and with it the question: afterwards the call may be over.
            i.reply = nil
            i.instruction = [i.instruction, Self.asking(question)].compactMap { $0 }.map(Text.asSentence).joined(separator: " ")
        }
        if i.look != nil, looker != nil, i.instruction == nil {
            // "The login still fails. Which file is the button in, have a look." is more than its question.
            if i.intent == .instruct || i.intent == .tell && Text.sentences(text).count > 1 { i.instruction = text }
        }
        // "Look at that file, what does it say?" is a question, whatever the model calls it.
        if i.look != nil, looker != nil, i.intent == .tell || i.intent == .instruct || i.intent == .unclear { i.intent = .ask }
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
            if isChat, failures >= 1, !isConfirming { return passOn(text, tx("Okay, I'll pass that on word for word.", tr: "Tamam, söylediklerini aynen iletiyorum.")) }
            return again(tx("I didn't quite get that.", tr: "Bunu tam anlayamadım."))
        case .later:
            // Like hanging up: nothing is decided, and the session gets what was told right away.
            if takesWords, let words = soFar.0 {
                stage = .finished
                var step = say(tx("Okay, I passed on what you said.", tr: "Tamam, söylediklerini ilettim."), .nothing)
                step.commit = words
                step.endsCall = true
                return step
            }
            var step = say(request.kind == .talk ? tx("Okay.", tr: "Tamam.") : sentence(i.reply, text) ?? tx("Okay, take a look when you can. You can also answer in the chat.", tr: "Tamam, sonra bakarsın. Cevabını sohbetten de yazabilirsin."), .nothing)
            step.endsCall = true
            return step
        case .ask: return reply(to: i, text)
        case .tell: return tell(i, text)
        case .deny:
            if isReport { return tell(i, text) }
            return deny(text, reason: i.instruction, reply: i.reply)
        case .choose:
            guard select(i.question) else { return again(tx("I'm not sure which question you want to change.", tr: "Hangi soruyu değiştirmek istediğini anlayamadım.")) }
            let picked = i.choices.map { $0 - 1 }
            guard !picked.isEmpty, Set(picked).count == picked.count, picked.allSatisfy(choices.indices.contains), picked.count == 1 || allowsMultiple else {
                return again(tx("I'm not sure which option you want.", tr: "Hangi seçeneği istediğini anlayamadım."))
            }
            let note = i.instruction.flatMap { restates($0, picked) ? nil : $0 }
            return choose(picked, text, note: note)
        case .instruct:
            guard select(i.question) else { return again(tx("I'm not sure which question you want to change.", tr: "Hangi soruyu değiştirmek istediğini anlayamadım.")) }
            return instruct(i, text)
        case .approve:
            // "Okay, but make it blue first" and "don't you delete it" are no approval, whatever the model says.
            var words = if case .confirming(let p) = stage { Lexicon.withoutOnlyThat(text, p.statement) } else { text }
            let asked = if case .confirming(let p) = stage { p.statement } else { "\(request.prompt) \(request.summary) \(request.detail ?? "")" }
            if Lexicon.isEnglish(text), !memory.isLong {
                words = Lexicon.fromTheYesOn(words)
                if !isConfirming, !isReport, !composer.namesNothing { words = Lexicon.withoutOnlyThat(words, composer.approval()) }
                words = Lexicon.withoutReasons(words, asked)
            }
            let isGrave = if case .confirming(let p) = stage { needsAllHeard(p) } else { request.risk == .high }
            if let look = meant.look, text.contains("?"), !memory.isLong, Lexicon.givesNoLeave(text, asked, isGrave: isGrave) { return reply(to: Interpretation(.ask, instruction: meant.instruction, reply: meant.reply, look: look), text) }
            // Between so many other words a yes is not found by rules. The session gets all of them and sees it there.
            if memory.isLong, Lexicon.changesTheAction(words) || Lexicon.hasCondition(words) || !Lexicon.hasAffirmation(text) { return keepAll(text) }
            let isPlain = !Lexicon.changesTheAction(words) && !Lexicon.postpones(words, asked) && (i.instruction != nil || !Lexicon.hasCondition(words))
                && (memory.isLong || !Lexicon.givesNoLeave(text.contains("?") ? text : Lexicon.fromTheYesOn(text), isConfirming ? asked : "\(asked) \(composer.approval())", isGrave: isGrave))
            let extra = i.instruction.map { Note(said: [text], wish: checked($0, text).wish) }
            if case .confirming(var pending) = stage {
                // Two have to agree that it was a yes: the model and the words.
                // "I approve the release too" is no yes to a mere deletion.
                if ReadBack.addsDanger(text, to: pending.isWords ? pending.fresh.last?.wish ?? "" : pending.statement), i.instruction == nil { return pending.isWords ? instruct(i, text) : again(tx("I'm not sure I got that.", tr: "Emin olamadım.")) }
                guard isPlain, Lexicon.confirms(words, pending.statement) || Lexicon.isEnglish(text) && !isGrave && English.hums(text), !isGrave || !Lexicon.isEnglish(text) || !English.namesOther(text, than: pending.statement) else { return i.instruction != nil ? instruct(i, text) : again(tx("I'm not sure I got that.", tr: "Emin olamadım.")) }
                noteLong(text)
                // A "tamam" somewhere in minutes of words starts nothing.
                if memory.isLong, memory.goesOnTalking || needsAllHeard(pending) { return confirm(pending) }
                if let extra {
                    guard pending.outcome.verdict == .allow else { return instruct(i, text) }
                    pending.fresh.append(extra)
                    if extra.isRisky {
                        pending.statement += " \(Self.alongWith(extra))"
                        return confirm(pending)
                    }
                    pending.done = tx("Okay, that's approved, and I made a note of the rest.", tr: "Tamam, onayını aldım, diğerini de not ettim.")
                }
                return confirmed(pending, text)
            }
            // Praise for something that asked for no leave. Only what the model can name, and what is risky, counts as waiting for a yes.
            if isReport {
                if isPlain, let action = trusted(i.action), WordRisk.actions(action) { noteLong(text); return approve(text, action: action, extra: extra, isCertain: false) }
                // The model names nothing, but the chat does. Better read out than passed on as a yes that does not count.
                if isPlain, request.kind == .talk, Text.matches(Text.folded(text), tx("\\b(i approve|approved?|i allow|(my|got) (approval|permission|okay)|go ahead)\\b", tr: "\\bonay(l|im)\\w*|\\bizin ver")),
                   case let all = Text.sentences(Text.speakable(written, limit: .max)), let i = all.lastIndex(where: { WordRisk.actions($0) && WordRisk.asksForGoAhead($0) }) {
                    // "The new version is ready. I'm waiting for your approval to release it.": the sentence before says what.
                    noteLong(text)
                    return approve(text, action: "\(Composer.approvingThis) \(all[max(0, i - 1)...i].map(Text.asSentence).joined(separator: " "))", extra: extra, isCertain: false)
                }
                // "Sil o tabloyu" is an order of its own, whatever the model calls it.
                return WordRisk.isRiskyInstruction(text) ? instruct(Interpretation(.instruct, reply: i.reply, isDone: i.isDone), text) : tell(i, text)
            }
            guard choices.isEmpty, !isQuestionnaire else { return again(tx("I'm not sure which option you want.", tr: "Hangi seçeneği istediğini anlayamadım.")) }
            guard isPlain else { return i.instruction != nil ? instruct(i, text) : again(tx("I'm not sure if you meant to approve.", tr: "Onay mı verdin, emin olamadım.")) }
            return approve(text, action: trusted(i.action), extra: extra, isCertain: isClearYes(text) && !hasAskedElse)
        }
    }

    /// Clear enough to count without a read-back.
    private func isClearYes(_ text: String) -> Bool {
        guard Lexicon.isEnglish(text) else { return Lexicon.hasAffirmation(text) }
        return request.risk == .high ? Lexicon.hasAffirmation(text) && !English.restsOnCan(text) && !English.namesOther(text, than: composer.approval()) : Lexicon.hasAffirmation(text) || English.repeatsOrder(text, composer.approval()) || English.hums(text)
    }

    /// The outcome of a long talk has room for a word or two. The rest goes along as a note.
    private func noteLong(_ text: String) {
        if memory.isLong, notes.last?.said != [text] { notes.append(Note(said: [text])) }
    }

    /// Long answers to questions, which stand nowhere else until all of them are confirmed.
    private var longAnswers: [Note] { ownWords.filter { $0.count > InterpreterTurn.long }.map { Note(said: [$0]) } }

    /// What was told is noted word for word, also when nobody could make sense of it.
    private func keepAll(_ text: String) -> Step {
        keepUnconfirmed()
        failures = 0
        turnsBack += 1
        if notes.last?.said != [text] { notes.append(Note(said: [text])) }
        return say("\(text.contains("[…]") ? tx("I noted what you said, but I missed part of it.", tr: "Söylediklerini not aldım ama bir kısmını anlayamadım.") : tx("I noted everything you said.", tr: "Söylediklerinin hepsini not aldım.")) \(takesWords ? more : shortQuestion)", .reply)
    }

    /// Nobody is asked while they look.
    private var more: String { view.isShown ? "" : Self.anythingElse }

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
            return say(tx("Okay, take your time.", tr: "Tamam, bekliyorum."), isConfirming ? .confirmation : .reply)
        }
        if isQuestionnaire { return instruct(i, text) }
        if case .confirming(let p) = stage {
            // "You got that wrong, no problem" takes back what was read out.
            if memory.isLong { keepUnconfirmed() }
            stage = .reply
            if !isReport, p.outcome.verdict == .allow, !i.isDone, !memory.isLong { return say("\(sentence(i.reply, text) ?? tx("Got it.", tr: "Anladım.")) \(shortQuestion)", .reply) }
        }
        // "No, that's all" to "Anything else?" is only a goodbye. "Okay, thanks" to a question of the session is its answer.
        let asked = ownQuestion
        let isGoodbye = !notes.isEmpty && i.isDone && Text.words(text).count <= 4 && Self.asksForMore(asked ?? "")
            || (request.kind == .talk || !notes.isEmpty) && Lexicon.isGoodbye(text)
        if isGoodbye, i.isDone, notes.isEmpty {
            var step = say(sentence(i.reply, text) ?? tx("Okay.", tr: "Tamam."), .nothing)
            step.endsCall = true
            return step
        }
        if !isGoodbye { notes.append(Note(asked: Text.words(text).count <= 4 ? asked : nil, said: [text])) }
        // A permission or a plan needs its own yes or no.
        guard takesWords else { return goOn(i.reply, text, orAsk: true) }
        return i.isDone ? commit(told(sentence(i.reply, text) ?? tx("Okay, I passed it on.", tr: "Tamam, ilettim."))) : goOn(i.reply, text, orAsk: !isReport && !memory.isLong)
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
        let said = sentence(reply, text, mayAsk: true) ?? tx("Got it.", tr: "Anladım.")
        if said.hasSuffix("?") || !orAsk && Text.folded(said).contains(tx("listening", tr: "dinliyorum")) { return say(said, .reply) }
        // Once is enough in a call of their own; a second piece of work is only confirmed.
        if request.kind == .talk, memory.hasAskedForMore || view.isShown { return say(said, .reply) }
        memory.hasAskedForMore = true
        return say("\(said) \(orAsk ? shortQuestion : more)", .reply)
    }

    /// Words of the model that may be spoken. Never a claim that something risky happens, never a request for leave.
    private func sentence(_ reply: String?, _ text: String, mayAsk: Bool = false, limit: Int = 260) -> String? {
        guard let reply else { return nil }
        let kept = Text.sentences(Text.speakable(reply, limit: limit)).filter { !$0.contains("?") || mayAsk && !WordRisk.asksForGoAhead($0) && !(view.isShown && Self.asksForMore($0)) }.joined(separator: " ")
        let folded = Text.folded(kept)
        guard !kept.isEmpty, !WordRisk.actions(kept), !WordRisk.invented(in: kept, notIn: text), !Text.matches(folded, tx("\\b(approv|permission|permit|consent|allow|onay|izin|izn)", tr: "\\b(onay|izin|izn)")) else { return nil }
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
        // In a free call nothing is open, but something that the session wrote may wait: "I approve" alone must not start it.
        let isDangerous = isOpen && request.risk == .high || request.kind == .talk && WordRisk.actions(written) && Lexicon.confirms(rest, written) || notes.contains(where: \.isBesideOpenApproval) || WordRisk.isRiskyInstruction(rest) || isOpen && Lexicon.hasAffirmation(rest) && WordRisk.actions(request.detail ?? "")
        let words = message(notes)
        // Their own words hold the yes to the request too, and that one counts.
        if read.isEmpty { return isDangerous ? "\(words) \(isApproved ? ApprovalNote.partly : ApprovalNote.text)" : words }
        return "\(words) \(ApprovalNote.confirmed(read))" + (isDangerous ? " " + ApprovalNote.partly : "")
    }

    /// Counts when the user hangs up now, or decides on the screen: as the answer, and as a message of its own.
    private var soFar: (Outcome?, String?) {
        let all = notes + unconfirmed + longAnswers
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
        // They are looking, and only they end that. The session can make sense of the words meanwhile.
        if startsNow, view.isShown {
            stage = .reply
            failures = 0
            return say(done, .reply, order: "\(marked([Note(said: [text])])) \(ApprovalNote.unclear)")
        }
        keepUnconfirmed()
        notes.append(Note(said: [text]))
        var step = commit(told(done))
        if var outcome = step.commit {
            outcome.text = "\(outcome.text ?? "") \(ApprovalNote.unclear)"
            step.commit = outcome
        }
        return step
    }

    /// "Use SQLite as the database" next to the choice SQLite says nothing new.
    private func restates(_ note: String, _ picked: [Int]) -> Bool {
        let known = Text.words(picked.map { choices[$0].label }.joined(separator: " ") + " " + question) + (Language.current == .en ? ["use", "with", "the", "a", "and", "as", "for", "go", "pick", "choose", "option", "it", "to", "make", "do", "want", "i", "please"] : ["olarak", "ve", "olsun", "kullan", "sec", "secenek", "yap", "ile", "icin"])
        return Text.words(note).allSatisfy { w in known.contains { $0.prefix(4) == w.prefix(4) } }
    }

    /// Moves to the question the user is correcting. False when that is not clear.
    private func select(_ number: Int?) -> Bool {
        guard case .confirming = stage, isQuestionnaire, request.questions.count > 1 else { return true }
        guard let number, request.questions.indices.contains(number - 1) else { return false }
        current = number - 1
        return true
    }

    // MARK: The screen they look at

    /// What they want changed starts while they look. A permission, a plan and a questionnaire have no room for it.
    private var startsNow: Bool { takesWords && (view.isShown || hands != nil) }
    private static var unwritten: String { tx("(A password, not written down.)", tr: "(Şifre söylendi, yazıya geçirilmedi.)") }

    /// Work that leaves now. Nothing of it stays among the notes, or it would be done twice.
    private func order(_ note: Note, _ reply: String?, _ text: String) -> Step {
        stage = .reply
        failures = 0
        memory.putsOff = nil
        let words = WordRisk.onlyChangesTheScreen(note.text) ? message([note]) : marked([note])
        return say(sentence(reply, text) ?? tx("Okay, I'm on it.", tr: "Tamam, başlıyorum."), .reply, order: words)
    }

    /// What needs no model: the answer to a question about a touch, and plain wishes. Nil: somebody has to read it. Only thinks and asks, `act` does the touching.
    private func steer(_ text: String, _ also: String?, _ early: Early) -> Step? {
        guard hands != nil else { return nil }
        trace = "screen"
        let wasCut = memory.wasCut
        memory.wasCut = false
        if wasCut, !memory.isLong, ScreenWish.isStop(text) {
            early.heard(true)
            return ofScreen(say(tx("Okay, I stopped.", tr: "Tamam, durdum."), .reply))
        }
        // "Ayarlara git, sonra …": the comma takes as long as an end. A little later only a real end is one.
        func isWhole() { Task { try? await Task.sleep(for: .milliseconds(300)); early.heard(true) } }
        // Before a yes, and as long as the keyboard stands in the field.
        let last = memory.touch?.act ?? memory.lastTouch
        if let p = memory.touch {
            switch memory.isLong ? .other : p.answer(text, also: also) {
            case .yes:
                early.heard(true)
                // They have to have heard what it is about, to its end, and nothing may have been said since.
                guard lastSpoken.hasSuffix(p.question), cutAt?.contains(p.question) ?? true else { return cutAt != nil && lastSpoken.hasSuffix(p.question) ? resumed : ask(p) }
                memory.touch = nil
                return move(.approved(p), p.wish)
            case .no:
                early.heard(true)
                return leave(p)
            case .other:
                if Lexicon.missedIt(text) { return ask(p) }
                // It dies with any other sentence. Work that waited behind it is noted.
                (memory.touch, memory.notesBefore) = (nil, nil)
            }
        }
        if let w = memory.which {
            memory.which = nil
            if !memory.isLong, let e = ScreenWish.pick(text, from: w.all) {
                early.heard(true)
                var wish = w.wish
                if wish.goal != nil { wish.story.append("the user means \(ScreenSpeech.name(e)) at \(Int(e.frame.x)),\(Int(e.frame.y))") }
                // The rows may have changed places since then.
                let now = if let was = w.screen, let screen = memory.screen { Surroundings(of: e, on: was).find(e, on: screen) } else { e }
                let act = ScreenAct.tap(now ?? e)
                if now == nil, let screen = memory.screen, TouchRisk.of(act, on: screen) != nil { return after(wish, told: ScreenSpeech.failed(.gone, act)) }
                return touch(w.isLong ? .hold(now ?? e) : act, wish)
            }
            memory.notesBefore = nil
        }
        // Before anybody else gets to read it.
        // What only the other recogniser took for one is read by nobody either.
        if !memory.isLong, let secret = ScreenSecret.find(text, on: memory.screen, last: last) ?? also.flatMap({ ScreenSecret.find($0, on: memory.screen, last: last) == nil ? nil : .unclear }) {
            memory.isSecret = true
            memory.also = nil
            early.heard(true)
            guard case .type(let act) = secret else {
                failures = 0
                return say(tx("I kept that password to myself. Tell me in one sentence what goes into which field.", tr: "Şifreyi kimseye iletmedim. Hangi alana ne yazacağımı tek cümlede söyler misin?"), .reply)
            }
            return touch(act, Wish())
        }
        // A late or a second "evet" is no message to the session: there it could pass for a yes to anything.
        if !memory.isLong, request.kind == .talk, !isConfirming, memory.ofScreen == lastSpoken, ScreenWish.isBareAnswer(text) {
            early.heard(true)
            return ofScreen(say(tx("I'm listening.", tr: "Dinliyorum."), .reply))
        }
        guard !memory.isLong, LiveWish.match(text) == nil, ChoiceMatcher.exact(text, choices: choices) == nil else { return nil }
        let isAsked = hasJustAsked && !isReport || isConfirming
        let match = ScreenWish.match(text, on: memory.screen, last: memory.lastTouch, isAsked: isAsked)
        // "Do you allow it?" says nothing of it. What stands before that does.
        let asked = isConfirming || composer.namesNothing || request.kind == .permission || request.kind == .plan ? "\(lastSpoken) \(request.prompt)" : question
        if isAsked, asksForLeave, ScreenWish.answers(asked, text, match) { return nil }
        // "What should a tap on it do?" "Ayarları aç." is an answer. Nobody answers with a scroll.
        if isAsked, !isConfirming, choices.isEmpty, !composer.isPlainYesNo, request.kind != .permission, request.kind != .plan {
            guard isSurelyFinger(match, text) else { return nil }
        }
        var wish = Wish(said: text)
        switch match {
        case .act(let a):
            isWhole()
            return touch(a, wish)
        case .which(let all, let isLong):
            isWhole()
            return which(all, isLong, wish, on: memory.screen)
        case .already(let said): return say(said, .reply)
        case .disabled(let e): return say(tx("“\(ScreenSpeech.name(e))” can't be pressed right now.", tr: "“\(ScreenSpeech.name(e))” şu an basılabilir değil."), .reply)
        case .close: return say(tx("Should I turn off the picture, or end the call?", tr: "Görüntüyü mü kapatayım, aramayı mı?"), .reply)
        case .goal: wish.goal = text
        case nil: return nil
        }
        isWhole()
        return move(.goal, wish)
    }

    /// `step` is only about the touching, see `Memory.ofScreen`.
    private func ofScreen(_ step: Step) -> Step {
        memory.ofScreen = lastSpoken
        return step
    }

    /// "Yeniden başlatayım mı?", and everything that only waits for a yes. "Nasıl olmuş?" does not.
    private var asksForLeave: Bool {
        request.kind == .permission || request.kind == .plan || isConfirming
            || WordRisk.asksForGoAhead(question) || Text.matches(Text.folded(question), "\\b\\w+([ea]y[iu]m|[ea]l[iu]m|s[iu]n(l[ea]r)?|m[ea]m[iu]) (m[iu]|ist)|\\b(should|shall|may|can|could) (i|we)\\b|\\b(want|like) me to\\b")
    }

    /// "Ayarlara git" answers no question about how it turned out, but may well answer "Where should it lead?".
    private func isSurelyFinger(_ match: ScreenWish.Match?, _ text: String) -> Bool {
        switch match {
        case .act(.scroll)?: return true
        case .act?, .which?, .goal?:
            let asked = Text.folded("\(question) \(ownQuestion ?? "")"), said = Text.words(text).joined(separator: " ")
            guard !Text.matches(asked, "\\b(dokun\\w*|bas(il|in|ti)\\w*|tikla\\w*|nere\\w*|hangi\\w*|ne (yap|ol|goster|ac)\\w*|ekran\\w* (ac|git|don)\\w*|where|which|tap\\w*|press\\w*|click\\w*|what (should|happens|do)|go to|open)\\b") else { return false }
            // "Ayarlara git, bildirimleri kapat."
            if case .goal? = match, Text.matches(said, "\\b(git|gir|bas|tikla|dokun|kaydir|geri don)\\b") { return true }
            return Text.matches(said, "\\b(git|gir|bas|tikla|dokun|kaydir|geri don)(er misin|ar misin|ir misin|sene|sana|elim|alim)?$|^(go (to|back)|tap|press|click|scroll)\\b")
        default: return false
        }
    }

    /// One touch that is known already. What needs a yes is asked right away.
    private func touch(_ act: ScreenAct, _ wish: Wish) -> Step {
        guard let screen = memory.screen, let risk = TouchRisk.of(act, on: screen) else { return move(.act(act), wish) }
        return ask(PendingTouch(act, risk, on: screen, wish))
    }

    private func ask(_ p: PendingTouch, after told: String = "") -> Step {
        failures = 0
        memory.touch = p
        memory.hasMoved = true
        return say("\(told) \(p.question)", .confirmation)
    }

    private func which(_ all: [ScreenElement], _ isLong: Bool, _ wish: Wish, on screen: ScreenState?, after told: String? = nil) -> Step {
        memory.which = (all, isLong, wish, screen)
        memory.hasMoved = true
        return say(told ?? ScreenSpeech.which(all), .reply)
    }

    private func move(_ first: Movement.First, _ wish: Wish, saying text: String? = nil) -> Step {
        failures = 0
        var ahead: Movement.Ahead?
        if case .goal = first, let goal = wish.goal {
            ahead = memory.ahead
            memory.ahead = nil
            if ahead == nil, let hands, let driver, let screen = memory.screen { ahead = Steering.thinkAhead(goal, screen, hands, driver) }
        }
        memory.moving = Movement(first: first, wish: wish, ahead: ahead)
        // One touch is done before a word about it would be over. The model needs a moment, and they should know that they were heard.
        let isShort = if case .goal = first { false } else { wish.goal == nil }
        var step = isShort && text == nil ? Step(text: "", expects: .reply) : say(text ?? tx("Okay.", tr: "Tamam."), .reply)
        step.acts = true
        return step
    }

    /// The interpreter found a wish about the screen. What else they said comes after it.
    private func moves(to goal: String, besides rest: Interpretation, _ text: String) -> Step {
        var wish = Wish(goal: goal, said: text), meanwhile: String?
        switch rest.intent {
        case .ask where rest.instruction == nil && rest.look == nil:
            // An answer is said while the screen moves.
            if Lexicon.seemsToAsk(text) { meanwhile = sentence(rest.reply, text) }
        case .instruct where rest.instruction == nil && rest.look == nil, .unclear: break
        case .tell where rest.reply == nil && rest.instruction == nil: break
        default: wish.rest = rest
        }
        if let work = wish.rest?.instruction {
            // They may hang up before it leaves.
            memory.notesBefore = notes
            notes.append(Note(said: [text], wish: checked(work, text).wish))
        }
        // The interpreter's words may be plain where theirs were not.
        if let screen = memory.screen, let m = ScreenWish.match(goal, on: screen, last: memory.lastTouch) {
            switch m {
            case .act(let a):
                var one = wish
                one.goal = nil
                guard TouchRisk.of(a, on: screen) != nil else { return move(.act(a), one, saying: meanwhile) }
                return touch(a, one)
            case .which(let all, let isLong):
                var one = wish
                one.goal = nil
                return which(all, isLong, one, on: screen)
            default: break
            }
        }
        return move(.goal, wish, saying: meanwhile)
    }

    /// "Hayır": it is not pressed. What they said besides still counts.
    private func leave(_ p: PendingTouch) -> Step {
        memory.touch = nil
        return after(p.wish, told: tx("Okay, I won't.", tr: "Tamam, dokunmuyorum."))
    }

    /// The model reads an answer that code could not. A yes needs both, so it is asked once more, and it never counts for the request of the call. Neither does a no.
    /// `waiting`: the notes without the work that waited behind the touch.
    private func doubt(_ p: PendingTouch, _ waiting: [Note]?, _ i: Interpretation, _ text: String) -> Step? {
        guard i.screen == nil else { return nil }
        var p = p
        func add(_ work: String, _ said: String) {
            let all = [p.wish.rest?.instruction, work].compactMap { $0 }.map(Text.asSentence).joined(separator: " ")
            if p.wish.rest == nil { p.wish.rest = Interpretation(.instruct, isDone: false) }
            p.wish.rest?.instruction = all
            p.wish.said = p.wish.said.isEmpty || waiting == nil ? said : "\(Text.asSentence(p.wish.said)) \(said)"
            memory.notesBefore = memory.notesBefore ?? notes
            notes.append(Note(said: [said], wish: checked(work, said).wish))
        }
        switch i.intent {
        case .approve:
            memory.notesBefore = waiting
            if let work = i.instruction, p.wish.rest == nil { add(work, text) }
            return ask(p, after: tx("I wasn't sure.", tr: "Emin olamadım."))
        case .deny,
             .instruct where !takesWords:
            memory.notesBefore = waiting
            guard let work = i.instruction ?? (i.intent == .instruct ? text : nil) else { return leave(p) }
            let said = Self.withoutRefusal(text)
            guard !takesWords else {
                add(work, said)
                return leave(p)
            }
            // A permission has no room for work: it goes along when the request closes, and that stays open.
            memory.touch = nil
            memory.notesBefore = nil
            keepUnconfirmed()
            failures = 0
            notes.append(Note(said: [said], wish: checked(work, said).wish))
            return say("\(tx("Okay, I won't press it, and I noted the rest.", tr: "Tamam, dokunmuyorum, diğerini de not aldım.")) \(shortQuestion)", .reply)
        case .unclear:
            memory.notesBefore = waiting
            return ask(p, after: tx("I didn't quite get that.", tr: "Bunu tam anlayamadım."))
        default: return nil
        }
    }

    /// "Yok, dokunma ona, başlığı büyüt.": the no was for the touch, the rest is work.
    private static func withoutRefusal(_ text: String) -> String {
        let rest = text.split { ",;.!".contains($0) }.map { Text.trimmed(String($0)) }.filter { !$0.isEmpty && !(Text.words($0).count <= 3 && Lexicon.hasNegation($0)) }.joined(separator: ", ")
        return rest.isEmpty ? text : rest
    }

    /// The touching is over. Now the rest of what they said, with the new screen in front of them.
    private func after(_ wish: Wish, told: String) -> Step {
        if let before = memory.notesBefore { notes = before }
        memory.notesBefore = nil
        guard let rest = wish.rest else { return ofScreen(say(told, .reply)) }
        var step = judge(rest, wish.said)
        step.text = Text.trimmed("\(told) \(step.text)")
        lastSpoken = step.text
        return step
    }

    public func act() async -> Step {
        guard let m = memory.moving, let hands else { return say(tx("The picture is gone.", tr: "Görüntü kapandı."), .reply) }
        memory.moving = nil
        // Before the first look: they may say "evet" while it is still moving.
        memory.hasMoved = true
        let started = ContinuousClock.now
        acting += 1
        let mine = acting
        let r = await Steering(hands: hands, driver: driver, isWanted: { await self.acting == mine }).run(m)
        // They have said something else, or the picture is over: what they said then has changed the memory already.
        guard acting == mine, !Task.isCancelled else {
            var step = Step(text: "", expects: .reply)
            (step.done, step.keepsTold, step.problem) = (r.done, true, r.problem)
            memory.wasCut = true
            // The service knows who has cut it: after the user's own word it tells them that this was not passed on.
            step.order = m.wish.rest?.instruction.map { checked($0, m.wish.said).wish }
            let all = notes
            if let before = memory.notesBefore { notes = before }
            (step.toldSoFar, step.asideSoFar) = soFar
            notes = all
            return step
        }
        memory.lastTouch = r.last ?? memory.lastTouch
        var step: Step
        switch r.end {
        case .asks(let p):
            step = ask(p)
            step.text = r.text
            lastSpoken = r.text
        case .which(let all, let isLong, let wish, let screen): step = which(all, isLong, wish, on: screen, after: r.text)
        case .over, .stopped: step = after(m.wish, told: r.text)
        }
        step.done = r.done
        step.problem = r.problem
        step.trace = "\(trace), \(r.touches) touched" + (step.order == nil ? "" : ", order")
        if step.commit == nil { (step.toldSoFar, step.asideSoFar) = soFar }
        step.thinkMs = Self.ms(since: started)
        return step
    }

    public func cutShort() async {
        // Behind a question that nobody has answered yet the work still waits.
        guard memory.touch == nil, memory.which == nil, let before = memory.notesBefore else { return }
        (notes, memory.notesBefore) = (before, nil)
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
        // The words of a long talk are noted already.
        var pending = Pending(outcome: Outcome(verdict: .allow, text: memory.isLong ? tx("Yes.", tr: "Evet.") : Text.asSentence(text), spoken: true), statement: statement,
                              done: isChat ? tx("Okay, I'm on it.", tr: "Tamam, devam ediyorum.") : tx("Okay, that's approved.", tr: "Tamam, onayını aldım."), isReadOut: isRisky)
        // They have named one of several things already: only that is read out, and the rest is not done.
        func withExtra(_ p: Pending) -> Pending {
            guard let extra else { return p }
            var p = p
            p.fresh = [extra]
            p.statement += " \(Self.alongWith(extra))"
            return p
        }
        if isRisky, takesWords, extra?.isRisky != true, let part = ReadBack.divide(composer.steps(statement), by: text) {
            let whole = withExtra(pending)
            pending = narrowed(pending, part)
            pending.whole = [whole]
        }
        pending = withExtra(pending)
        // Something that cannot be taken back is not started by one word among hundreds.
        guard extra?.isRisky != true, isCertain, isUndisputed, !memory.hasMoved, !(memory.isLong && isRisky), !memory.goesOnTalking || Text.sentences(text).last.map(Lexicon.hasAffirmation) == true else { return confirm(pending) }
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
        // "I approve the deletion." "I approve the release too.": the second goes with the first.
        let text = !p.isWords && Text.matches(Text.folded(text), tx("\\b(too|also|as well)\\b", tr: "\\bd[ea]\\b")) ? "\(p.outcome.text ?? "") \(text)" : text
        return ReadBack.divide(p.steps ?? (p.isWords ? ReadBack.steps(p.fresh.last?.wish ?? "", isOrder: true) : composer.steps(p.statement)), by: text)
    }

    /// The pending yes, for the named part alone.
    private func narrowed(_ p: Pending, _ part: (yes: [String], rest: [String])) -> Pending {
        var p = p
        p.statement = part.yes.joined(separator: " ")
        p.left = part.rest
        p.ask = tx("Do you approve only this?", tr: "Yalnızca bunu mu onaylıyorsun?")
        p.done = tx("Okay, you approved only this: \(p.statement) I'll leave the rest.", tr: "Tamam, yalnızca şunu onayladın: \(p.statement) Gerisini yapmıyorum.")
        return p
    }

    private static func alongWith(_ extra: Note) -> String {
        extra.isLong ? tx("I'll also pass on everything you said.", tr: "Ayrıca söylediklerinin hepsini iletiyorum.") : tx("I'll also pass this on: ", tr: "Ayrıca şunu iletiyorum: ") + extra.text
    }

    private func needsAllHeard(_ p: Pending) -> Bool { p.isReadOut || request.risk == .high || p.fresh.contains(where: \.isRisky) }

    /// The yes to a read-back. One that names only a part of it counts for that part. What cannot be divided, such as a permission, is asked once more for the rest.
    private func confirmed(_ p: Pending, _ text: String) -> Step {
        if memory.hasMoved { return confirm(p) }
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
        again.statement = "\(tx("These can't be split, so this comes with it:", tr: "Bunlar ayrılamıyor, şunu da onaylaman gerekiyor:")) \(request.kind == .permission ? Text.asSentence(ActionDescriber.joined(part.rest)) : part.rest.joined(separator: " "))"
        again.ask = tx("Do you approve that too?", tr: "Onu da onaylıyor musun?")
        again.outcome.text = [p.outcome.text, Text.asSentence(text)].compactMap { $0 }.joined(separator: " ")
        return confirm(again)
    }

    /// "No" to what a yes would have started.
    private func refuse(_ p: Pending, _ text: String) -> Step {
        guard isReport else { return deny(text, reason: nil) }
        // Nobody asked for leave in this call, so the bare word would mean nothing to the session.
        notes.append(Note(asked: "\(p.statement) \(p.ask)", said: [text]))
        stage = .reply
        return say("\(tx("Okay, I won't.", tr: "Tamam, yapmıyorum.")) \(more)", .reply)
    }

    /// Saying no starts nothing, so it needs no confirmation.
    private func deny(_ text: String, reason: String?, reply: String? = nil) -> Step {
        // "Don't delete it, archive it" may come back as a refusal although it asks for work.
        // "Don't delete the table" for "leave it alone" names the danger only to refuse it.
        if let reason, WordRisk.isRiskyInstruction(reason) || WordRisk.invented(in: Language.current == .en ? English.withoutProhibitions(reason) : reason, notIn: text) {
            return instruct(Interpretation(.instruct, instruction: reason), text)
        }
        return commit(Pending(outcome: Outcome(verdict: .deny, text: memory.isLong ? tx("No.", tr: "Hayır.") : noted(compose(reason, text), text), spoken: true), statement: "",
                              done: sentence(reply, text) ?? tx("Okay, I won't.", tr: "Tamam, yapmıyorum.")))
    }

    /// The model may tidy up the words, not turn them around. If it seems to have, the user's own words count.
    private func checked(_ proposed: String?, _ said: String) -> (wish: String, isDoubtful: Bool) {
        let wish = Text.asSentence(proposed ?? said)
        if WordRisk.invented(in: wish, notIn: said) || Lexicon.reportsAboutTheUser(wish) && !Lexicon.reportsAboutTheUser(said) || Lexicon.hasProhibition(said) != Lexicon.hasProhibition(wish) {
            // Their own words cannot be wrong. Only dangerous ones have to be heard again.
            return (Text.asSentence(said), false)
        }
        // "I made it blue" is no order. When it became one, it was probably misheard, so let the user check it.
        let orders = Set(Text.words(wish))
        if Lexicon.isEnglish(said) { return (wish, English.reportsWork(said, as: orders)) }
        let isPast = Text.words(said).contains { w in ["dim", "tim", "dum", "tum"].contains { w.hasSuffix($0) && w.count > 4 && orders.contains(String(w.dropLast(3))) } }
        return (wish, isPast)
    }

    private func instruct(_ i: Interpretation, _ text: String) -> Step {
        // "Also take out the résumé" adds to the instruction that was just read back.
        var earlier: Note?
        if case .confirming(let p) = stage { earlier = p.fresh.last }
        let said = [earlier?.wish, text].compactMap { $0 }.map(Text.asSentence).joined(separator: " ")
        var (wish, isDoubtful) = checked(i.instruction ?? text, said)
        // Without a usable sentence of the model a correction stands alone: "Delete the old form. No, keep it." would order the opposite.
        if earlier != nil, i.instruction != nil, wish == said, Lexicon.takesBack(text) { wish = Text.asSentence(text) }
        if isQuestionnaire { return record([wish], text, isDoubtful: isDoubtful) }

        let note = Note(said: (earlier?.said ?? []) + [text], wish: wish)
        let goesOn = !i.isDone && takesWords
        let isOrder = startsNow && !Lexicon.closes(text)
        if (note.isRisky || isOrder && WordRisk.pushes(note.text)) && !(isOrder && WordRisk.onlyChangesTheScreen(wish)) || isDoubtful, !note.isLong {
            var p = told(note.isRisky ? tx("Okay, passing it on.", tr: "Tamam, iletiyorum.") : tx("Okay, I passed it on.", tr: "Tamam, ilettim."))
            p.statement = tx("I'm passing this on: ", tr: "Şunu iletiyorum: ") + wish
            p.fresh = [note]
            p.goesOn = goesOn || isOrder
            p.isOrder = isOrder
            return confirm(p)
        }
        if isOrder { return order(note, i.reply, text) }
        notes.append(note)
        stage = .reply
        let reply = sentence(i.reply, text, mayAsk: !i.isDone) ?? (note.isLong ? tx("Okay, I noted all of it.", tr: "Tamam, hepsini not aldım.") : tx("Okay, I'll pass this on: ", tr: "Tamam, iletiyorum: ") + wish)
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
        var pending = Pending(outcome: Outcome(verdict: request.risk == .high && isRefusal ? .deny : .answer, choiceId: c.id, choiceLabel: c.label, text: memory.isLong ? c.label : Text.asSentence(text), spoken: true),
                              statement: tx("You're choosing “\(composer.label(c))”.", tr: "“\(composer.label(c))” seçeneğini seçiyorsun."),
                              done: tx("Okay, I passed on your choice, “\(composer.label(c))”.", tr: "Tamam, “\(composer.label(c))” seçimini ilettim."))
        if let extra {
            pending.fresh = [extra]
            pending.statement += " \(Self.alongWith(extra))"
        }
        // "No, send it without a backup" is heard once more, however it was picked.
        let isRisky = !isRefusal && (request.risk == .high || request.risk == .medium && (Lexicon.hasNegation(c.label) || WordRisk.actions(c.label))) || extra?.isRisky == true
        return !isRisky && !isDoubtful && !memory.goesOnTalking && (request.risk == .low || isRefusal || memory.isMatterHeard) ? commit(pending) : confirm(pending)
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
            return say("\(isDoubtful ? tx("Here's what I heard", tr: "Şöyle anladım") : tx("Okay", tr: "Tamam")): \(given.map(Self.brief).joined(separator: ", ")). \(question)", .reply)
        }
        // One of them may have been dangerous some answers ago.
        let isRisky = request.risk == .high || request.questions.contains { q in answers[q.id]?.contains { !q.choices.map(\.label).contains($0) && WordRisk.isRiskyInstruction($0) } ?? false }
        let list = answersInWords().joined(separator: " ")
        var pending = Pending(outcome: Outcome(verdict: .answer, answers: answers, text: ownWords.joined(separator: " / "), spoken: true), statement: list, done: tx("Okay, I passed on your answers.", tr: "Tamam, cevaplarını ilettim."))
        // Several answers are always read back: one of them may have been misheard long ago.
        if request.risk == .low, request.questions.count == 1, !isDoubtful, !isRisky, !memory.goesOnTalking {
            pending.done = tx("Okay, I passed it on: ", tr: "Tamam, ilettim: ") + "\(given.map(Self.brief).joined(separator: ", "))."
            return commit(pending)
        }
        return confirm(pending)
    }

    /// An answer as it is read back.
    private static func brief(_ answer: String) -> String {
        guard answer.count > InterpreterTurn.long else { return Text.withoutFinalMark(answer) }
        let start = answer.prefix(80).split(separator: " ").dropLast().joined(separator: " ")
        return tx("your long answer that starts with “\(start)…”", tr: "“\(start)…” diye başlayan uzun cevabın")
    }

    private func answersInWords() -> [String] {
        request.questions.enumerated().compactMap { i, q in
            answers[q.id].map { a in
                let words = a.map(Self.brief).joined(separator: ", ")
                return request.questions.count > 1 ? "\(Composer.ordinal(i + 1)) \(tx("question:", tr: "soru için:")) \(words)." : "\(tx("Your answer:", tr: "Cevabın:")) \(words)."
            }
        }
    }

    // MARK: Talking

    /// The user asked something back, or did not catch what was said. They may have asked for work in the same breath.
    private func reply(to meant: Interpretation, _ text: String, isLookedUp: Bool = false) -> Step {
        var i = meant
        if !isLookedUp, let question = i.look {
            if looker != nil { return promise(i, question, text) }
            // Nobody can look: the session finds it out after the call.
            i.instruction = [question, i.instruction].compactMap { $0 }.map(Text.asSentence).joined(separator: " ")
            i.reply = nil
        }
        // Work may stand between the questions of a long talk, and the model does not write all of it down.
        if memory.isLong, i.instruction == nil { i.instruction = text }
        failures = 0
        // Its own question changes nothing: a yes counts for what the request asks, and that is read back unless it was asked word for word.
        let answer = Text.sentences(Text.speakable(i.reply ?? "", limit: 700)).filter { !$0.contains("?") || !WordRisk.actions($0) }.joined(separator: " ")
        let unknown = tx("I don't know that right now, so I made a note. I'll look into it after the call and write to you.", tr: "Bunu şu an bilmiyorum, not aldım. Kapatınca bakıp sana yazarım.")
        if let wish = i.instruction, takesWords {
            // A question that is only passed on starts nothing, so nobody has to say yes to "When will the old records be deleted?". Dangerous words in it are marked.
            let isUnknown = Text.matches(Text.folded(answer), tx("\\b((don't|do not) know|not sure|made a note|(noted|wrote) (it|that)( down)?)\\b", tr: "\\b(bilmiyorum|not aldim)\\b"))
            if !answer.isEmpty, !isUnknown, !memory.isLong, WordRisk.isRiskyInstruction(checked(wish, text).wish) {
                // The work has to be read out first; the answer comes along.
                var step = instruct(i, text)
                step.text = "\(answer) \(step.text)"
                lastSpoken = step.text
                return step
            }
            let note = Note(said: [text], wish: answer.isEmpty ? Self.asking(wish) : checked(wish, text).wish)
            if startsNow, !Lexicon.closes(text) {
                var step = order(note, nil, text)
                let isLater = Text.matches(Text.folded(answer), tx("\\b(after the call|hang up|made a note|write to you)\\b", tr: "\\b(kapatinca|kapattiktan|aramadan sonra|not aldim|yazarim)\\b"))
                step = say(answer.isEmpty || isLater ? tx("I don't know that yet, I'm finding out now.", tr: "Bunu bilmiyorum, şimdi bakıyorum.") : answer, .reply, order: step.order)
                return step
            }
            notes.append(note)
            if answer.isEmpty, !isReport || i.isDone { return commit(told(unknown)) }
            // They have said goodbye in the same breath.
            if i.isDone, !isConfirming, !answer.hasSuffix("?"), Text.sentences(text).last.map(Lexicon.isGoodbye) == true { return commit(told(answer)) }
        } else if answer.isEmpty {
            if memory.isLong {
                // Nobody listens to their own minutes again.
                notes.append(Note(said: [text]))
                return confirm(Pending(outcome: Outcome(verdict: .instruct, text: tx("The user has a question before deciding. Answer it and ask again.", tr: "Karar vermeden önce kullanıcının sorusu var, cevapla ve tekrar sor."), spoken: true),
                                       statement: tx("I don't have the answer to that. I can pass on everything you said along with your question.", tr: "Bunun cevabı bende yok. Söylediklerinin hepsini sorunla birlikte iletebilirim."), ask: tx("Should I do that?", tr: "İleteyim mi?"), done: tx("Okay, I passed it all on.", tr: "Tamam, hepsini ilettim.")))
            }
            let asked = Text.asSentence(i.instruction ?? text)
            let outcome = Outcome(verdict: .instruct, text: "\(tx("The user has a question before deciding. Answer it and ask again:", tr: "Karar vermeden önce kullanıcının sorusu var, cevapla ve tekrar sor:")) \(noted(compose(asked, text), text))", spoken: true)
            return confirm(Pending(outcome: outcome, statement: tx("I don't have the answer to that. I can pass on your question: ", tr: "Bunun cevabı bende yok. Soruyu iletebilirim: ") + asked, ask: tx("Should I do that?", tr: "İleteyim mi?"), done: tx("Okay, I passed on your question.", tr: "Tamam, sorunu ilettim.")))
        } else if let wish = i.instruction {
            // A condition next to a question about a permission must not get lost.
            notes.append(Note(said: [text], wish: checked(wish, text).wish))
        }
        let said = answer.isEmpty ? unknown : answer
        if case .confirming(let p) = stage { return say("\(said) \(p.statement) \(p.ask)", .confirmation) }
        if said.hasSuffix("?") { return say(said, .reply) }
        return say(asking(said, hasOnlyNotes ? Self.anythingElse : shortQuestion), .reply)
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
        memory.hasMoved = false
        stage = .confirming(p)
        return say("\(p.statement) \(p.ask)", .confirmation)
    }

    private func commit(_ p: Pending, isConfirmed: Bool = false) -> Step {
        var fresh = p.fresh
        for i in fresh.indices { fresh[i].isConfirmed = isConfirmed }
        if p.isOrder, startsNow, let note = fresh.last {
            var step = order(note, nil, "")
            if !p.left.isEmpty { step.order = "\(step.order ?? "") \(ApprovalNote.refused(p.left))" }
            return step
        }
        let all = notes + fresh
        if p.isWords, p.goesOn {
            notes = all
            return goOn(p.done, "", orAsk: false)
        }
        stage = .finished
        var step = say(p.done, .nothing), outcome = p.outcome
        let isYes = outcome.verdict == .allow || outcome.verdict == .answer
        if p.left.isEmpty {
            // What they added to their yes was not read out.
            var read = p.statement
            if !isConfirmed, let extra = fresh.last { read = read.replacingOccurrences(of: " " + Self.alongWith(extra), with: "") }
            if p.isReadOut, isChat { outcome.text = "\(outcome.text ?? "") \(ApprovalNote.confirmed([read]))" }
        } else if !p.isWords {
            // No yes to what was asked, only to the part that the note quotes.
            outcome.verdict = .instruct
            outcome.text = "\(outcome.text ?? "") \(ApprovalNote.confirmed([p.statement])) \(ApprovalNote.refused(p.left))"
        }
        if p.isWords { outcome.text = marked(all) } else if !all.isEmpty {
            let words = marked(all, isApproved: isYes)
            // A permission, a plan and a questionnaire have no room for them.
            if isYes, !takesWords { step.aside = words } else { outcome.text = "\(outcome.text ?? "") \(Self.besides(words))" }
        }
        if p.isWords, !p.left.isEmpty { outcome.text = "\(outcome.text ?? "") \(ApprovalNote.refused(p.left))" }
        step.commit = outcome
        step.goesOn = !p.left.isEmpty
        return step
    }

    /// "Also update the docs" says so itself.
    static func besides(_ words: String) -> String {
        let also = tx("Also", tr: "Ayrıca")
        return words.hasPrefix(also + " ") ? words : "\(also): \(words)"
    }

    /// "No" to a read-back.
    private func startOver() -> Step {
        stage = .reply
        notes += longAnswers
        ownWords = []
        if isQuestionnaire {
            answers = [:]
            current = 0
            return say("\(tx("Okay, let's start over.", tr: "Tamam, baştan alalım.")) \(question)", .reply)
        }
        // What the session asked is still open.
        return say("\(tx("Okay, I won't pass that on.", tr: "Tamam, onu iletmiyorum.")) \(isReport ? tx("What would you like me to do?", tr: "Ne yapmamı istersin?") : shortQuestion)", .reply)
    }

    private func again(_ reason: String) -> Step {
        // To say all of it once more is asked of nobody.
        if let text = memory.longTalk { memory.longTalk = nil; return keepAll(text) }
        failures += 1
        if failures >= 3 { return giveUp(reason) }
        // What they have heard to its end need not be read again.
        if case .confirming(let p) = stage { return say(p.isHeard ? "\(reason) \(p.ask)" : "\(reason) \(p.statement) \(p.ask)", .confirmation) }
        return say("\(reason) \(shortQuestion)", .reply)
    }

    /// The voice does not get through. Where the screen has buttons the call stays open for them; otherwise the chat is the place.
    private func giveUp(_ reason: String) -> Step {
        // They are looking, and only they end that, unless nothing was heard for so long that they may have left.
        if isChat, view.isShown, memory.quietSince == nil {
            failures = 0
            return say("\(reason) \(tx("Could you say it again?", tr: "Bir daha söyler misin?"))", .reply)
        }
        if isChat {
            keepUnconfirmed()
            if !notes.isEmpty { return commit(told("\(reason) \(tx("I passed on what you've said so far.", tr: "Şimdiye kadar söylediklerini ilettim."))")) }
            var step = say("\(reason) \(tx("You can type it in the chat if you like.", tr: "İstersen sohbete yazabilirsin."))", .nothing)
            step.endsCall = true
            return step
        }
        // If the phone still sends something, the conversation continues from the question. The words wait for the tap.
        keepUnconfirmed()
        failures = 0
        return say("\(reason) \(request.hasButtons ? tx("You can answer on the screen.", tr: "Cevabını ekrandan verebilirsin.") : tx("You can type your answer in the chat.", tr: "Cevabını sohbete yazabilirsin."))", .screenApproval)
    }

    private func say(_ text: String, _ expects: CallSay.Expects, image: Int? = nil, order: String? = nil) -> Step {
        let text = Text.trimmed(text)
        lastSpoken = text
        var step = Step(text: text, expects: expects, showImage: image)
        step.order = order
        return step
    }

    /// A refusal or a question may still carry an order: "No, don't archive it, delete it all."
    private func noted(_ words: String, _ text: String) -> String {
        WordRisk.isRiskyInstruction(text) ? words + " " + ApprovalNote.text : words
    }

    /// The understood sentence plus the user's own words, when they differ.
    private func compose(_ understood: String?, _ text: String) -> String {
        let own = Text.asSentence(text)
        guard let understood, Text.words(understood) != Text.words(text) else { return own }
        return "\(Text.asSentence(understood)) [\(tx("The user's own words", tr: "Kullanıcının kendi sözleri")): “\(own)”]"
    }
}
