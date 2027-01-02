import EraCore
import Foundation

/// The card on the lock screen that follows long work. There is one for all chats, and only Apple's pushes begin, change and end it.
struct CardState: Codable, Sendable {
    var tokens = CardTokens()
    /// When it was begun. Nil: there is none.
    var begunAt: Millis?
    var told: WorkCard?
    /// Since when something else is true than what it shows.
    var differsSince: Millis?
    /// Since when nothing is at work any more.
    var quietSince: Millis?
    /// The user has wiped it away, so this work gets no other one.
    var isUnwanted: Bool?
    /// Apple did not take the last one.
    var notBefore: Millis?
}

extension Service {
    /// Shorter work gets none.
    static let cardAfter: Millis = 3 * 60_000
    /// Between two turns there is a moment in which nothing happens.
    static let cardQuiet: Millis = 20_000, cardSettling: Millis = 5_000, cardRenewal: Millis = 45 * 60_000
    /// iOS ends each after 8 hours.
    static let cardLife: Millis = 8 * 3_600_000 - 5 * 60_000
    /// A server that was started in the background runs on for days and is nobody's work.
    static let cardCommandLife: Millis = 3_600_000

    /// Nil: nothing is at work.
    func workCard() -> WorkCard? {
        var all: [WorkCard] = []
        for s in state.sessions where s.info.isEnabled && (s.info.settings?.mutedUntil ?? 0) <= now {
            let id = s.info.id, doing = shown(id)
            let tasks = (doing.tasks ?? []).filter { t in
                switch t.kind {
                case .agent, .workflow: true
                case .watch: false
                case .run, .other: now - (t.since ?? 0) < Self.cardCommandLife
                }
            }
            let isAsking = doing.phase == .waitingForYou || doing.phase == .waitingAtMac
            guard isAsking || doing.phase.isBusy || doing.phase == .background && !tasks.isEmpty else { continue }
            let began = ([workingSince[id] ?? doing.since] + tasks.compactMap(\.since)).min()!
            all.append(WorkCard(at: now, sessionId: id, name: shortName(s.info.name), since: began, isAsking: isAsking, jobs: max(1, tasks.count)))
        }
        guard var first = all.min(by: { ($0.isAsking ? 0 : 1, $0.since, $0.sessionId) < ($1.isAsking ? 0 : 1, $1.since, $1.sessionId) }) else { return nil }
        first.others = all.filter { !$0.isAsking && $0.sessionId != first.sessionId }.count
        return first
    }

    func receive(_ t: CardTokens) {
        var c = state.phone?.card ?? CardState()
        if t.card != c.tokens.card {
            if t.card != nil {
                // Also one that we do not know of, after the Mac was set up anew. It may show what is long over.
                c.begunAt = c.begunAt ?? now
                c.told = nil
            } else if let at = c.begunAt, c.tokens.card != nil || now - at > 60_000 {
                // Else the phone has not seen yet that it began.
                if c.tokens.card != nil { c.isUnwanted = true }
                c.forget()
            }
        } else if t.card == nil, let at = c.begunAt, now - at > 60_000 { c.forget() }
        c.tokens = t
        state.phone?.card = c
        changed()
    }

    func followCard() {
        guard var c = state.phone?.card, pusher != nil else { return }
        defer { state.phone?.card = c }
        guard let w = workCard() else {
            let since = c.quietSince ?? now
            c.quietSince = since
            guard now - since >= Self.cardQuiet else { return }
            c.isUnwanted = nil
            // Without its address it cannot be ended; the phone tells it as soon as it can.
            if let last = c.told ?? c.begunAt.map({ WorkCard(at: now, sessionId: "", name: "", since: $0) }), c.tokens.card != nil { end(&c, last) }
            return
        }
        c.quietSince = nil
        guard let begun = c.begunAt else {
            // Whoever has the app open sees it there.
            guard let token = c.tokens.start, c.isUnwanted != true, !w.isAsking, now - w.since >= Self.cardAfter, now >= c.notBefore ?? 0, !isPhoneOnline, call == nil else { return }
            c.begunAt = now
            c.told = w
            pushCard(.start, w, to: token, isUrgent: true, expiresAt: now + 5 * 60_000)
            return
        }
        // iOS ends it now, and the same work gets no second one in the middle of the night.
        if now - begun >= Self.cardLife { c.isUnwanted = true; return end(&c, w) }
        guard let token = c.tokens.card else { return }
        let isOther = w.differs(from: c.told), isOld = now - (c.told?.at ?? 0) >= Self.cardRenewal
        guard isOther || isOld else { return c.differsSince = nil }
        let since = c.differsSince ?? now, isUrgent = w.isAsking != c.told?.isAsking
        c.differsSince = since
        // iOS counts in seconds and drops what is not newer.
        guard isUrgent || isOld || now - since >= Self.cardSettling, now / 1000 > (c.told?.at ?? 0) / 1000 else { return }
        c.told = w
        c.differsSince = nil
        pushCard(.update, w, to: token, isUrgent: isUrgent, expiresAt: now + WorkCard.life)
    }

    /// The next moment at which `followCard` has something to do.
    func cardWake() -> [Millis] {
        guard let c = state.phone?.card, pusher != nil else { return [] }
        let times = [c.quietSince.map { $0 + Self.cardQuiet }, c.differsSince.map { max($0 + Self.cardSettling, now + 1000) }, c.begunAt == nil ? workCard().map { $0.since + Self.cardAfter } : nil]
        return times.compactMap(\.self).filter { $0 > now }
    }

    private func end(_ c: inout CardState, _ last: WorkCard) {
        if let token = c.tokens.card { pushCard(.end, last, to: token, isUrgent: true, expiresAt: now + Self.cardLife) }
        c.tokens.card = nil
        c.forget()
    }

    private func pushCard(_ event: PushPayload.CardEvent, _ w: WorkCard, to token: String, isUrgent: Bool, expiresAt: Millis) {
        push(.liveactivity, token: token, collapseId: nil, expiresAt: expiresAt, isUrgent: isUrgent) { try PushPayload.card(event, w, channel: $0) }
    }

    /// Nothing of this is worth a word to the user.
    func cardPushed(_ p: Push, _ result: PushResult) {
        guard var c = state.phone?.card else { return }
        defer { state.phone?.card = c }
        let isStart = p.token == c.tokens.start
        switch result {
        case .sent(let env): if env != state.phone?.hello.pushEnvironment { state.phone?.workingEnvironment = env }
        case .tokenGone:
            log.write("the address of the card is no longer valid")
            if isStart { c.tokens.start = nil; c.forget() } else if p.token == c.tokens.card { c.tokens.card = nil; c.isUnwanted = true; c.forget() }
        case .failed(let why), .unreachable(let why):
            log.write("liveactivity push failed: \(why)")
            if isStart { c.forget(); c.notBefore = now + Self.cardAfter } else if p.token == c.tokens.card { c.told = nil; c.differsSince = now }
        }
    }
}

private extension CardState {
    mutating func forget() { begunAt = nil; told = nil; differsSince = nil }
}

extension WorkCard {
    /// The time it was told does not count.
    func differs(from other: WorkCard?) -> Bool {
        guard var other else { return true }
        other.at = at
        return self != other
    }
}
