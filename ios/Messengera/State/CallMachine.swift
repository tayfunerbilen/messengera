import CryptoKit
import EraCore
import Foundation

/// The rules of a call, without CallKit, audio or network: events go in, effects come out.
struct CallMachine: Equatable, Sendable {
    enum Phase: String, Equatable, Sendable {
        case ringing
        /// Answered; waiting for audio and for the first sentence.
        case connecting
        case speaking
        case listening
        /// The answer is on its way or being understood.
        case waiting
        /// Only the screen can answer now.
        case screen
    }

    /// Who wrote the text being spoken, and what follows it.
    enum Speech: Equatable, Sendable {
        case say
        case local(then: After)
        enum After: Equatable, Sendable { case listen, stay, hangUp }
    }

    enum Timer: Hashable, Sendable { case ring, audio, firstSay, thinking, reply, giveUp, farewell, hopeless, live }

    struct Active: Equatable, Sendable {
        var ring: CallRing
        var uuid: UUID
        var phase: Phase = .ringing
        /// The user called.
        var isOutgoing = false
        /// The user has something to say, besides the question that may be open.
        fileprivate(set) var talks = false
        var startedAt: Millis = 0
        /// When CallKit accepted the call, so when the phone began to ring.
        fileprivate(set) var reportedAt: Millis?
        var answeredAt: Millis?
        /// Since when the Mac is talking to us; the time on the screen counts from here.
        var connectedAt: Millis?
        var isAudioActive = false
        var isInterrupted = false
        var isMuted = false
        /// The Mac did not answer in time, or the connection is gone.
        var isMacSilent = false
        /// The Mac was within reach since the user called, so it is being rung.
        fileprivate(set) var isMacReached = false
        /// Sentence of the Mac that is on screen.
        var say: CallSay?
        var heard: String?
        var imageNumber: Int?
        /// Something the user should read, written by the phone.
        var notice: String?
        /// What the Mac said last about its live picture.
        var live: CallLive?
        /// The user has pressed the button, or it rang with a picture, and the Mac has not said anything about it since.
        var liveWish: Bool?
        /// What became of the work that the user gave in this call.
        fileprivate(set) var work: CallWork?
        /// The user called to see something.
        fileprivate(set) var isVideo = false
        /// There was a live picture at some time.
        fileprivate(set) var wasLive = false

        fileprivate(set) var speech: Speech?
        fileprivate(set) var speechId = 0
        fileprivate(set) var speechText = ""
        fileprivate var pendingSay: CallSay?
        fileprivate(set) var lastTurn = 0
        fileprivate var silences = 0
        /// The user has begun to answer, so a lost recording must be mentioned.
        fileprivate var hasSpoken = false
        /// When this answer began, and when it was muted.
        fileprivate var spokenSince: Millis = 0, mutedAt: Millis = 0
        /// A quiet sound tells that the answer is being understood.
        var isThinking = false
        fileprivate var endsAfterSpeech = false
        /// The user talks over this text. It goes on if that turns out to be nothing.
        fileprivate var held: Speech?
        fileprivate var falseCuts = 0

        var isAnswered: Bool { answeredAt != nil }
        var isSpeaking: Bool { speech != nil }
        var isOnHold: Bool { held != nil }
        /// There is a live picture. Whoever watches it says nothing for minutes, and that is fine.
        var isLive: Bool { live?.state == .on && liveWish != false }
        /// Also while it is on its way.
        var wantsLive: Bool { liveWish ?? (live?.state == .on) }
        /// Whoever has understood may answer at once. Where noise did so twice, the text is read to its end.
        var mayBeCutShort: Bool { speech == .say && say?.goesOn != true && (say?.expects == .reply || say?.expects == .confirmation) && falseCuts < 2 }
        /// Voice is not enough: the screen must approve, or something is wrong with sound or connection.
        var needsScreen: Bool { isAnswered && (phase == .screen || notice != nil || connectedAt != nil && isMacSilent || say?.expects == .screenApproval) }
    }

    struct Summary: Equatable, Sendable {
        var ring: CallRing
        var reason: CallEnd.Reason
        var wasAnswered: Bool
        var isOutgoing = false
        var startedAt: Millis = 0
        /// How long both sides talked. Nil when the Mac never spoke.
        var seconds: Int?
        /// Set when the call broke down and the user should decide on the screen instead.
        var notice: String?
        /// Something was shown live.
        var wasLive = false
        /// The user called to see something.
        var isVideo = false
    }

    enum Event: Equatable, Sendable {
        /// `mustReport` is nil for a ring from the relay; iOS allows no silent VoIP push when it is true.
        case ring(CallRing, mustReport: Bool?)
        /// The user calls. The phone makes up the ring itself; its request is empty when nothing is open. `talks`: they want to say something of their own.
        /// `isHopeless`: the Mac is away or the chat takes no calls; the call only looks as if it was tried.
        case dial(CallRing, talks: Bool, isHopeless: Bool = false, isVideo: Bool = false)
        /// There is a connection to the Mac.
        case macReached
        /// CallKit accepted our call.
        case dialed
        case dialFailed
        case unreadablePush(mustReport: Bool)
        case reported(callId: String)
        case reportFailed(callId: String, filtered: Bool)
        case answered
        case userEnded
        case providerReset
        case audioActivated
        case audioInterrupted
        /// After an interruption or a rebuilt engine: whatever was playing or recording is lost.
        case audioResumed
        case audioFailed
        case microphoneDenied
        case muted(Bool)
        case say(CallSay)
        case speechFinished(id: Int)
        case skipSpeech
        /// The microphone picked up the beginning of an answer.
        case speechStarted
        /// The user began to talk over text `id`, which is on hold.
        case cutIn(id: Int)
        case utterance(Data, durationMs: Int)
        case silence
        case uploadFailed(turn: Int)
        /// A decision was signed and sent from the screen.
        case tapped
        case tapRefused(String)
        case live(CallLive)
        case work(CallWork)
        /// The user switches the live picture on or off.
        case showLive(Bool)
        case macEnded(CallEnd)
        case timer(Timer)
    }

    enum EndedAs: Equatable, Sendable { case failed, remote, unanswered, elsewhere }

    enum Effect: Equatable, Sendable {
        case report(UUID, CallRing)
        case startInCallKit(UUID, CallRing)
        case connectedInCallKit(UUID)
        /// Report to CallKit and end at once, because every push must become a call.
        case reportAndEnd(UUID, CallRing?)
        case endInCallKit(UUID, EndedAs)
        case connect
        case send(Message)
        case startAudio, stopAudio
        case speak(id: Int, String)
        case stopSpeech
        /// The tone of a phone that rings at the other end, until the first sentence.
        case ringBack
        /// A quiet sound, until the next sentence. A text on hold stays on hold.
        case think
        case stopThinking
        /// Goes on with the text on hold.
        case resumeSpeech
        /// `isQuiet`: it goes on listening, so no tone asks the user to speak.
        case listen(noSpeechSeconds: Double, isQuiet: Bool = false)
        case stopListening
        /// The live picture has come or gone.
        case live(UUID, CallRing, isOn: Bool)
        case upload(callId: String, turn: Int, Data, durationMs: Int)
        /// The user hangs up in the middle of a sentence: what was said until now still goes to the Mac.
        case uploadLastWords(callId: String, turn: Int, interrupts: Bool)
        case schedule(Timer, seconds: Double)
        case cancel(Timer)
        case cancelAllTimers
        case ended(Summary)
    }

    static let audioWait = 5.0
    static let firstSayWait = 12.0
    static let dialWait = 15.0
    /// Long enough to see whom was called.
    static let hopelessWait = 1.0
    /// A quick answer needs no sound before it.
    static let thinkingWait = 0.7
    static let replyWait = 45.0
    /// The Mac looks something up. It says so itself when it gives up.
    static let lookWait = 110.0
    static let giveUpWait = 60.0
    static let farewellWait = 4.0
    /// The Mac begins to show something, or says that it cannot.
    static let liveWait = 12.0
    /// Of somebody who watches. Then the recording only begins anew, or it would grow without end.
    static let watchingWait = 300.0
    /// So often it begins anew. The Mac ends the call after 10 minutes, so by then it is gone.
    static let watchingRounds = 3
    /// The time to answer when the clocks differ. The Mac ends its ring in any case; this is for when it cannot.
    static let shortestRing = 20.0
    /// Nobody declines sooner after the first ring; then it was the system that ended the call.
    static let fastestDecline: Millis = 1000
    static let noAudio = String(localized: "Couldn't turn on the sound for the call. You can write here instead.")
    static let unreachable = String(localized: "Couldn't reach your Mac.")

    private(set) var active: Active?
    /// Calls already handled; a second ring with the same id must stay quiet.
    private(set) var finished: [String] = []

    init(finished: [String] = []) { self.finished = finished }

    mutating func handle(_ event: Event, now: Millis = .now) -> [Effect] {
        switch event {
        case .ring(let r, let must): return ring(r, must, now)
        case .dial(let r, let talks, let isHopeless, let isVideo): return dial(r, talks, isHopeless, isVideo, now)
        case .unreadablePush(let must): return must ? [.reportAndEnd(UUID(), nil)] : []
        case .macEnded(let e): return macEnded(e, now)
        default: break
        }
        guard var a = active else { return [] }
        let fx = step(&a, event, now)
        // `end` clears `active`; do not bring it back.
        if active != nil { active = a }
        return fx
    }

    /// CallKit wants a UUID; the same call must always give the same one so that iOS drops duplicates too.
    static func uuid(for callId: String) -> UUID {
        if let u = UUID(uuidString: callId) { return u }
        let h = Array(SHA256.hash(data: Data(callId.utf8)))
        return h.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }

    // MARK: Ringing

    private mutating func ring(_ r: CallRing, _ must: Bool?, _ now: Millis) -> [Effect] {
        let id = Self.uuid(for: r.callId)
        let quiet: [Effect] = must == true ? [.reportAndEnd(id, r)] : []
        if let a = active, a.ring.callId == r.callId {
            // Reported already; iOS refuses the second report by its UUID, which still satisfies the push rule.
            return must == true ? [.report(id, r)] : []
        }
        if finished.contains(r.callId) { return quiet }
        if r.expiresAt + RelayClient.clockSlack <= now { remember(r.callId); return quiet }
        if active != nil {
            remember(r.callId)
            return quiet + [.send(.callEnd(CallEnd(callId: r.callId, reason: .busy)))]
        }
        active = Active(ring: r, uuid: id, startedAt: now)
        return [.report(id, r), .connect, .schedule(.ring, seconds: max(Self.shortestRing, Double(r.expiresAt - now) / 1000))]
    }

    private mutating func dial(_ r: CallRing, _ talks: Bool, _ isHopeless: Bool, _ isVideo: Bool, _ now: Millis) -> [Effect] {
        guard active == nil else { return [] }
        let id = Self.uuid(for: r.callId)
        active = Active(ring: r, uuid: id, phase: .connecting, isOutgoing: true, talks: talks, startedAt: now)
        active?.isVideo = isVideo
        return isHopeless ? [.schedule(.hopeless, seconds: Self.hopelessWait)] : [.startInCallKit(id, r), .connect, .schedule(.firstSay, seconds: Self.dialWait)]
    }

    private mutating func macEnded(_ e: CallEnd, _ now: Millis) -> [Effect] {
        guard var a = active, a.ring.callId == e.callId else {
            // The end can overtake a delayed push.
            remember(e.callId)
            return []
        }
        // Let the goodbye finish.
        if e.reason == .finished, a.speech == .say || a.pendingSay != nil {
            a.endsAfterSpeech = true
            active = a
            // Nothing else would end it if the sound were taken away for good.
            return [.cancel(.farewell), .schedule(.giveUp, seconds: Self.giveUpWait)]
        }
        let kit: EndedAs = switch e.reason {
        case .answeredOnMac: .elsewhere
        case .unanswered: .unanswered
        case .failed: .failed
        default: .remote
        }
        let notice: String? = switch e.reason {
        case .finished where a.isOutgoing && a.connectedAt == nil: a.ring.requestId.isEmpty ? String(localized: "This chat is no longer open.") : String(localized: "This question is no longer open.")
        case .busy: String(localized: "Your Mac is on another call.")
        case .failed where a.isAnswered: String(localized: "The call dropped. You can write here instead.")
        default: nil
        }
        // The Mac may have lost sight of the phone in the middle of a long talk. It still takes the words.
        return lastWords(a, now) + end(a, e.reason, tellMac: false, kit: kit, notice: notice, now)
    }

    /// Who mutes and hangs up takes a short answer back. Minutes of talking before that were meant.
    private func lastWords(_ a: Active, _ now: Millis) -> [Effect] {
        guard a.phase == .listening, a.hasSpoken, !a.isMuted || a.mutedAt - a.spokenSince >= 30_000 else { return [] }
        return [.uploadLastWords(callId: a.ring.callId, turn: a.lastTurn, interrupts: a.isOnHold)]
    }

    private mutating func remember(_ callId: String) {
        finished.removeAll { $0 == callId }
        finished = Array((finished + [callId]).suffix(50))
    }

    private mutating func end(_ a: Active, _ reason: CallEnd.Reason, tellMac: Bool, kit: EndedAs?, notice: String? = nil, _ now: Millis) -> [Effect] {
        remember(a.ring.callId)
        active = nil
        var fx: [Effect] = [.cancelAllTimers, .stopAudio]
        if tellMac { fx.append(.send(.callEnd(CallEnd(callId: a.ring.callId, reason: reason)))) }
        if let kit { fx.append(.endInCallKit(a.uuid, kit)) }
        fx.append(.ended(Summary(ring: a.ring, reason: reason, wasAnswered: a.isAnswered, isOutgoing: a.isOutgoing, startedAt: a.startedAt,
                                 seconds: a.connectedAt.map { Int(max(0, now - $0) / 1000) }, notice: notice, wasLive: a.wasLive, isVideo: a.isVideo)))
        return fx
    }

    // MARK: Conversation

    private mutating func step(_ a: inout Active, _ event: Event, _ now: Millis) -> [Effect] {
        switch event {
        case .ring, .dial, .unreadablePush, .macEnded: return []

        case .dialed:
            guard a.isOutgoing, !a.isAnswered else { return [] }
            a.answeredAt = now
            if a.isVideo { a.liveWish = true }
            return [.connect, .send(.callRequest(CallRequest(callId: a.ring.callId, sessionId: a.ring.sessionId, requestId: a.talks || a.ring.requestId.isEmpty ? nil : a.ring.requestId))),
                    .schedule(.audio, seconds: Self.audioWait), .schedule(.firstSay, seconds: Self.dialWait)]

        case .dialFailed:
            guard a.isOutgoing, !a.isAnswered else { return [] }
            return end(a, .failed, tellMac: false, kit: nil, notice: String(localized: "Couldn't start the call."), now)

        case .macReached:
            guard !a.isMacReached else { return [] }
            a.isMacReached = true
            return ringBack(a)

        case .reported(let callId):
            if a.ring.callId == callId { a.reportedAt = now }
            return []

        case .reportFailed(let callId, let filtered):
            guard a.ring.callId == callId, !a.isAnswered else { return [] }
            return end(a, filtered ? .filtered : .failed, tellMac: true, kit: nil, now)

        case .answered:
            guard !a.isAnswered, !a.isOutgoing else { return [] }
            a.answeredAt = now
            a.phase = .connecting
            if a.ring.hasImages { a.liveWish = true }
            return [.cancel(.ring), .connect, .send(.callAnswer(CallRef(callId: a.ring.callId))),
                    .schedule(.audio, seconds: Self.audioWait), .schedule(.firstSay, seconds: Self.firstSayWait)]
                + (a.ring.hasImages ? [.schedule(.live, seconds: Self.liveWait)] : [])

        case .userEnded:
            if a.isAnswered || a.isOutgoing {
                return lastWords(a, now) + end(a, .hungUp, tellMac: a.isAnswered, kit: nil, now)
            }
            // "Declined" silences the session for a while, so only a person may cause it.
            let isPerson = a.reportedAt.map { now - $0 >= Self.fastestDecline } ?? false
            return end(a, isPerson ? .declined : .failed, tellMac: true, kit: nil, now)

        case .providerReset:
            return end(a, .failed, tellMac: true, kit: nil, now)

        case .audioActivated:
            guard a.isAnswered else { return [] }
            let first = !a.isAudioActive
            a.isAudioActive = true
            var fx: [Effect] = [.cancel(.audio), .startAudio] + (a.isInterrupted ? stayForGoodbye(a) : [])
            if first {
                fx += a.pendingSay == nil ? ringBack(a) : beginSay(&a)
            } else {
                // CallKit took the audio away for a while.
                a.isInterrupted = false
                fx += repeatStep(&a)
            }
            return fx

        case .audioInterrupted:
            a.isInterrupted = true
            // Nothing else would end the call if the sound were taken away for good.
            return isGoodbye(a) ? [.schedule(.farewell, seconds: Self.giveUpWait)] : []

        case .audioResumed:
            let fx = stayForGoodbye(a)
            a.isInterrupted = false
            return a.isAudioActive ? fx + repeatStep(&a) : fx

        case .audioFailed:
            return end(a, .failed, tellMac: true, kit: .failed, notice: Self.noAudio, now)

        case .microphoneDenied:
            a.notice = String(localized: "Microphone is off")
            return local(&a, OwnSpeech.noMicrophone, then: .hangUp)

        case .muted(let m):
            if m, !a.isMuted { a.mutedAt = now }
            a.isMuted = m
            return []

        case .say(let s):
            guard s.callId == a.ring.callId, a.isAnswered, s.turn > a.lastTurn else { return [] }
            let isFirst = a.connectedAt == nil
            if isFirst { a.connectedAt = now }
            a.lastTurn = s.turn
            a.pendingSay = s
            a.isMacSilent = false
            a.notice = nil
            a.endsAfterSpeech = false
            // The Mac is there, so whoever watches may be silent as long as before.
            if a.isLive { a.silences = 0 }
            // The Mac knows nothing of a call with a picture before there is a call.
            let picture: [Effect] = isFirst && a.isVideo && a.liveWish == true ? [.send(.callShow(CallShow(callId: a.ring.callId, isWanted: true))), .schedule(.live, seconds: Self.liveWait)] : []
            let quiet: [Effect] = picture + (isFirst && a.isOutgoing ? [.connectedInCallKit(a.uuid)] : []) + [.cancel(.firstSay), .cancel(.thinking), .cancel(.reply), .cancel(.giveUp), .cancel(.farewell)]
            a.isThinking = false
            guard a.isAudioActive, !a.isInterrupted else { return quiet + (a.isInterrupted && isGoodbye(a) ? [.schedule(.farewell, seconds: Self.giveUpWait)] : []) }
            switch a.speech {
            case .local: return quiet
            // "I'll take a look" is short, and the answer waits for its end.
            case .say where a.say?.expects == .nothing || a.say?.goesOn == true: return quiet
            case .say: a.speech = nil; return quiet + [.stopSpeech] + beginSay(&a)
            case nil where s.resumes == true && a.held != nil:
                a.pendingSay = nil
                a.say = s
                a.falseCuts += 1
                return quiet + resume(&a)
            case nil: return quiet + (a.phase == .listening ? [.stopListening] : []) + beginSay(&a)
            }

        case .speechFinished(let id):
            guard a.speech != nil, id == a.speechId else { return [] }
            return afterSpeech(&a, now)

        case .skipSpeech:
            guard a.speech != nil else { return [] }
            return [.stopSpeech] + afterSpeech(&a, now)

        case .speechStarted:
            if a.phase == .listening { a.hasSpoken = true; a.spokenSince = now }
            return []

        case .cutIn(let id):
            guard a.phase == .speaking, a.speech != nil, id == a.speechId else { return [] }
            a.held = a.speech
            a.speech = nil
            a.phase = .listening
            a.hasSpoken = true
            a.spokenSince = now
            return []

        case .utterance(let wav, let ms):
            guard a.phase == .listening else { return [] }
            a.silences = 0
            a.phase = .waiting
            return [.cancel(.giveUp), .upload(callId: a.ring.callId, turn: a.lastTurn, wav, durationMs: ms),
                    .schedule(.thinking, seconds: Self.thinkingWait), .schedule(.reply, seconds: Self.replyWait + Double(ms) / 12_000)]

        case .silence:
            guard a.phase == .listening else { return [] }
            if a.held != nil { return resume(&a) }
            a.silences += 1
            if a.isLive, a.silences <= Self.watchingRounds { return listen(&a, isQuiet: true) }
            return a.silences < 3
                ? local(&a, OwnSpeech.notHeard, then: .listen)
                : local(&a, OwnSpeech.stillNotHeard, then: .hangUp)

        case .uploadFailed(let turn):
            guard a.phase == .waiting, turn == a.lastTurn, a.pendingSay == nil else { return [] }
            a.isMacSilent = false
            a.notice = nil
            return stopThinking(&a) + [.cancel(.thinking), .cancel(.reply), .cancel(.giveUp)]
                + local(&a, OwnSpeech.notDelivered, then: .listen)

        case .live(let l):
            guard l.callId == a.ring.callId, a.isAnswered, a.live.map({ l.number > $0.number }) ?? true else { return [] }
            let was = a.isLive
            // The answer to an earlier press. The user has pressed again since, and the answer to that is on its way.
            if l.state == .off, a.liveWish == true, a.live != nil || a.isVideo {
                a.live = l
                return liveChanged(&a, was)
            }
            a.live = l
            a.liveWish = nil
            return [.cancel(.live)] + liveChanged(&a, was)

        case .work(let w):
            guard w.callId == a.ring.callId, a.isAnswered, a.work.map({ w.number > $0.number }) ?? true else { return [] }
            a.work = w
            return []

        case .showLive(let isOn):
            guard a.isAnswered, a.wantsLive != isOn else { return [] }
            let was = a.isLive
            a.liveWish = isOn
            return [.send(.callShow(CallShow(callId: a.ring.callId, isWanted: isOn))), isOn ? .schedule(.live, seconds: Self.liveWait) : .cancel(.live)] + liveChanged(&a, was)

        case .tapped:
            guard a.isAnswered else { return [] }
            var fx: [Effect] = []
            if a.speech != nil || a.held != nil { fx.append(.stopSpeech); a.speech = nil; a.held = nil }
            if a.phase == .listening { fx.append(.stopListening) }
            // Without sound the sentence would be lost; it begins when the sound is there.
            if a.pendingSay != nil { return a.isAudioActive && !a.isInterrupted ? fx + beginSay(&a) : fx }
            a.phase = .waiting
            // Stopping the text stopped this sound too.
            if a.isThinking { if a.isAudioActive, !a.isInterrupted { fx.append(.think) } } else { fx.append(.schedule(.thinking, seconds: Self.thinkingWait)) }
            return fx + [.schedule(.reply, seconds: Self.replyWait)]

        case .tapRefused(let text):
            guard a.phase == .waiting else { return [] }
            a.phase = .screen
            a.notice = text
            // The Mac is there after all.
            a.isMacSilent = false
            return stopThinking(&a) + [.cancel(.reply), .cancel(.thinking), .cancel(.giveUp)]

        case .timer(let t):
            return timer(&a, t, now)
        }
    }

    private mutating func timer(_ a: inout Active, _ t: Timer, _ now: Millis) -> [Effect] {
        switch t {
        case .ring:
            guard !a.isAnswered else { return [] }
            return end(a, .unanswered, tellMac: true, kit: .unanswered, now)
        case .audio:
            guard !a.isAudioActive else { return [] }
            return end(a, .failed, tellMac: true, kit: .failed, notice: Self.noAudio, now)
        case .firstSay:
            // Nobody waits longer for a call they started themselves.
            if a.isOutgoing { return end(a, .failed, tellMac: a.isAnswered, kit: .failed, notice: Self.unreachable, now) }
            a.isMacSilent = true
            let fx: [Effect] = [.schedule(.giveUp, seconds: Self.giveUpWait)]
            return a.isAudioActive ? fx + local(&a, OwnSpeech.noMac, then: .stay) : fx
        case .thinking:
            guard a.phase == .waiting, a.speech == nil else { return [] }
            a.isThinking = true
            // Otherwise it begins when the sound is back.
            return a.isAudioActive && !a.isInterrupted ? [.think] : []
        case .reply:
            guard a.phase == .waiting else { return [] }
            a.isMacSilent = true
            return stopThinking(&a) + [.schedule(.giveUp, seconds: Self.giveUpWait)]
                + local(&a, OwnSpeech.noReply, then: .stay)
        case .giveUp:
            if a.endsAfterSpeech { return end(a, .finished, tellMac: false, kit: .remote, now) }
            return end(a, .failed, tellMac: true, kit: .failed, notice: String(localized: "Couldn't reach your Mac. Write here and it goes through once you're connected."), now)
        case .live:
            // The button stays as it is, only the empty place of the picture goes.
            a.liveWish = a.live?.state == .on ? nil : false
            return []
        case .hopeless:
            return end(a, .failed, tellMac: false, kit: nil, notice: Self.unreachable, now)
        case .farewell:
            return end(a, .finished, tellMac: true, kit: .remote, now)
        }
    }

    /// The last sentence is being said, or waits for the sound.
    private func isGoodbye(_ a: Active) -> Bool { a.pendingSay.map { $0.expects == .nothing } ?? (a.speech == .say && a.say?.expects == .nothing) }
    /// The sound is back, so the end of the sentence ends the call.
    private func stayForGoodbye(_ a: Active) -> [Effect] { isGoodbye(a) ? [.cancel(.farewell)] : [] }

    private func ringBack(_ a: Active) -> [Effect] {
        a.isOutgoing && a.isMacReached && a.connectedAt == nil && a.isAudioActive && !a.isInterrupted ? [.ringBack] : []
    }

    private func beginSay(_ a: inout Active) -> [Effect] {
        guard let s = a.pendingSay else { return [] }
        a.pendingSay = nil
        if s.resumes != true { a.falseCuts = 0 }
        a.say = s
        if let h = s.heard { a.heard = h }
        if let n = s.showImage { a.imageNumber = n }
        a.phase = .speaking
        return speak(&a, s.text, .say)
    }

    private func speak(_ a: inout Active, _ text: String, _ kind: Speech) -> [Effect] {
        a.speech = kind
        a.held = nil
        a.isThinking = false
        a.speechId += 1
        a.speechText = text
        return [.speak(id: a.speechId, text)]
    }

    private func local(_ a: inout Active, _ text: String, then next: Speech.After) -> [Effect] {
        if next != .stay { a.phase = .speaking }
        return speak(&a, text, .local(then: next))
    }

    private func resume(_ a: inout Active) -> [Effect] {
        a.speech = a.held
        a.held = nil
        a.phase = .speaking
        return [.resumeSpeech]
    }

    private func stopThinking(_ a: inout Active) -> [Effect] {
        guard a.isThinking else { return [] }
        a.isThinking = false
        return [.stopThinking]
    }

    private mutating func afterSpeech(_ a: inout Active, _ now: Millis) -> [Effect] {
        let done = a.speech
        a.speech = nil
        if a.pendingSay != nil { return beginSay(&a) }
        if a.endsAfterSpeech { return end(a, .finished, tellMac: false, kit: .remote, now) }
        switch done {
        case .say where a.say?.goesOn == true:
            a.phase = .waiting
            a.isThinking = true
            return [.think, .schedule(.reply, seconds: Self.lookWait)]
        case .say:
            switch a.say?.expects {
            case .reply, .confirmation: return listen(&a)
            case .screenApproval: a.phase = .screen; return []
            case .nothing, nil: a.phase = .waiting; return [.schedule(.farewell, seconds: Self.farewellWait)]
            }
        case .local(.listen): return listen(&a)
        case .local(.hangUp): return end(a, .hungUp, tellMac: true, kit: .remote, notice: a.notice, now)
        case .local(.stay) where a.phase == .waiting:
            a.isThinking = true
            return a.isAudioActive && !a.isInterrupted ? [.think] : []
        case .local(.stay), nil: return []
        }
    }

    private func listen(_ a: inout Active, isQuiet: Bool = false) -> [Effect] {
        a.phase = .listening
        a.hasSpoken = false
        // Looking at pictures takes longer than answering a question.
        return [.listen(noSpeechSeconds: a.isLive ? Self.watchingWait : a.ring.hasImages ? 25 : 12, isQuiet: isQuiet)]
    }

    private func liveChanged(_ a: inout Active, _ wasLive: Bool) -> [Effect] {
        guard a.isLive != wasLive else { return [] }
        a.silences = 0
        if a.isLive { a.wasLive = true }
        // Without a picture silence means something again, and with one it no longer does.
        let again = a.phase == .listening && !a.hasSpoken && a.held == nil && a.isAudioActive && !a.isInterrupted
        return [.live(a.uuid, a.ring, isOn: a.isLive)] + (again ? listen(&a, isQuiet: true) : [])
    }

    private func repeatStep(_ a: inout Active) -> [Effect] {
        a.held = nil
        if a.speech != nil {
            a.speechId += 1
            return [.speak(id: a.speechId, a.speechText)]
        }
        if a.pendingSay != nil { return beginSay(&a) }
        if a.isThinking { return [.think] }
        if a.connectedAt == nil { return ringBack(a) }
        guard a.phase == .listening else { return [] }
        // Half an answer is never sent: "Yes, but first…" cut after "Yes" would be an approval.
        return a.hasSpoken ? local(&a, OwnSpeech.cutOff, then: .listen) : listen(&a)
    }
}

/// A call that is over and still on the screen.
struct EndedCall: Equatable, Sendable {
    enum Outcome: Equatable, Sendable {
        case over
        /// It broke off in the middle.
        case broken
        case busy
        /// Nobody was there. Stays on the screen until the user calls again or closes it.
        case unreachable
    }
    let ring: CallRing
    let isOutgoing: Bool
    let isVideo: Bool
    let outcome: Outcome

    /// Nil for a call that never was on the screen.
    init?(_ s: CallMachine.Summary) {
        guard s.wasAnswered || s.isOutgoing else { return nil }
        ring = s.ring
        isOutgoing = s.isOutgoing
        isVideo = s.isVideo
        outcome = switch s.reason {
        case .busy: .busy
        case .hungUp, .declined, .answeredOnMac: .over
        case _ where s.seconds == nil: .unreachable
        case .failed: .broken
        default: .over
        }
    }
}

/// What the call screen shows.
enum CallStage: Equatable, Sendable {
    /// Neither the time nor the voice depends on these.
    enum Turn: Equatable, Sendable { case speaking, listening, thinking }

    /// No contact to the Mac yet, or an answered call without its first sentence.
    case connecting
    /// The user called, and the Mac has it.
    case ringing
    /// The clock runs. Nil: nobody's turn, as in the moment after an answer or while only the screen can answer.
    case talking(Turn?)
    /// The clock runs on unseen.
    case reconnecting
    case ended(EndedCall.Outcome)

    init(_ call: CallMachine.Active, isLinked: Bool) {
        self = if call.connectedAt == nil {
            call.isOutgoing && call.isAnswered && isLinked ? .ringing : .connecting
        } else if call.isMacSilent || !isLinked {
            .reconnecting
        } else {
            switch call.phase {
            case .speaking: .talking(.speaking)
            case .listening: .talking(.listening)
            case .waiting: .talking(call.isThinking ? .thinking : nil)
            case .ringing, .connecting, .screen: .talking(nil)
            }
        }
    }
}

#if DEBUG
extension CallMachine {
    /// The call of a demo screen, so that its buttons work as in a real one.
    mutating func show(_ a: Active) { active = a }
}
#endif
