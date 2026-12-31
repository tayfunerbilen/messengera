import EraCore
import Foundation

/// A touch that waits for a yes to exactly itself. It has nothing to do with the open request of the call: neither yes counts for the other.
struct PendingTouch: Sendable {
    let act: ScreenAct
    /// What it says on the phone. Ends with the question.
    let question: String
    /// The yes is for what stood there then.
    let around: Surroundings
    /// The wish that this is a part of, and what was done for it already.
    var wish: Wish

    init(_ act: ScreenAct, _ risk: TouchRisk, on screen: ScreenState, _ wish: Wish) {
        self.act = act
        self.wish = wish
        question = ScreenSpeech.question(act, risk, on: screen)
        around = Surroundings(of: act.element, on: screen)
    }
}

/// What tells the "Sil" of one row from that of another, and from the same button on another page. The name alone does not.
struct Surroundings: Sendable, Hashable {
    private let name: String, path: String?, alert: String?
    /// The heading, its row, and what is read right before and after it.
    private let title: String?, row: String?, before: [String], after: [String]
    /// Which one of how many of that name.
    private let number: Int, count: Int

    init(of e: ScreenElement?, on s: ScreenState) {
        name = s.name; path = s.path; alert = s.alert
        guard let e else { (title, row, before, after, number, count) = (nil, nil, [], [], 0, 0); return }
        let all = s.elements, likes = Self.likes(e, all), at = all.firstIndex(of: e) ?? all.endIndex
        // A clock that goes on changes nothing. Among several of the same name it may be what tells them apart: "09:30", "Sil".
        func says(_ l: String, beside: Bool = false) -> Bool { l.contains { $0.isLetter || $0.isNumber } && (beside || !Text.matches(l, "^\\W*\\d{1,2}([:.]\\d{2}){1,3}\\W*$")) }
        func stays(_ o: ScreenElement) -> Bool { says(o.steadyWords, beside: likes.count > 1 && abs(o.frame.y + o.frame.height / 2 - e.frame.y - e.frame.height / 2) < max(e.frame.height, 44) * 1.5) }
        title = all.first { $0.kind == .text && says($0.steadyWords) }?.steadyWords
        row = ScreenSpeech.row(e, on: s).map { ScreenElement.steady($0) }.flatMap { says($0, beside: likes.count > 1) ? $0 : nil }
        // Its own state too: a switch that somebody else has pressed meanwhile would go back.
        before = all[..<at].filter(stays).suffix(3).map(\.steadyWords) + [e.steadyWords]
        after = all[min(at + 1, all.endIndex)...].filter(stays).prefix(3).map(\.steadyWords)
        number = likes.firstIndex(of: e) ?? -1; count = likes.count
    }

    private static func likes(_ e: ScreenElement, _ all: [ScreenElement]) -> [ScreenElement] { all.filter { $0.kind == e.kind && $0.label == e.label && $0.isInAlert == e.isInAlert && $0.isSecret == e.isSecret } }

    /// The same one as it stands on the screen now. Nil when it cannot be told for sure.
    func find(_ e: ScreenElement, on s: ScreenState) -> ScreenElement? {
        let likes = Self.likes(e, s.elements)
        guard likes.count == count, likes.indices.contains(number), Surroundings(of: likes[number], on: s) == self else { return nil }
        // Without a name only its place says that it is the same.
        return e.label.isEmpty && abs(likes[number].frame.x - e.frame.x) + abs(likes[number].frame.y - e.frame.y) > 20 ? nil : likes[number]
    }
}

extension ScreenElement {
    /// What it says, and what stands in it: "Tutar 100" is not "Tutar 10000". How long ago something was goes on by itself.
    public var steadyWords: String { Self.steady([label, value ?? ""].filter { !$0.isEmpty }.joined(separator: " ")) }

    /// Its own words delete, pay, send, or sign in or out.
    public var soundsRisky: Bool { TouchRisk.isDangerous(label, kind) }

    static func steady(_ s: String) -> String {
        let time = "(sn|saniye|dk|dakika|sa|saat|s|secs?|seconds?|m|mins?|minutes?|h|hrs?|hours?)"
        return Text.replace(s, "(?i)\\b\\d+ ?\(time)\\.? ([öo]nce|ago)\\b|\\b(([şs]imdi|az [öo]nce|just now|now)$|(a|an|bir) (few )?\(time) ([öo]nce|ago))\\b", "•")
    }
}

/// What the user wants to see happen on the screen, and how far it is.
struct Wish: Sendable {
    /// Their words. Nil when one touch is all of it.
    var goal: String?
    /// For the model: what was done, and what came of it.
    var story: [String] = []
    /// Besides the touching they said something else, and that comes after it.
    var rest: Interpretation?
    var said = ""
}

/// What `act` is going to do.
struct Movement: Sendable {
    enum First: Sendable {
        case act(ScreenAct)
        /// The user said yes to exactly this.
        case approved(PendingTouch)
        /// The model finds the way.
        case goal
    }
    var first: First
    var wish: Wish
    /// The model has begun already, with the screen of that moment.
    var ahead: Ahead?

    struct Ahead: Sendable { let screen: ScreenState, move: Task<DriverMove, Error> }
}

/// Moves the screen, one checked touch after the other. It knows nothing of the request of the call.
struct Steering: Sendable {
    enum End: Sendable {
        /// It is over, well or not: `text` tells the truth about it.
        case over
        case asks(PendingTouch)
        case which([ScreenElement], isLong: Bool, Wish, on: ScreenState)
        /// Cancelled between two touches.
        case stopped
    }
    struct Result: Sendable {
        var end: End
        var text: String
        var done: [String] = []
        var last: ScreenAct?
        var touches = 0
        var problem: String?
    }

    let hands: any Hands
    let driver: (any ScreenDriver)?
    var limit = 8
    var time: Duration = .seconds(25)
    /// False: the user has said something else meanwhile.
    var isWanted: @Sendable () async -> Bool = { true }

    /// Reading a screen takes milliseconds. Whoever cannot do it now must not hold up the call.
    static func look(_ hands: any Hands) async -> ScreenState? {
        await firstOf(.milliseconds(1500)) { await hands.look() }
    }

    /// The file is ours. One that comes too late is deleted at once.
    private static func photo(_ hands: any Hands) async -> URL? {
        await firstOf(.seconds(2), tooLate: { try? FileManager.default.removeItem(at: $0) }) { await hands.photo() }
    }

    /// A task group would wait for the slower one too.
    private static func firstOf<T: Sendable>(_ time: Duration, tooLate: @escaping @Sendable (T) -> Void = { _ in }, _ work: @escaping @Sendable () async -> T?) async -> T? {
        let once = Once<T>()
        return await withCheckedContinuation { c in
            once.wait(c)
            let w = Task { if let v = await work() { if !once.end(v) { tooLate(v) } } else { once.end(nil) } }
            Task { try? await Task.sleep(for: time); once.end(nil); w.cancel() }
        }
    }
    private final class Once<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: CheckedContinuation<T?, Never>?
        func wait(_ c: CheckedContinuation<T?, Never>) { waiting = c }
        /// False: nobody waits any more.
        @discardableResult
        func end(_ v: T?) -> Bool {
            let c = lock.withLock { defer { waiting = nil }; return waiting }
            c?.resume(returning: v)
            return c != nil
        }
    }

    func run(_ m: Movement) async -> Result {
        let started = ContinuousClock.now
        var wish = m.wish, ahead = m.ahead, first: Movement.First? = m.first
        var r = Result(end: .over, text: "")
        // Where it stood already: the same step on the same screen leads nowhere.
        var tried: Set<Tried> = [], hasFailed = false, failure: String?, photo = false
        // Whoever goes from place to place for one thing is only searching. They watch every step of that.
        var detours = 0, hasUsedTab = false
        let isOneThing = wish.goal.map { !Text.matches(Text.folded($0), "[,;]|\\b(ve|sonra|ardindan|geri|kapat\\w*|and|then|back|close)\\b") } ?? false
        defer { ahead?.move.cancel() }

        guard var screen = await Self.look(hands) else {
            r.text = ScreenSpeech.failed(.broken, .back)
            r.problem = "hands: unreadable"
            return r
        }
        func over(_ text: String) -> Result { var r = r; r.text = text; return r }
        /// It came no further. The truth about a touch without effect says more than that.
        func end(_ text: String) -> Result { over(r.text.isEmpty ? failure ?? text : "\(r.text) \(text)") }
        func missing() -> String { screen.alert == nil ? ScreenSpeech.notFound : tx("I can't see that. There's a question on the screen that comes first.", tr: "Onu göremiyorum, önce ekrandaki soruya cevap vermek gerekiyor.") }
        func isStopped() async -> Bool { if Task.isCancelled { true } else { await !isWanted() } }

        while true {
            if await isStopped() { r.end = .stopped; return r }
            var act: ScreenAct, isLast = true, isDoubtful = false, approved: PendingTouch?
            switch first {
            case .act(let a)?: act = a
            case .approved(let p)?:
                guard p.act.element != nil || p.around == Surroundings(of: nil, on: screen) else { return over(ScreenSpeech.failed(.gone, p.act)) }
                (act, approved, isLast) = (p.act, p, wish.goal == nil)
            case .goal?, nil:
                guard let goal = wish.goal, let driver else { return over(r.text.isEmpty ? ScreenSpeech.notFound : r.text) }
                guard r.touches < limit, ContinuousClock.now - started < time else { return end(tx("I couldn't get any further.", tr: "Gerisini bulamadım.")) }
                let move: DriverMove
                do { move = try await next(goal, wish.story, screen, &ahead, driver, photo: photo) } catch {
                    if Task.isCancelled { r.end = .stopped; return r }
                    r.problem = "driver: \(Problem.category(error))"
                    return end(tx("I can't find my way there right now.", tr: "Şu an yolunu bulamadım."))
                }
                photo = false
                switch move {
                case .done:
                    guard r.text.isEmpty else { return failure.map { over("\(r.text) \($0)") } ?? r }
                    // Whoever wants something pressed is not told that it is pressed already.
                    return end(ScreenWish.wantsPress(goal) ? missing() : tx("It's already like that.", tr: "Zaten öyle."))
                case .impossible: return end(missing())
                case .see:
                    // Once for each screen.
                    guard tried.insert(Tried(act: nil, screen: screen)).inserted else { return end(missing()) }
                    photo = true
                    continue
                case .ask(let all):
                    r.end = .which(all, isLong: false, wish, on: screen)
                    return over(ScreenSpeech.which(all))
                case .act(let a, let last, let doubt): (act, isLast, isDoubtful) = (a, last, doubt)
                }
            }
            let isPlain = if case .act? = first { true } else { false }
            first = nil
            let isApproved = approved != nil

            if isOneThing, !isPlain, !isApproved {
                if act.leaves(hasUsedTab) { detours += 1 }
                if act.element?.kind == .tab { hasUsedTab = true }
                guard detours < 2 else { return end(missing()) }
            }
            // It may have moved since it was read, or be under something that has just come up.
            if let e = act.element {
                var now = if let approved { approved.around.find(e, on: screen) } else { ScreenSpeech.again(e, in: screen) }
                if now == nil, let approved {
                    // Half of a page is missing while it draws itself anew.
                    try? await Task.sleep(for: .milliseconds(150))
                    if let s = await Self.look(hands) { screen = s; now = approved.around.find(e, on: s) }
                    if await isStopped() { r.end = .stopped; return r }
                }
                guard let now else { return over(ScreenSpeech.failed(.gone, act)) }
                guard now.isEnabled else { return over(tx("“\(ScreenSpeech.name(now))” can't be pressed right now.", tr: "“\(ScreenSpeech.name(now))” şu an basılabilir değil.")) }
                // Whoever moves the screen gets the very element that they said yes to, and looks for no other one.
                if !isApproved { act = act.with(now) }
            }
            // Code decides, whoever proposed it.
            if !isApproved, let risk = TouchRisk.of(act, on: screen) ?? (isDoubtful && act.element != nil ? .doubt : nil) {
                // After it the wish goes on, unless this was the end of it.
                if isLast { wish.goal = nil }
                let p = PendingTouch(act, risk, on: screen, wish)
                r.end = .asks(p)
                return over(r.text.isEmpty || r.touches == 0 ? p.question : "\(r.text) \(p.question)")
            }
            guard tried.insert(Tried(act: act, screen: screen)).inserted else { return end(tx("I couldn't get any further.", tr: "Gerisini bulamadım.")) }
            if await isStopped() { r.end = .stopped; return r }

            do {
                let after = try await hands.act(act)
                r.touches += 1
                r.last = act
                r.done.append(ScreenSpeech.line(act, on: screen))
                r.text = ScreenSpeech.told(act, screen, after)
                wish.story.append(ScreenSpeech.line(act, on: screen))
                screen = after
                (hasFailed, failure) = (false, nil)
            } catch {
                // The model may know another way; one touch that did not work is the end.
                let said = ScreenSpeech.failed(error, act)
                if error == .nothingHappened { r.touches += 1; r.done.append(ScreenSpeech.line(act, on: screen)) }
                guard !isPlain, !isApproved, !hasFailed, error == .nothingHappened || error == .gone, wish.goal != nil, let now = await Self.look(hands) else {
                    if error == .broken { r.problem = "hands: broken" }
                    return over(said)
                }
                (hasFailed, failure) = (true, error == .nothingHappened ? said : nil)
                wish.story.append("\(ScreenSpeech.line(act, on: screen)) (\(error == .gone ? "it was gone" : "nothing changed"))")
                screen = now
                continue
            }
            if isLast || wish.goal == nil { return r }
        }
    }

    private struct Tried: Hashable { let act: ScreenAct?, screen: ScreenState }

    private func next(_ goal: String, _ story: [String], _ screen: ScreenState, _ ahead: inout Movement.Ahead?, _ driver: any ScreenDriver, photo: Bool) async throws -> DriverMove {
        if let a = ahead {
            ahead = nil
            // It was asked with all of their words. That nothing can be done, or nothing is left, counts only for the wish itself.
            if a.screen.isLike(screen) {
                let move = try? await withTaskCancellationHandler { try await a.move.value } onCancel: { a.move.cancel() }
                switch move {
                case .act?, .see?, .ask?: return move!
                default: break
                }
            } else { a.move.cancel() }
            try Task.checkCancellation()
        }
        var turn = DriverTurn(goal: goal, done: story, screen: screen)
        if photo || Self.needsEyes(goal) && story.isEmpty { turn.photo = await Self.photo(hands) }
        defer { if let p = turn.photo { try? FileManager.default.removeItem(at: p) } }
        return try await driver.next(turn)
    }

    /// Asked while somebody else still finds out what the words mean. It only thinks.
    static func thinkAhead(_ goal: String, _ screen: ScreenState, _ hands: any Hands, _ driver: any ScreenDriver) -> Movement.Ahead {
        Movement.Ahead(screen: screen, move: Task {
            var turn = DriverTurn(goal: goal, screen: screen)
            if needsEyes(goal) { turn.photo = await photo(hands) }
            defer { if let p = turn.photo { try? FileManager.default.removeItem(at: p) } }
            return try await driver.next(turn)
        })
    }

    /// Colours and shapes stand in no name.
    static func needsEyes(_ goal: String) -> Bool {
        Text.matches(Text.folded(goal), "\\b(mavi|kirmizi|yesil|sari|turuncu|mor|pembe|siyah|beyaz|gri|lacivert|turkuaz|kahverengi|yuvarlak|kare|ok isareti\\w*|resimdeki|sekildeki|blue|red|green|yellow|orange|purple|pink|black|white|gr[ae]y|brown|round|square|arrow)\\b")
    }
}

extension ScreenAct {
    var element: ScreenElement? {
        switch self {
        case .tap(let e), .hold(let e): e
        case .type(_, let e): e
        default: nil
        }
    }

    /// Back out of where it was, or over to another tab.
    fileprivate func leaves(_ hasUsedTab: Bool) -> Bool {
        switch self {
        case .back, .home: true
        case .tap(let e): e.kind == .tab && hasUsedTab || Text.matches(Text.words(e.label).joined(separator: " "), "^(kapat|geri|close|back|xmark|chevron left)$")
        default: false
        }
    }

    fileprivate func with(_ e: ScreenElement) -> ScreenAct {
        switch self {
        case .tap: .tap(e)
        case .hold: .hold(e)
        case .type(let s, _): .type(s, into: e)
        default: self
        }
    }
}

extension ScreenState {
    /// The same things can be pressed. A clock that went on changes nothing.
    func isLike(_ o: ScreenState) -> Bool {
        func names(_ s: ScreenState) -> [String] { s.elements.filter { $0.kind != .text && $0.kind != .image && $0.kind != .other }.map { "\($0.kind.rawValue) \($0.label) \($0.value ?? "") \($0.isEnabled)" } }
        return name == o.name && path == o.path && alert == o.alert && names(self) == names(o)
    }
}

extension PendingTouch {
    /// As strict as `YesNo`: nothing but a yes, in words that may repeat what was asked. The two recognisers must not disagree.
    func answer(_ said: String, also: String?) -> YesNo {
        let first = match(said)
        guard let also else { return first }
        let second = match(also)
        if first == .yes, Lexicon.hasNegation(also) { return .other }
        return first != .other && second != .other && first != second ? .other : first
    }

    private func match(_ said: String) -> YesNo {
        guard !said.contains("?") else { return .other }
        let isEnglish = Lexicon.isEnglish(said)
        if isEnglish, English.restsOnCan(said) { return .other }
        let label = act.element.map { Text.words(ScreenSpeech.name($0)) } ?? []
        var words = Text.words(said)
        if words.count > 8 { return .other }
        // "Evet, bas." and "Bas." say the same as the question.
        let verb = "^(press|tap|click|push|type|touch)$|^(bas|dokun|tikla|yaz)(abilirsin|yabilirsin|iver|sana|sene|in)?$"
        // "Hadi bas ona.", "Evet, onu sil gitsin."
        if !isEnglish { words.removeAll { ["hadi", "haydi", "lutfen", "ona", "onu", "buna", "bunu", "gitsin", "it"].contains($0) } }
        if words == ["yap"] || words == ["eminim"] { return .yes }
        if words.count > 1, words.last == "eminim" { words.removeLast() }
        let count = words.count
        // The recogniser likes to write "Evet, baz." for "Evet, bas."
        if words == ["evet", "baz"] { return .yes }
        words.removeAll { Text.matches($0, verb) }
        let hasVerb = words.count < count
        if isEnglish, hasVerb { words.removeAll { ["it", "that"].contains($0) } }
        if !isEnglish, words.contains(where: { Text.matches($0, "^(bas|dokun|tikla|yaz)m[ae](yin)?$") }) {
            return words.filter { !Text.matches($0, "^(bas|dokun|tikla|yaz)m[ae](yin)?$") }.allSatisfy { ["hayir", "yok", "sakin", "dur", "ona", "lutfen"].contains($0) } ? .no : .other
        }
        if words.isEmpty { return hasVerb ? .yes : .other }
        // The label itself, with a verb or alone, is an order for exactly that.
        if !label.isEmpty, words == label { return Lexicon.hasNegation(said) ? .other : .yes }
        let rest = words.joined(separator: " ")
        return hasVerb && Lexicon.hasNegation(rest) ? (YesNo.match(rest) == .no ? .no : .other) : YesNo.match(rest, about: label.joined(separator: " "))
    }
}
