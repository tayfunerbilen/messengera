import EraCore
import EraVoice
import Foundation

/// What the user is saying, as far as it has arrived.
struct Recording {
    enum Phase {
        case open
        /// Every piece was here, or it was no answer.
        case over
        /// A piece is missing; the phone knows, and sends the whole again.
        case spoilt
        /// Nothing came for too long. The phone does not know yet.
        case abandoned
    }
    let turn: Int
    let take: Int
    var phase = Phase.open
    /// The piece that has to come next.
    var next = 0
    let decoder = VoiceDecoder(rate: VoiceCodec.micRate)
    var samples: [Int16] = []
    /// The last piece ended with a pause, and nothing came after it.
    var isPausing = false
    /// The conversation works on what there was at a pause.
    var isGuessing = false
    let startedAt: Millis
    var lastAt: Millis
    /// Characters of the text that can have been heard when the user began to speak over it. Holds for the whole recording too, which comes much later.
    var heardChars: Int?

    static let patience: Millis = 10_000
    var nextWake: [Millis] { if case .open = phase { [lastAt + Self.patience] } else { [] } }
}

/// How long one answer of ours took on this Mac. Never holds words.
struct TurnTimes {
    enum Way: String { case live, blob }
    var way: Way
    /// The end of the user's answer reached us.
    var endedAt: Millis
    /// It was understood during the silence before that.
    var isGuessed = false
    var listenMs: Int?
    var thinkMs: Int?
    var sayMs: Int?
    var soundMs: Int?
}

extension Service {
    // MARK: Pieces from the phone

    func phoneSpeaks(_ v: CallVoice) {
        guard let c = call, c.id == v.callId else {
            guard refusedCall != v.callId else { return }
            refusedCall = v.callId
            return post(.callEnd(CallEnd(callId: v.callId, reason: .failed)), ttl: 600)
        }
        guard c.phase == .active, !c.isBusy, v.turn == c.turn, let conversation = c.conversation, c.lastSay?.listensLive == true else { return }
        if recording?.turn != v.turn || v.take > recording?.take ?? 0 {
            if let r = recording, r.turn == v.turn { noteHold(r, until: now - Millis(v.durationMs)) }
            dropRecording()
            recording = Recording(turn: v.turn, take: v.take, startedAt: now, lastAt: now)
            recording?.heardChars = v.heardChars.map { max(0, $0) } ?? (v.interrupts == true ? call.map { heardChars($0, before: Millis(v.durationMs)) } : nil)
        }
        guard var r = recording, r.take == v.take, r.phase != .over else { return }
        if v.isCancelled == true {
            noteHold(r, until: now)
            dropRecording()
            recording = r
            recording?.phase = .over
            return
        }
        switch r.phase {
        case .over, .spoilt: return
        case .abandoned: return spoil(v)
        case .open: break
        }
        guard v.seq >= r.next else { return }
        guard v.seq == r.next, r.samples.count * 2 < Self.maxAudio else { return spoil(v) }
        if v.seq == 0 {
            // They are answering, so the time for an answer begins anew.
            call?.deadline = now + Self.replyTime
        }
        let wasPausing = r.isPausing, hadGuess = r.isGuessing
        if !v.audio.isEmpty {
            guard let sound = r.decoder?.decode(v.audio), let floats = sound.floatChannelData?[0] else { return spoil(v) }
            r.samples += (0..<Int(sound.frameLength)).map { Int16(max(-1, min(1, floats[$0])) * 32_767) }
        }
        r.next += 1
        r.lastAt = now
        r.isPausing = v.isPause
        recording = r
        if v.seq == 0 { reschedule() }

        let spoken = r.heardChars.flatMap { n in c.lastSay.map { String($0.text.prefix(n)) } }
        if v.isLast {
            recording?.phase = .over
            hint(v, isReceived: true)
            let isNothingNew = wasPausing && v.audio.isEmpty && hadGuess
            answerTimes = TurnTimes(way: .live, endedAt: now, isGuessed: isNothingNew)
            if let n = r.heardChars { call?.heardChars = n }
            let generation = beginWork(), samples = r.samples
            call?.isListening = true
            let before = ears
            // Takes seconds, and nothing has to wait for it.
            Task { await before?.value; await self.understand(samples, conversation, generation, over: spoken, isGuessed: isNothingNew) }
            return
        }
        if v.isPause {
            recording?.isGuessing = true
            guess(v, r.samples, conversation, over: spoken)
        } else if hadGuess {
            recording?.isGuessing = false
            inTurn { await conversation.dropGuess() }
        }
    }

    /// One after the other, in the order of the pieces.
    private func inTurn(_ work: @escaping @Sendable () async -> Void) {
        let before = ears
        ears = Task { await before?.value; await work() }
    }

    private func spoil(_ v: CallVoice) {
        log.write("a piece of turn \(v.turn), take \(v.take) is missing; the phone sends the recording")
        let r = recording
        dropRecording()
        recording = Recording(turn: v.turn, take: v.take, phase: .spoilt, startedAt: r?.startedAt ?? now, lastAt: now, heardChars: r?.heardChars)
        hint(v, isReceived: false)
    }

    private func hint(_ v: CallVoice, isComplete: Bool? = nil, isReceived: Bool? = nil) {
        post(.callHint(CallHint(callId: v.callId, turn: v.turn, take: v.take, seq: v.seq, isComplete: isComplete, isReceived: isReceived)), ttl: 30)
    }

    /// Whatever is there does not count any more.
    func dropRecording() {
        if recording?.isGuessing == true, let conversation = call?.conversation { inTurn { await conversation.dropGuess() } }
        recording = nil
    }

    /// The connection of the phone may be gone in the middle of a sentence. The turn stays open for the way back.
    func checkRecording(_ t: Millis) {
        guard let r = recording, case .open = r.phase, t - r.lastAt >= Recording.patience else { return }
        log.write("nothing more came of turn \(r.turn), take \(r.take)")
        dropRecording()
        recording = Recording(turn: r.turn, take: r.take, phase: .abandoned, startedAt: r.startedAt, lastAt: t, heardChars: r.heardChars)
    }

    /// The text stood still while this was recorded.
    private func noteHold(_ r: Recording, until end: Millis) {
        if r.heardChars != nil, r.phase != .over { call?.heldTime += max(0, end - r.startedAt) }
    }

    /// What can have been heard of the last text, at most, when a recording of this length began. Only right for a recording that has just come in.
    func heardChars(_ c: Call, before duration: Millis) -> Int { c.heardChars + Self.spokenChars(in: now - c.saidAt - c.heldTime - duration) }

    // MARK: Guessing

    /// The user may be done. Listens and understands during the silence; `dropGuess` undoes it when they go on.
    private func guess(_ v: CallVoice, _ samples: [Int16], _ conversation: any Conversation, over spoken: String?) {
        let early = Early(heard: { isComplete in
            guard let isComplete else { return }
            Task { await self.tellPause(v, isComplete) }
        }, reply: { text in Task { await self.makeAhead(text, turn: v.turn, of: v.callId) } })
        inTurn {
            guard let file = await self.store(samples) else { return }
            await conversation.guess(wav: file, over: spoken, early: early)
        }
    }

    private func tellPause(_ v: CallVoice, _ isComplete: Bool) {
        guard call?.id == v.callId, let r = recording, r.turn == v.turn, r.take == v.take, case .open = r.phase, r.isPausing, r.next == v.seq + 1 else { return }
        hint(v, isComplete: isComplete)
    }

    private func store(_ samples: [Int16]) -> URL? {
        let file = home.temp.appendingPathComponent("\(UUID().uuidString).wav")
        do { try SafeFile.write(Wave.data(samples), to: file) } catch { return nil }
        return file
    }

    private func understand(_ samples: [Int16], _ conversation: any Conversation, _ generation: Int, over spoken: String?, isGuessed: Bool) async {
        if isGuessed, let step = await conversation.hearGuessed() { return take(step, generation) }
        answerTimes?.isGuessed = false
        guard isWanted(generation) else { return }
        guard let file = store(samples) else {
            log.write("recording could not be stored")
            return take(Self.deaf("Şu an seni dinleyemiyorum.", (leaving[generation] ?? call).flatMap { subject($0) }), generation)
        }
        defer { try? FileManager.default.removeItem(at: file) }
        take(await conversation.hear(wav: file, over: spoken, early: early(generation)), generation)
    }

    /// For an answer that is complete: only the sound is still to be made.
    func early(_ generation: Int) -> Early {
        Early(reply: { text in Task { await self.makeAhead(text, for: generation) } })
    }

    // MARK: Sound that will be needed

    /// The phone rings, or a call has begun.
    func getReady() {
        if timesOf != nil { writeRemainingTimes() }
        deps.warmUp(config.voice(home: home))
        if macVoice != nil { speaker?.prepare() }
    }

    func makeAhead(_ text: String) {
        if let voice = macVoice { speaker?.makeAhead(text, voice: voice) }
    }
    private func makeAhead(_ text: String, for generation: Int) { if call?.generation == generation { makeAhead(text) } }
    private func makeAhead(_ text: String, turn: Int, of id: String) { if call?.id == id, call?.turn == turn { makeAhead(text) } }

    /// The replies to a plain yes or no are known before anybody has said it.
    func prepareReplies(_ s: CallSay) {
        guard s.voice != nil, s.listensLive == true, let conversation = call?.conversation else { return }
        // The newest is made first, and the yes is the likeliest.
        Task { for text in await conversation.likelyReplies().reversed() { self.makeAhead(text, turn: s.turn, of: s.callId) } }
    }

    // MARK: Log

    func noteAnswer(_ s: CallSay) {
        guard var t = answerTimes, s.resumes != true else { return answerTimes = nil }
        answerTimes = nil
        t.sayMs = Int(now - t.endedAt)
        times[s.turn] = t
    }

    func noteSound(_ turn: Int) {
        if let t = times[turn], t.soundMs == nil { times[turn]?.soundMs = Int(now - t.endedAt) }
    }

    func phoneTells(_ s: CallStats) {
        guard call?.id == s.callId || timesOf == s.callId else { return }
        write(times.removeValue(forKey: s.turn), s.turn, s)
    }

    /// The last numbers of a call come after its end, or not at all.
    func writeTimesSoon(_ id: String) {
        timesOf = id
        answerTimes = nil
        Task {
            try? await Task.sleep(for: .seconds(3))
            guard self.timesOf == id else { return }
            self.writeRemainingTimes()
        }
    }

    func writeRemainingTimes() {
        for (turn, t) in times.sorted(by: { $0.key < $1.key }) { write(t, turn, nil) }
        times = [:]
        timesOf = nil
    }

    /// One line per text of ours: where the time went between the user's last sound and our first.
    private func write(_ t: TurnTimes?, _ turn: Int, _ s: CallStats?) {
        func ms(_ name: String, _ v: Int?) -> String? { v.map { "\(name) \($0) ms" } }
        var parts: [String?] = []
        if let t {
            let mac = t.soundMs ?? t.sayMs
            parts += [t.way.rawValue + (t.isGuessed ? ", understood ahead" : ""), ms("waited", s?.waitMs), ms("silence", s?.silenceMs)]
            if let wait = s?.waitMs, let silence = s?.silenceMs, let mac { parts.append(ms("way and buffer", max(0, wait - silence - mac))) }
            parts += [ms("transcription", t.listenMs), ms("understanding", t.thinkMs), ms("answer after", t.sayMs), ms("first sound after", t.soundMs)]
        }
        if let s { parts.append("gaps \(s.gaps) (\(s.gapMs) ms), holds \(s.holds), false \(s.falseHolds)\(s.tellsVoices == false ? ", voices by loudness" : "")") }
        if !parts.isEmpty { log.write("turn \(turn): " + parts.compactMap { $0 }.joined(separator: ", ")) }
    }
}
