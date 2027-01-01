import EraCore
import EraVoice
import Foundation

/// The one call that can exist at a time. Lives in memory; a restart ends it.
struct Call {
    enum Phase { case ringing, active }
    let id: String
    let sessionId: String
    /// Empty while the user only talks to the session.
    var requestId: String
    /// The user called on their own: stands in for a request that nobody made.
    var talk: EraRequest?
    /// They still have something to say once the open requests are settled.
    var wantsTalk = false
    var phase = Phase.ringing
    let ringEndsAt: Millis

    var conversation: (any Conversation)?
    /// The action the conversation was opened with.
    var actionHash = ""
    /// Goes up whenever running work (speech, interpretation) must no longer have an effect.
    var generation = 0
    var isBusy = false
    /// The work is an answer of the user, not our own opening.
    var isListening = false

    var turn = 0
    var lastSay: CallSay?
    var saidAt: Millis = 0
    /// Characters of `lastSay` that the phone can have spoken at most, up to where the user cut in.
    var heardChars = 0
    /// How long the phone kept `lastSay` on hold for sounds that were no answer. Nothing was heard of it meanwhile.
    var heldTime: Millis = 0
    /// When the phone, or our own work, counts as gone.
    var deadline: Millis = 0
    /// One of the two devices lost the relay.
    var lostSince: Millis?
    /// Set with the last sentence: the call only waits for it to be spoken.
    var ending: CallEnd.Reason?
    /// What the user has told about the current request. Hanging up does not take it back.
    var told: Outcome?
    /// The same for a request that stays open.
    var aside: String?
    /// The user said that they come back by themselves, and nothing since that needs Claude.
    var putsOff: PutOff?
    /// Requests already talked about in this call.
    var discussed: Set<String> = []

    static let lostLimit: Millis = 30_000
    /// In the middle of a long talk. The phone keeps all of it meanwhile.
    static let longLost: Millis = 180_000
    var lostPatience = Self.lostLimit
    /// Goes up with every part of a long recording that is written down.
    var workDone = 0
    /// Of the last message about the live picture.
    var liveNumber = 0
    /// Why there is no live picture, still to be said.
    var liveNews: String?
    /// They want to see it as soon as the session, which knows that, tells what there is.
    var waitsForLive = false
    var hasPassedLive = false
    /// What the phone was told last about the work of this call, and how often.
    var toldWork: CallWork.State?
    var workNumber = 0
    var isRelayOld = false
    /// What the conversation knows of the live picture.
    var toldView: LiveView?
    /// What they do with it.
    var screen = ScreenTalk()

    func nextWake(_ p: RingPolicy) -> [Millis] {
        phase == .ringing ? [ringEndsAt + p.answerSlack] : [deadline] + (lostSince.map { [$0 + lostPatience] } ?? [])
    }
}

extension Service {
    /// Generous reading time for speech, so the phone is never cut off.
    static func speechTime(_ text: String) -> Millis { Millis(text.count) * 1000 / 7 }
    /// The other way round, and faster than any voice: what cannot have been heard yet after this time.
    static func spokenChars(in time: Millis) -> Int { Int(max(0, time) * 22 / 1000) }
    /// Counted from the last thing that the user said.
    static let replyTime: Millis = 105_000
    static let approvalTime: Millis = 180_000
    static let workTime: Millis = 90_000
    static let goodbyeTime: Millis = 6_000
    static let maxAudio = 4 << 20
    /// Samples of the longest talk that is listened to in one go: a little more than the phone records.
    static let longestTalk = 16_000 * 60 * 31
    /// The looker gives up earlier.
    static let lookTime: Millis = 100_000
    /// Somebody stopped in the middle of a long talk without having finished.
    static let longPause: Millis = 600_000
    /// Nobody waits longer than this without a word.
    static let silentLook: [Double] = [15, 25]

    // MARK: Ringing

    func ring(_ requestId: String) {
        guard call == nil, let i = index(requestId) else { return }
        let r = state.requests[i].request
        let c = Call(id: UUID().uuidString.lowercased(), sessionId: r.sessionId, requestId: requestId, ringEndsAt: now + policy.ringTime)
        call = c
        state.currentCallId = c.id
        state.recentRings = ((state.recentRings ?? []) + [RecentRing(callId: c.id, requestId: requestId, sessionId: r.sessionId, at: now)]).suffix(5)
        // Planned before the phone rings, so a crash neither loses the retry nor rings forever.
        state.requests[i].attempts += 1
        state.requests[i].isAlertQuiet = nil
        state.requests[i].ringAt = policy.afterMissed(attempts: state.requests[i].attempts, now: c.ringEndsAt)
        let ring = CallRing(callId: c.id, requestId: requestId, sessionId: r.sessionId, callerName: session(r.sessionId)?.info.name ?? r.sessionName,
                            hasImages: r.isLive == true || r.attachments.contains { $0.kind == .image }, expiresAt: c.ringEndsAt)
        log.write("call \(c.id) rings for \(requestId), attempt \(state.requests[i].attempts)")
        getReady()
        if let opening = deps.opening(r) { makeAhead(opening) }
        push(ring)
        post(.callRing(ring), ttl: TimeInterval(policy.ringTime) / 1000)
        changed()
    }

    /// `tells`: the phone rang and nobody answered, so its notification says that.
    private func ringMissed(_ c: Call, tells: Bool = false) {
        guard let i = index(c.requestId), state.requests[i].request.status.isOpen else { return }
        state.requests[i].ringAt = policy.afterMissed(attempts: state.requests[i].attempts, now: now)
        if tells { alert(state.requests[i], isMissed: true) }
    }

    // MARK: Messages from the phone

    /// The user calls about an open request, or just to say something. No ring and no push: the phone is connected and waits for the first sentence.
    func phoneCalls(_ r: CallRequest) {
        let request = r.requestId.flatMap(openRequest).flatMap { $0.isPublished && !isHeld($0.request.id) ? $0.request : nil }
        guard let s = session(request?.sessionId ?? r.sessionId), request != nil || s.hasPlugin && s.info.isEnabled else {
            return post(.callEnd(CallEnd(callId: r.callId, reason: .finished)), ttl: 60)
        }
        if let c = call {
            guard c.id != r.callId else { return }
            guard c.phase == .ringing else { return post(.callEnd(CallEnd(callId: r.callId, reason: .busy)), ttl: 60) }
            // Both called at the same moment.
            ringMissed(c)
            finishCall(c.id, reason: .finished, tell: true)
        }
        var c = Call(id: r.callId, sessionId: s.info.id, requestId: request?.id ?? "", phase: .active, ringEndsAt: now)
        c.wantsTalk = r.requestId == nil && s.hasPlugin && s.info.isEnabled
        call = c
        state.currentCallId = r.callId
        if let i = state.sessions.firstIndex(where: { $0.info.id == s.info.id }) { state.sessions[i].mutedUntil = nil; state.sessions[i].putOffUntil = nil }
        // Something that waits comes first; it is short, and the user can speak over it.
        let first = request?.id ?? nextToDiscuss(c)
        log.write("call \(r.callId) comes from the phone for \(first ?? "a talk")")
        getReady()
        if let first { discuss(first, before: "") } else { talk(before: "") }
    }

    /// No request: the user says what they want done.
    private func talk(before: String, heard: String? = nil) {
        guard let c = call, let s = session(c.sessionId) else { return }
        call?.wantsTalk = false
        call?.requestId = ""
        let isAway = !s.info.isOnline
        let state = isAway ? "The agent's session on the Mac is closed right now. It gets everything as soon as it is open again."
            : showing != nil ? "The user sees live what the agent builds. Work for the agent starts at once, also while this call goes on. The agent \(isBusy(s.info.id) ? "is working" : "is idle") right now."
            : isBusy(s.info.id) ? "The agent is working right now and gets the user's words as soon as this turn allows it." : "The agent is idle and starts as soon as the call is over."
        let hello = isAway ? tx("This chat is closed on your Mac right now, but I'll note down what you say and pass it on when it opens. I'm listening.",
                                 tr: "Bu sohbet Mac'inde şu an kapalı ama söylediklerini not edip açılınca iletirim. Seni dinliyorum.")
            : Manner.pickUp
        converse(about: EraRequest(id: "", sessionId: c.sessionId, sessionName: s.info.name, kind: .talk, risk: .low, title: "", summary: state, prompt: hello,
                                   createdAt: now, expiresAt: now + Self.requestLife), before: before, heard: heard)
    }

    func phoneAnswered(_ id: String) {
        guard var c = call, c.id == id else {
            // Too late, or a call from before a restart: the phone must not wait in silence.
            return post(.callEnd(CallEnd(callId: id, reason: .unanswered)), ttl: 600)
        }
        guard c.phase == .ringing else {
            if var s = c.lastSay {
                // The sound was sent once. A phone that lost it reads the text itself.
                s.voice = nil
                post(.callSay(s), ttl: 120)
                if let s = showing, s.isReady { tellLive(.on, s) }
            }
            return
        }
        c.phase = .active
        call = c
        log.write("call \(id) answered")
        getReady()
        discuss(c.requestId, before: "")
    }

    func phoneSpoke(_ u: CallUtterance) {
        guard let c = call, c.id == u.callId else {
            if takeLate(u) { return }
            discard(u.audioBlobId)
            return post(.callEnd(CallEnd(callId: u.callId, reason: .failed)), ttl: 600)
        }
        guard c.phase == .active, !c.isBusy, u.turn == c.turn, let conversation = c.conversation,
              c.lastSay?.expects == .reply || c.lastSay?.expects == .confirmation else {
            log.write("utterance for turn \(u.turn) ignored, now at \(c.turn)")
            return discard(u.audioBlobId)
        }
        // The pieces of the same answer, if there were any, did not all arrive. The first of them came sooner than this, and tells better what had been heard.
        let cutAt = u.heardChars.map { max(0, $0) } ?? recording.flatMap { $0.turn == u.turn ? $0.heardChars : nil }
        let old = recording.flatMap { $0.turn == u.turn && $0.isUnfinished && $0.isLong ? $0 : nil }
        dropRecording()
        answerTimes = TurnTimes(way: .blob, endedAt: now)
        screenGivesWay()
        // The screen has to stand still before anybody thinks about their words.
        let still = c.screen.hasHands ? ears : nil
        let generation = beginWork()
        call?.isListening = true
        let l = link
        let heard = cutAt ?? (u.interrupts == true ? heardChars(c, before: Millis(u.durationMs)) : nil)
        if let heard { call?.heardChars = heard }
        let spoken = heard.flatMap { n in c.lastSay.map { String($0.text.prefix(n)) } }
        Task { await still?.value; await self.listen(to: u.audioBlobId, l, conversation, generation, over: spoken, after: old) }
    }

    func phoneEnded(_ e: CallEnd) {
        guard let c = call, c.id == e.callId else {
            if e.reason == .declined { declinedLate(e.callId) }
            return
        }
        // "Okay, do it" and down goes the phone: what they said last still counts once it is understood.
        let stays = c.phase == .active && stayWithLastWords(c)
        finishCall(c.id, reason: e.reason, tell: false)
        if !stays { settle(c, reason: e.reason) }
    }

    private func settle(_ c: Call, reason: CallEnd.Reason) {
        if settleTold(c) { return changed() }
        guard let i = index(c.requestId), state.requests[i].request.status.isOpen, c.ending == nil else { return changed() }
        let sid = state.requests[i].request.sessionId
        switch (c.phase, reason) {
        case (.ringing, .declined):
            declined(session: sid, request: c.requestId)
        case (.ringing, _):
            ringMissed(c, tells: true)
        case (.active, .failed):
            ringMissed(c)
        // The question stands in the chat, unanswered; that says it all.
        case (.active, _): break
        }
        changed()
    }

    /// The user said something that is still being understood: its result counts, although the call is over or goes on without it.
    private func stayWithLastWords(_ c: Call) -> Bool {
        guard c.isBusy, c.isListening, c.ending == nil else { return false }
        leaving[c.generation] = c
        // Whoever ends the call must not close the conversation in the middle of its work.
        call?.conversation = nil
        let generation = c.generation
        Task {
            // As long as it gets on, a long recording has its time.
            var seen = -1
            while let done = self.leaving[generation]?.workDone, done != seen {
                seen = done
                try? await Task.sleep(for: .milliseconds(Self.workTime))
            }
            guard let c = self.leaving.removeValue(forKey: generation) else { return }
            if self.subject(c) == nil, let words = c.aside { self.passAside(words, session: c.sessionId) } else { self.settle(c, reason: .hungUp) }
            await c.conversation?.close()
        }
        return true
    }

    /// The last words of a call that is over have been understood.
    private func takeLast(_ step: Step, _ old: Call) {
        var c = old
        Task { await old.conversation?.close() }
        if let p = step.problem { log.write("conversation problem: \(p)") }
        if let t = step.trace { log.write("last words understood: \(t)") }
        if !step.resumes, !step.keepsTold, step.commit == nil { c.told = step.unheard ?? step.toldSoFar; c.aside = step.unheardAside ?? step.asideSoFar }
        let r = subject(c)
        if let h = step.heard, !h.isEmpty { spokenMessage(h, session: c.sessionId, request: r?.id) }
        c.putsOff = Self.putsOff(after: step, c.putsOff)
        defer { if let kind = c.putsOff { putOff(c.sessionId, kind) } }
        tellDone(step.done, session: c.sessionId)
        if let r, let outcome = step.commit, refusal(outcome, r, c, step) == nil { return carryOut(outcome, r, aside: step.aside, putsOff: c.putsOff) }
        if let order = step.order {
            // They hung up right after it. Nobody looks any more, so it is work like any other.
            if let r, r.kind != .talk {
                let isAnswer = r.kind != .permission && r.kind != .plan
                if isAnswer { return carryOut(Outcome(verdict: .instruct, text: order + (r.risk > .low ? " " + ApprovalNote.text : ""), spoken: true), r, aside: c.aside, putsOff: c.putsOff) }
                keep(order, for: r.id)
            } else { passAside(order, session: c.sessionId, isTalk: true) }
        }
        if r == nil {
            // Settled in the meantime. A yes or no to it comes too late, everything else they said still counts.
            if let words = (step.commit?.verdict == .instruct ? step.commit?.text : step.aside) ?? c.aside { passAside(words, session: c.sessionId) }
        }
        settle(c, reason: .hungUp)
    }

    /// Hanging up, or a lost connection, does not take back what the user has told. When only a decision can close the request it stays open,
    /// and their words wait for that decision.
    @discardableResult
    func settleTold(_ c: Call) -> Bool {
        guard c.phase == .active, c.ending == nil else { return false }
        if c.talk != nil {
            guard let words = c.told?.text else { return false }
            if c.putsOff == nil { isBack(c.sessionId) }
            passAside(words, session: c.sessionId, isTalk: true)
            return true
        }
        guard let i = index(c.requestId), state.requests[i].request.status.isOpen else { return false }
        guard let told = c.told, c.lastSay?.expects != .screenApproval else {
            keep(c.aside, for: c.requestId)
            return false
        }
        if c.putsOff == nil { isBack(c.sessionId) }
        return close(c.requestId, as: .decided, outcome: told, spoken: true)
    }

    /// Words besides the decision. They go to the session once the request is closed.
    func keep(_ words: String?, for requestId: String) {
        guard let words, let i = index(requestId) else { return }
        state.requests[i].told = [state.requests[i].told, words].compactMap { $0 }.joined(separator: " ")
    }

    /// What the call is about: an open request, or nothing but the user's own words.
    func subject(_ c: Call) -> EraRequest? { c.talk ?? openRequest(c.requestId)?.request }

    func carryOut(_ outcome: Outcome, _ r: EraRequest, aside: String?, putsOff: PutOff?) {
        var outcome = outcome
        outcome.spoken = true
        if putsOff == nil { isBack(r.sessionId) }
        guard r.kind != .talk else { return passAside(outcome.text ?? "", session: r.sessionId, isTalk: true) }
        keep(aside, for: r.id)
        close(r.id, as: .decided, outcome: outcome, spoken: true)
    }

    /// "I'll check and let you know": what waits for them at the end of a turn stays in the chat. Not for ever, should they forget it.
    func putOff(_ session: String, _ kind: PutOff) {
        guard let s = state.sessions.firstIndex(where: { $0.info.id == session }) else { return }
        state.sessions[s].putOffUntil = now + (kind == .promise ? 6 * 3_600_000 : policy.declineMute)
        for i in state.requests.indices where state.requests[i].request.sessionId == session && state.requests[i].request.kind == .stopped && state.requests[i].request.status.isOpen && state.requests[i].ringAt != nil {
            state.requests[i].ringAt = nil
            state.requests[i].isPutOff = true
        }
        log.write("the user comes back by themselves (\(kind))")
    }

    /// They have given Claude something to do, or decided.
    func isBack(_ session: String) {
        if let s = state.sessions.firstIndex(where: { $0.info.id == session }) { state.sessions[s].putOffUntil = nil }
    }

    private static func putsOff(after step: Step, _ before: PutOff?) -> PutOff? {
        if let now = step.putsOff { return now }
        return step.commit.map { $0.verdict != .deny } ?? false || step.toldSoFar != nil || step.asideSoFar != nil ? nil : before
    }

    private func declined(session: String, request: String) {
        if let s = state.sessions.firstIndex(where: { $0.info.id == session }) { state.sessions[s].mutedUntil = now + policy.declineMute }
        systemMessage(tx("You declined the call. No calls for 30 minutes.", tr: "Aramayı reddettin. 30 dakika aranmayacaksın."), session: session, request: request)
    }

    /// With a bad connection the "no" arrives after the ring was given up, often only when the next ring wakes the app.
    private func declinedLate(_ callId: String) {
        guard let r = state.recentRings?.first(where: { $0.callId == callId }), now - r.at <= policy.declineMute, openRequest(r.requestId) != nil else { return }
        state.recentRings?.removeAll { $0.callId == callId }
        declined(session: r.sessionId, request: r.requestId)
        if let c = call, c.phase == .ringing, index(c.requestId).map({ state.requests[$0].request.sessionId }) == r.sessionId {
            finishCall(c.id, reason: .declined, tell: true)
        }
        changed()
    }

    func callLost() {
        guard let c = call, c.phase == .active, c.lostSince == nil else { return }
        call?.lostSince = now
    }
    func callFound() { call?.lostSince = nil }

    // MARK: Conversation

    func beginWork() -> Int {
        call?.isBusy = true
        call?.isListening = false
        generations += 1
        call?.generation = generations
        stopActing()
        dropLater()
        call?.isBusy = true
        call?.deadline = now + Self.workTime
        reschedule()
        return call?.generation ?? 0
    }

    /// Opens the conversation about a request. `before` is spoken in front of it.
    private func discuss(_ requestId: String, before: String, heard: String? = nil) {
        guard let r = openRequest(requestId)?.request else { return moveOn(saying: before, heard: heard, reason: .finished) }
        beginAbout(r)
        converse(about: r, before: before, heard: heard)
    }

    func beginAbout(_ r: EraRequest) {
        call?.requestId = r.id
        call?.discussed.insert(r.id)
        // Stays planned until the call ends properly, so that a dropped call or a restart rings again.
        if let i = index(r.id) {
            state.requests[i].attempts = max(state.requests[i].attempts, 1)
            state.requests[i].ringAt = policy.afterMissed(attempts: state.requests[i].attempts, now: now)
        }
        if r.isLive == true { wantLive(true, isAboutIt: true) }
    }

    /// The end of the chat, which the conversation should know.
    func history(for r: EraRequest) -> [ChatMessage] { Array(state.messages.map(\.message).filter { $0.sessionId == r.sessionId }.suffix(r.kind == .talk ? 60 : 40)) }

    private func converse(about r: EraRequest, before: String, heard: String?) {
        call?.talk = r.kind == .talk ? r : nil
        call?.actionHash = r.actionHash
        call?.told = nil
        call?.aside = nil
        let old = call?.conversation, isQuiet = call?.screen.opensQuietly == true && r.kind == .talk && !before.isEmpty
        call?.conversation = nil
        call?.screen.opensQuietly = false
        call?.screen.owesTalk = false
        dropPrepared()
        let generation = beginWork()
        changed()
        let history = history(for: r)
        let voice = config.voice(home: home), make = deps.makeConversation, place = lookPlace(r.sessionId)
        Task {
            await old?.close()
            let conversation = await make(r, history, voice, place)
            guard self.adopt(conversation, generation) else { return await conversation.close() }
            self.tellView()
            self.tellHands()
            await self.telling?.value
            var step = await conversation.open(greets: before.isEmpty)
            // They look at the screen and go on by themselves.
            if isQuiet { step.text = "" }
            let isShownOnly = step.heard == nil && heard != nil
            if isShownOnly { step.heard = heard }
            self.take(step, generation, before: before, isHeardKnown: isShownOnly)
        }
    }

    private func adopt(_ c: any Conversation, _ generation: Int) -> Bool {
        guard call?.generation == generation else { return false }
        call?.conversation = c
        call?.screen.hasHands = false
        return true
    }

    /// `old`: a long talk that broke off and goes on with this recording.
    private func listen(to blob: String, _ l: (any PhoneLink)?, _ conversation: any Conversation, _ generation: Int, over spoken: String?, after old: Recording?) async {
        let about = (leaving[generation] ?? call).flatMap { subject($0) }
        let sound = await sound(of: blob, l) { await self.isWanted(generation) }
        guard isWanted(generation) else { return }
        guard let sound else {
            // Most of it is here.
            if let old, old.parts.end > 0 { return await understand(old.samples, old.parts, conversation, generation, over: spoken, isGuessed: false) }
            return take(Self.deaf(tx("I didn't hear anything from you.", tr: "Sesin bana ulaşmadı."), about), generation)
        }
        await understand(Array(old?.samples.prefix(old?.before ?? 0) ?? []) + sound, old?.parts.copy(upTo: old?.before ?? 0) ?? Parts(), conversation, generation, over: spoken, isGuessed: false)
    }

    /// A recording that the phone sent as a whole.
    func sound(of blob: String, _ l: (any PhoneLink)?, while isWanted: @escaping @Sendable () async -> Bool) async -> [Int16]? {
        var audio: Data?
        for attempt in 0..<3 {
            guard audio == nil, await isWanted() else { break }
            if attempt > 0 { try? await Task.sleep(for: .seconds(1)) }
            do { audio = try await l?.download(blob) }
            catch RelayError.http(404) { break }
            catch {}
        }
        try? await l?.deleteBlob(blob)
        guard let data = audio else { return nil }
        if VoiceCodec.isPacked(data), let samples = await offPool({ VoiceCodec.unpacked(data, longest: Self.longestTalk) }) { return samples }
        guard data.count <= Self.maxAudio, let samples = Wave.samples(of: data) else {
            log.write("recording could not be read")
            return nil
        }
        return samples
    }

    /// Without buttons on the screen the user gets another try.
    static func deaf(_ why: String, _ r: EraRequest?) -> Step {
        var step = r?.kind.isChat == true ? Step(text: "\(why) " + tx("Could you say that again?", tr: "Tekrar söyler misin?"), expects: .reply) : Step(text: "\(why) \(elsewhere(r))", expects: .screenApproval)
        // Nothing was understood, so nothing that was told before is lost.
        step.keepsTold = true
        return step
    }

    /// Where the answer can be given when the voice cannot take it.
    private static func elsewhere(_ r: EraRequest?) -> String { r?.hasButtons == true ? tx("You can answer on the screen.", tr: "Lütfen ekrandan cevapla.") : tx("You can write your answer in the chat.", tr: "Cevabını sohbete yazabilirsin.") }

    /// The result still matters, although the user may have hung up.
    func isWanted(_ generation: Int) -> Bool { call?.generation == generation || leaving[generation] != nil }

    private func discard(_ blob: String) {
        let l = link
        Task { try? await l?.deleteBlob(blob) }
    }

    /// Acts on what the conversation wants, unless the call moved on in the meantime.
    /// `isHeardKnown`: the transcript is already in the chat and only goes to the call screen.
    func take(_ step: Step, _ generation: Int, before: String = "", isHeardKnown: Bool = false) {
        if let old = leaving.removeValue(forKey: generation) { return takeLast(step, old) }
        guard let c = call, c.generation == generation else { return }
        call?.isBusy = false
        answerTimes?.listenMs = step.listenMs; answerTimes?.thinkMs = step.thinkMs
        if let p = step.problem {
            log.write("conversation problem: \(p)")
            voiceProblem = p
        } else if step.heard != nil { voiceProblem = nil }
        if let t = step.trace { log.write("call understood: \(t) (\(index(c.requestId).map { state.requests[$0].request }.map { "\($0.kind.rawValue), \($0.risk.rawValue)" } ?? "gone"))") }
        if !step.resumes, !step.keepsTold { call?.told = step.toldSoFar; call?.aside = step.asideSoFar }
        call?.screen.isCut = false
        if step.resumes, let last = c.lastSay {
            return c.screen.isCut ? say(Self.stoppedHalfway, expects: .reply) : say(last.text, expects: last.expects, resumes: true)
        }
        tellDone(step.done, session: c.sessionId)
        if let on = step.live { wantLive(on) }
        guard let r = subject(c) else {
            // It was settled while they talked, and nobody interrupted them. A yes or no to it comes too late, everything else they said still counts.
            if let h = step.heard, !h.isEmpty { spokenMessage(h, session: c.sessionId, request: nil) }
            // Its answer has just left, and they go on with the screen before the talk about anything has begun.
            if c.screen.owesTalk {
                if step.acts { return move(saying: step.text, heard: step.heard, order: step.order) }
                if step.commit == nil, step.order == nil {
                    if step.expects == .confirmation { return say(step.text, expects: .confirmation, heard: step.heard) }
                    return moveOn(saying: step.text, heard: step.heard, reason: .finished)
                }
            }
            let isDecision = step.commit?.verdict == .allow || step.commit?.verdict == .answer
            let words = (isDecision ? nil : step.commit?.text) ?? step.order ?? step.aside ?? step.asideSoFar
            if let words { passAside(words, session: c.sessionId) }
            return moveOn(saying: before + (words == nil ? tx(" That question is closed now.", tr: " Bu soru kapandı.") : tx(" That question closed in the meantime, but I passed on what you said.", tr: " Bu soru bu arada kapandı, söylediklerini yine de ilettim.")), reason: .finished)
        }
        if let h = step.heard, !h.isEmpty, !isHeardKnown { spokenMessage(h, session: r.sessionId, request: r.kind == .talk ? nil : r.id) }

        let putsOff = Self.putsOff(after: step, c.putsOff)
        call?.putsOff = putsOff
        if let outcome = step.commit {
            if step.goesOn, r.kind != .talk, let s = session(r.sessionId), s.hasPlugin, s.info.isEnabled { call?.wantsTalk = true }
            if let refusal = refusal(outcome, r, c, step) {
                log.write("spoken decision for \(r.id) refused")
                // A stopped session has no buttons.
                if r.kind == .stopped { return moveOn(saying: "\(refusal) " + tx("You can write in the chat.", tr: "Sohbete yazabilirsin."), heard: step.heard, reason: .finished, isLast: true) }
                return say("\(refusal) \(Self.elsewhere(r))", expects: .screenApproval, heard: step.heard)
            }
            let isLast = step.endsCall && !c.wantsTalk
            // Their own words leave after the next request has come up, so that they wait while the call is about it.
            if r.kind == .talk {
                moveOn(saying: step.text, heard: step.heard, reason: .finished, isLast: isLast)
                return carryOut(outcome, r, aside: nil, putsOff: putsOff)
            }
            carryOut(outcome, r, aside: step.aside, putsOff: putsOff)
            // The answer to a question that came up while they look: they want to hear how it goes on.
            if c.screen.hasOrdered, outcome.verdict != .deny { ordered(r.id, isRead: true) }
            call?.aside = nil
            return moveOn(saying: step.text, heard: step.heard, reason: .finished, isLast: isLast)
        }
        var text = before.isEmpty ? step.text : before + " " + step.text
        if step.acts { return move(saying: text, heard: step.heard, order: step.order) }
        if let order = step.order {
            if give(order, r, saying: text, heard: step.heard, isAwaited: true, isLast: step.endsCall) { return }
            text = Self.promise(text, r)
        }
        if step.looks { return lookUp(saying: text, heard: step.heard, generation) }
        if step.expects == .nothing {
            // No decision was made; the request stays open in the chat, and what was told beside it waits there too.
            if r.kind == .talk { if let words = step.asideSoFar { passAside(words, session: r.sessionId, isTalk: true) } } else { keep(step.asideSoFar, for: r.id) }
            call?.aside = nil
            // Who called to say something of their own only puts off this request with an "I'll look later".
            if step.endsCall, c.wantsTalk {
                stopRinging(r.id)
                return talk(before: text, heard: step.heard)
            }
            return moveOn(saying: text, heard: step.heard, reason: .finished, isLast: step.endsCall)
        }
        say(text, expects: step.expects, heard: step.heard, showImage: step.showImage)
    }

    /// The last check before a spoken decision counts, independent of how the conversation understood it.
    private func refusal(_ o: Outcome, _ r: EraRequest, _ c: Call, _ step: Step) -> String? {
        guard r.kind != .talk else { return nil }
        guard r.actionHash == c.actionHash, r.computeActionHash() == c.actionHash else { return tx("The question changed in the meantime.", tr: "Soru bu arada değişti.") }
        guard o.verdict == .allow || o.verdict == .answer else { return nil }
        // Choosing "Cancel" starts nothing, so it needs no read-back. What cannot be taken back was read out, and this is the yes to it,
        // or the question itself said it and was heard to its end. Below that a clear yes to the question is enough.
        // A yes to a touch on the screen is no yes to the session.
        let isAboutScreen = c.screen.touchQuestion == c.turn
        let isRead = c.lastSay?.expects == .confirmation && !isAboutScreen || r.risk < .high && !isAboutScreen || step.answersHeard || Self.isRefusal(o.choiceLabel)
        return isRead ? nil : tx("I wasn't sure what you were saying yes to.", tr: "Neyi onayladığından emin olamadım.")
    }

    /// The whole label has to be a "no": "No, send it without a backup" starts something.
    static func isRefusal(_ label: String?) -> Bool { YesNo.match(label ?? "") == .no }

    func say(_ text: String, expects: CallSay.Expects, heard: String? = nil, showImage: Int? = nil, resumes: Bool? = nil, goesOn: Bool? = nil) {
        // The text before is short, and the phone says all of it before this one.
        let bridge = call?.lastSay?.goesOn == true ? speech : nil
        saveUnfinished()
        guard var c = call else { return }
        var text = text
        if let news = c.liveNews, resumes != true, goesOn != true {
            // It comes first, or the question at the end would stand in the middle.
            if expects != .nothing { text = "\(news) \(text)" }
            c.liveNews = nil
        }
        c.turn += 1
        c.isBusy = false
        let s = CallSay(callId: c.id, requestId: c.requestId, turn: c.turn, text: text.trimmingCharacters(in: .whitespaces), expects: expects, heard: heard, showImage: showImage, resumes: resumes, voice: resumes == true ? nil : macVoice,
                        listensLive: goesOn != true && (expects == .reply || expects == .confirmation) ? true : nil, goesOn: goesOn)
        c.lastSay = s
        c.saidAt = now
        c.heldTime = 0
        if resumes != true { c.heardChars = 0 }
        c.lostPatience = Call.lostLimit
        c.deadline = now + Self.speechTime(s.text) + (expects == .nothing ? Self.goodbyeTime : patience(expects))
        dropRecording()
        call = c
        post(.callSay(s), ttl: 120)
        offerLive()
        noteAnswer(s)
        if let voice = s.voice { speak(s, voice, after: bridge) }
        prepareReplies(s)
        changed()
    }

    /// The call goes on while somebody looks: nobody listens meanwhile, and the answer follows by itself.
    private func lookUp(saying text: String, heard: String?, _ generation: Int) {
        guard let conversation = call?.conversation else { return }
        bridge(text, heard: heard)
        Task { self.take(await conversation.look(), generation) }
        Task {
            for (i, wait) in Self.silentLook.enumerated() {
                try? await Task.sleep(for: .seconds(wait))
                guard self.call?.generation == generation, self.call?.isBusy == true else { return }
                self.bridge(i == 0 ? tx("Still looking.", tr: "Hâlâ bakıyorum.") : tx("It's taking a while, I'm still looking.", tr: "Biraz uzun sürdü, bakmaya devam ediyorum."))
            }
        }
    }

    private func bridge(_ text: String, heard: String? = nil) {
        say(text, expects: .reply, heard: heard, goesOn: true)
        call?.isBusy = true
        // What they asked is noted. When they hang up now, that goes to the session.
        call?.isListening = false
        call?.deadline = now + Self.lookTime
        reschedule()
    }

    /// The voice of the Mac that the user chose, as long as it is here.
    var macVoice: String? { state.phone?.hello.voice.flatMap { v in speaker?.voices.contains { $0.id == v } == true ? v : nil } }

    /// Sends the sound while it is still being made.
    private func speak(_ s: CallSay, _ voice: String, after bridge: Task<Void, Never>?) {
        if bridge == nil { speech?.cancel() }
        guard let speaker else { return }
        let l = log
        speech = Task {
            await bridge?.value
            do {
                for try await piece in speaker.speak(s.text, voice: voice) {
                    guard !Task.isCancelled else { return }
                    noteSound(s.turn)
                    post(.callSpeech(CallSpeech(callId: s.callId, turn: s.turn, audio: piece.audio, textEnd: piece.textEnd)), ttl: 120)
                }
                guard !Task.isCancelled else { return }
                post(.callSpeech(CallSpeech(callId: s.callId, turn: s.turn, audio: Data(), isLast: true)), ttl: 120)
            } catch {
                guard !Task.isCancelled else { return }
                l.write("the voice failed: \(error)")
                post(.callSpeech(CallSpeech(callId: s.callId, turn: s.turn, audio: Data(), isLast: true, isBroken: true)), ttl: 120)
            }
        }
    }

    /// This request is done with: go to the session's next one, or say goodbye. Other sessions call by themselves.
    func moveOn(saying text: String, heard: String? = nil, reason: CallEnd.Reason, isLast: Bool = false) {
        saveUnfinished()
        stopActing()
        dropLater()
        guard let c = call else { return }
        generations += 1
        call?.generation = generations
        call?.told = nil
        call?.aside = nil
        stopRinging(c.requestId)
        if !isLast, let next = nextToDiscuss(c) {
            return discuss(next, before: "\(text) " + tx("There's one more thing.", tr: "Bir konu daha var."), heard: heard)
        }
        if !isLast, c.wantsTalk { return talk(before: text, heard: heard) }
        let old = c.conversation
        call?.conversation = nil
        Task { await old?.close() }
        call?.ending = reason
        say(text + Manner.farewell, expects: .nothing, heard: heard)
    }

    func nextToDiscuss(_ c: Call) -> String? {
        let sessionId = c.sessionId
        let waiting = state.requests.filter { s in
            let r = s.request
            guard r.sessionId == sessionId, r.status.isOpen, s.isPublished, r.expiresAt > now, !c.discussed.contains(r.id), r.id != c.requestId, !isGone(s), !isHeld(r.id),
                  (session(r.sessionId)?.mutedUntil ?? 0) <= now else { return false }
            // Stopped sessions that ask nothing never had a ring; the rest may be past their retries and still count.
            // The grace for an answer on the Mac does not apply: the user is on the phone right now.
            return !(r.kind == .stopped && s.ringAt == nil && s.attempts == 0 && s.isPutOff != true)
        }
        return waiting.map { RingPolicy.Candidate(id: $0.request.id, risk: $0.request.risk, createdAt: $0.request.createdAt, ringAt: 0) }
            .min(by: RingPolicy.isBefore)?.id
    }

    /// In the middle of a long talk.
    func isTalkingOn(_ c: Call) -> Bool {
        guard let r = recording else { return false }
        return r.turn == c.turn && r.isLong && r.isUnfinished && r.phase != .dropped
    }
    /// Settled by a tap on the phone, which stops the recording.
    static func isByHand(_ r: StoredRequest) -> Bool { r.request.status == .decided }

    /// A tap, an answer on the Mac, an expiry or a withdrawal hit the request the call is about.
    func requestClosedDuringCall(_ r: StoredRequest) {
        guard let c = call, c.requestId == r.request.id, c.ending == nil else { return }
        let onMac = r.request.status == .resolvedLocally && r.request.outcome == nil
        guard c.phase == .active else {
            return finishCall(c.id, reason: onMac ? .answeredOnMac : .finished, tell: true)
        }
        let text = switch (r.request.status, r.outcome?.verdict) {
        case (.resolvedLocally, _) where r.request.outcome != nil: tx("I passed on what you wrote.", tr: "Yazdığını ilettim.")
        case (.resolvedLocally, _): tx("You already answered that on your Mac.", tr: "Bunu Mac'inde cevaplamışsın.")
        case (.expired, _): tx("That question is closed now.", tr: "Bu soru kapandı.")
        case (.cancelled, _): tx("I don't need an answer to that any more.", tr: "Bu soruya artık gerek kalmadı.")
        case (_, .allow?): tx("Got your approval, I'm going ahead.", tr: "Onayını aldım, devam ediyorum.")
        case (_, .deny?): tx("Okay, I won't do that.", tr: "Tamam, bunu yapmıyorum.")
        case (_, .instruct?): tx("Got your note, I'll go on from there.", tr: "Notunu aldım, ona göre devam ediyorum.")
        default: tx("Got your answer, I'll keep going.", tr: "Cevabını aldım, devam ediyorum.")
        }
        // Nobody is interrupted. They hear of it when they have finished.
        if isTalkingOn(c), !Self.isByHand(r) { return }
        _ = stayWithLastWords(c)
        moveOn(saying: text, reason: onMac ? .answeredOnMac : .finished)
    }

    /// Hands words to the session as a message of their own.
    func passAside(_ text: String, session: String, isTalk: Bool = false) {
        guard !text.isEmpty else { return }
        state.inbox.append(InboxItem(messageId: UUID().uuidString.lowercased(), sessionId: session, receivedAt: now, text: Self.asideMark + text, heldUntil: isTalk ? nil : now + Self.asidePause))
        feedInbox(session)
        changed()
    }
    /// The decision has to arrive first.
    static let asidePause: Millis = 3_000
    /// The plugin looks for exactly this.
    static var asideMark: String { tx("[Said on the phone] ", tr: "[Telefonda söyledi] ") }

    /// Nobody will read these words any more. The user has to know, they believe it is being worked on.
    func couldNotPass(_ text: String, session: String) {
        let mark = inEveryLanguage(Self.asideMark).first(where: text.hasPrefix) ?? "", words = RequestTexts.withoutNotes(String(text.dropFirst(mark.count)))
        systemMessage(tx("I couldn't pass on what you said on the phone: “\(words)”", tr: "Telefonda söylediğin şunu iletemedim: “\(words)”"), session: session)
    }

    // MARK: End

    private func stopRinging(_ requestId: String) {
        if let i = index(requestId) { state.requests[i].ringAt = nil }
    }

    func finishCall(_ id: String, reason: CallEnd.Reason, tell: Bool) {
        guard let c = call, c.id == id else { return }
        saveUnfinished(mayFollow: true)
        stopActing()
        dropPrepared()
        call = nil
        // The phone lets go of the picture with the call.
        stopShowing(tell: false)
        speech?.cancel(); speech = nil
        recording = nil
        followLanguage()
        writeTimesSoon(c.id)
        // It was talked about; from here on it waits in the chat.
        if c.phase == .active, reason != .failed { stopRinging(c.requestId) }
        if let kind = c.putsOff { putOff(c.sessionId, kind) }
        state.currentCallId = nil
        lastCallEndedAt = now
        log.write("call \(id) ended: \(reason.rawValue)")
        if tell { post(.callEnd(CallEnd(callId: id, reason: reason)), ttl: 3_600) }
        Task {
            if c.screen.hasHands { await c.conversation?.gets(nil) }
            await c.conversation?.close()
        }
        // Words may have waited for the end of the call.
        feedInbox(c.sessionId)
        changed()
    }

    func checkCall(_ t: Millis) {
        guard let c = call else { return }
        if c.phase == .ringing {
            guard t >= c.ringEndsAt + policy.answerSlack else { return }
            ringMissed(c, tells: true)
            return finishCall(c.id, reason: .unanswered, tell: true)
        }
        if let since = c.lostSince, t - since >= c.lostPatience {
            if stayWithLastWords(c) { return finishCall(c.id, reason: .failed, tell: true) }
            if !settleTold(c), c.ending == nil { ringMissed(c) }
            return finishCall(c.id, reason: .failed, tell: true)
        }
        checkRecording(t)
        // Not into an answer that is still on its way, also when a piece of it is missing and the phone will send the whole.
        if checkScreen(t) { return }
        if let at = liveNewsTime(c), t >= at, !isAnswering(c), let news = c.liveNews, let last = c.lastSay {
            call?.liveNews = nil
            return say(news, expects: last.expects)
        }
        guard t >= c.deadline else { return }
        if let reason = c.ending { return finishCall(c.id, reason: reason, tell: true) }
        if c.isBusy {
            // Speech recognition or the interpreter hangs. Its late result is ignored.
            log.write("conversation took too long")
            generations += 1
            call?.generation = generations
            guard let r = subject(c), !r.kind.isChat else {
                // What was understood before still counts.
                settleTold(c)
                return moveOn(saying: tx("I can't handle your answer right now. You can write in the chat.", tr: "Cevabını şu an işleyemiyorum. Sohbete yazabilirsin."), reason: .finished, isLast: true)
            }
            return say(tx("I can't handle your answer right now.", tr: "Cevabını şu an işleyemiyorum.") + " " + Self.elsewhere(r), expects: .screenApproval)
        }
        if settleTold(c) { return finishCall(c.id, reason: .finished, tell: true) }
        // The phone is there, but the user says nothing, for example because they are muted. The question waits in the chat.
        if c.lostSince == nil || c.lastSay?.expects == .screenApproval { return finishCall(c.id, reason: .finished, tell: true) }
        ringMissed(c)
        finishCall(c.id, reason: .failed, tell: true)
    }
}
