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
        /// The phone took it back: noise, or its sound broke off.
        case dropped
    }
    let turn: Int
    let take: Int
    var phase = Phase.open
    /// The piece that has to come next.
    var next = 0
    let decoder = VoiceDecoder(rate: VoiceCodec.micRate)
    var samples: [Int16] = []
    /// So many of them come from an earlier take, a long talk that broke off. This one goes on with it.
    var before = 0
    /// What is written down already, while the user still talks.
    var parts = Parts()
    /// The last piece ended with a pause, and nothing came after it.
    var isPausing = false
    /// The conversation works on what there was at a pause.
    var isGuessing = false
    /// So much of it was listened to before the end, to find out what it is about.
    var overheard = 0
    /// Samples between two times. Who pauses is understood then anyway.
    var overhearing: Int { samples.count - before < 16_000 * 12 ? 8_000 : 32_000 }
    let startedAt: Millis
    var lastAt: Millis
    /// Characters of the text that can have been heard when the user began to speak over it. Holds for the whole recording too, which comes much later.
    var heardChars: Int?

    static let patience: Millis = 10_000
    /// Nobody says so much a second time.
    static let long = 16_000 * 20
    var isLong: Bool { samples.count >= Self.long || parts.end > 0 }
    /// It should have become an answer.
    var isUnfinished: Bool { phase != .over }

    /// This take ends in the middle. A long one stays for whatever comes next, a short one is said again.
    mutating func breakOff() {
        guard samples.count > before else { return }
        if samples.count - before >= Self.long || parts.end > before || parts.isWriting { samples += [Int16](repeating: 0, count: 16_000) } else { samples.removeSubrange(before...) }
        before = samples.count
    }

    var nextWake: [Millis] { if case .open = phase { [lastAt + Self.patience] } else { [] } }
}

/// The beginning of a long talk, written down part by part. Only touched on the service, one part at a time.
final class Parts: @unchecked Sendable {
    /// Samples before this one are written down.
    var end = 0
    var texts: [String] = []
    var isWriting = false
    /// How often the part that comes next made no sense. It is tried again together with what follows.
    var tries = 0
    var said: String { texts.filter { !$0.isEmpty }.joined(separator: " ") }
    /// Stands for words that could not be understood.
    static let gap = "[…]"

    /// For a recording that is the same only up to this sample.
    func copy(upTo sample: Int) -> Parts {
        let p = Parts()
        if end <= sample { (p.end, p.texts, p.tries) = (end, texts, tries) }
        return p
    }
}

/// The call is over, and the end of a long talk may still be on its way.
struct Unfinished {
    let callId: String, sessionId: String, turn: Int
    let recording: Recording
    let conversation: any Conversation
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
            var earlier = recording?.turn == v.turn && recording?.isUnfinished == true ? recording : nil
            earlier?.breakOff()
            dropRecording()
            recording = Recording(turn: v.turn, take: v.take, startedAt: now, lastAt: now)
            if let earlier, earlier.before > 0 {
                recording?.samples = earlier.samples
                recording?.before = earlier.before
                recording?.parts = earlier.parts
            }
            recording?.heardChars = v.heardChars.map { max(0, $0) } ?? (v.interrupts == true ? call.map { heardChars($0, before: Millis(v.durationMs)) } : nil)
        }
        guard var r = recording, r.take == v.take, r.phase != .over, r.phase != .dropped else { return }
        if v.isCancelled == true {
            noteHold(r, until: now)
            dropRecording()
            r.isGuessing = false
            r.breakOff()
            r.phase = .dropped
            recording = r
            if c.screen.isCut, c.screen.later == nil {
                call?.screen.isCut = false
                call?.screen.later = .init(text: Self.stoppedHalfway)
                reschedule()
            }
            return
        }
        switch r.phase {
        case .over, .spoilt, .dropped: return
        case .abandoned: return spoil(v)
        case .open: break
        }
        // However long they talk, nobody takes the word from them.
        stay(until: now + patience(.reply))
        guard v.seq >= r.next else { return }
        guard v.seq == r.next, r.samples.count - r.before < Self.longestTalk else { return spoil(v) }
        if v.seq == 0 {
            // They are answering, so the time for an answer begins anew.
            call?.deadline = now + patience(.reply)
        }
        let wasPausing = r.isPausing, hadGuess = r.isGuessing
        if !v.audio.isEmpty {
            guard let sound = r.decoder?.decode(v.audio), let floats = sound.floatChannelData?[0] else { return spoil(v) }
            // The only copy, or all of it would be copied for every piece.
            recording?.samples = []
            r.samples += (0..<Int(sound.frameLength)).map { Int16(max(-1, min(1, floats[$0])) * 32_767) }
        }
        r.next += 1
        r.lastAt = now
        r.isPausing = v.isPause
        recording = r
        if r.isLong { call?.lostPatience = Call.longLost }
        if v.seq == 0 { reschedule() }
        // The first piece alone may be a noise that the phone takes back.
        if v.seq > 0 || v.isLast { screenGivesWay() }

        let spoken = r.heardChars.flatMap { n in c.lastSay.map { String($0.text.prefix(n)) } }
        if v.isLast || v.isPause { stopOverhearing() }
        if v.isLast {
            recording?.phase = .over
            hint(v, isReceived: true)
            let isNothingNew = wasPausing && v.audio.isEmpty && hadGuess
            answerTimes = TurnTimes(way: .live, endedAt: now, isGuessed: isNothingNew)
            if let n = r.heardChars { call?.heardChars = n }
            return finish(r, conversation, over: spoken, isGuessed: isNothingNew)
        }
        if v.isPause {
            recording?.isGuessing = true
            recording?.overheard = r.samples.count
            guess(v, r.samples, r.parts, conversation, over: spoken)
        } else {
            if hadGuess {
                recording?.isGuessing = false
                inTurn { await conversation.dropGuess() }
            }
            writeAhead(r, conversation, over: spoken)
            overhear(r, conversation)
        }
    }

    /// The answer is over: understands it.
    private func finish(_ r: Recording, _ conversation: any Conversation, over spoken: String?, isGuessed: Bool) {
        let generation = beginWork(), before = ears
        call?.isListening = true
        // Takes seconds, and nothing has to wait for it.
        Task { await before?.value; await self.understand(r.samples, r.parts, conversation, generation, over: spoken, isGuessed: isGuessed) }
    }

    /// Whoever talks for minutes gets an answer as soon as anybody else, because all but the end is written down meanwhile.
    private func writeAhead(_ r: Recording, _ conversation: any Conversation, over spoken: String?) {
        let parts = r.parts, samples = r.samples, turn = r.turn, take = r.take
        guard !parts.isWriting, samples.count - parts.end > Wave.part, Wave.cut(samples, from: parts.end, parts: parts.tries + 1) != nil else { return }
        parts.isWriting = true
        inTurn {
            guard await self.write(samples, parts, conversation) == false, let now = await self.current(turn, take) else { return }
            // Nothing for a whole part, and nothing since: they have finished. Otherwise they only stopped to think.
            guard let (file, _) = await self.rest(now, parts) else { return }
            let since = await conversation.write(part: file) ?? ""
            try? FileManager.default.removeItem(at: file)
            if !since.contains(where: \.isLetter) { await self.endNoise(turn, take, conversation, upTo: now.count, over: spoken) }
        }
    }

    /// Nobody waits for this. A long talk is written down in parts already.
    private func overhear(_ r: Recording, _ conversation: any Conversation) {
        guard overhearing == nil, r.samples.count - max(r.overheard, r.before) >= r.overhearing, !r.isLong, let (file, said) = rest(r.samples, r.parts) else { return }
        recording?.overheard = r.samples.count
        overhearing = Task {
            await conversation.overhear(wav: file, after: said)
            if !Task.isCancelled { self.overhearing = nil }
        }
    }

    /// Now somebody waits, and the recogniser does one thing at a time.
    private func stopOverhearing() {
        overhearing?.cancel()
        overhearing = nil
    }

    /// What there is by now of a recording that still goes on.
    private func current(_ turn: Int, _ take: Int) -> [Int16]? {
        guard let r = recording, r.turn == turn, r.take == take, r.phase == .open, call?.isBusy == false, call?.turn == turn else { return nil }
        return r.samples
    }

    /// Nil: it is tried again with what follows, or could not be stored. False: there were no words, or none that anybody could understand.
    private func write(_ samples: [Int16], _ parts: Parts, _ conversation: any Conversation) async -> Bool? {
        parts.isWriting = true
        defer { parts.isWriting = false }
        guard let end = Wave.cut(samples, from: parts.end, parts: parts.tries + 1), let file = store(Array(samples[parts.end..<end])) else { return nil }
        let text = await conversation.write(part: file)
        try? FileManager.default.removeItem(at: file)
        guard text != nil || parts.tries >= 1 else { parts.tries += 1; return nil }
        // Claude has to know that something is missing here.
        parts.texts.append(text ?? Parts.gap)
        parts.end = end
        parts.tries = 0
        return text?.isEmpty == false
    }

    /// The phone takes a sound for a voice, such as the noise of a street. It would wait for the end of it.
    /// `checked`: so many samples were listened to. Whoever has begun to speak since then goes on.
    private func endNoise(_ turn: Int, _ take: Int, _ conversation: any Conversation, upTo checked: Int, over spoken: String?) {
        guard let samples = current(turn, take), samples.count - checked < 16_000, var r = recording else { return }
        log.write("no words any more in turn \(turn), take \(take)")
        while let last = r.parts.texts.last, last.isEmpty || last == Parts.gap { r.parts.texts.removeLast() }
        // What follows holds nothing. A moment of it stays, as there has to be something to listen to.
        r.parts.end = max(r.parts.end, checked - 1600)
        r.phase = .over
        recording = r
        answerTimes = TurnTimes(way: .live, endedAt: now)
        if let n = r.heardChars { call?.heardChars = n }
        finish(r, conversation, over: spoken, isGuessed: false)
    }

    /// One after the other, in the order of the pieces.
    func inTurn(_ work: @escaping @Sendable () async -> Void) {
        let before = ears
        ears = Task { await before?.value; await work() }
    }

    /// Read and written in two steps: in one, the program would stop.
    private func stay(until end: Millis) {
        guard let before = call?.deadline, end > before else { return }
        call?.deadline = end
    }

    private func spoil(_ v: CallVoice) {
        log.write("a piece of turn \(v.turn), take \(v.take) is missing; the phone sends the recording")
        if var r = recording {
            dropRecording()
            (r.isGuessing, r.isPausing, r.phase, r.lastAt) = (false, false, .spoilt, now)
            recording = r
        }
        hint(v, isReceived: false)
        // From now on nothing is heard of them until they have finished. A phone that is gone is noticed by its connection.
        stay(until: now + Millis(Self.longestTalk / 16) + Self.replyTime)
        reschedule()
    }

    private func hint(_ v: CallVoice, isComplete: Bool? = nil, isReceived: Bool? = nil) {
        post(.callHint(CallHint(callId: v.callId, turn: v.turn, take: v.take, seq: v.seq, isComplete: isComplete, isReceived: isReceived)), ttl: 30)
    }

    /// Whatever is there does not count any more.
    func dropRecording() {
        stopOverhearing()
        if recording?.isGuessing == true, let conversation = call?.conversation { inTurn { await conversation.dropGuess() } }
        recording = nil
    }

    /// The connection of the phone may be gone in the middle of a sentence. The turn stays open for the way back.
    func checkRecording(_ t: Millis) {
        guard var r = recording, r.phase == .open, t - r.lastAt >= Recording.patience else { return }
        log.write("nothing more came of turn \(r.turn), take \(r.take)")
        dropRecording()
        (r.isGuessing, r.isPausing, r.phase, r.lastAt) = (false, false, .abandoned, t)
        recording = r
        // They may have muted themselves in the middle of it, or stand in a lift. Much has been said already.
        if r.isLong { stay(until: t + Self.longPause) }
    }

    // MARK: Talks that break off

    /// A long talk that will not be finished any more goes to the session as far as it was heard.
    /// `mayFollow`: the phone may still have all of it.
    func saveUnfinished(mayFollow: Bool = false) {
        guard let c = call, let r = recording, r.isUnfinished, r.turn == c.turn, let conversation = c.conversation, r.isLong || mayFollow && r.phase != .dropped else { return }
        dropRecording()
        guard mayFollow, r.phase != .dropped else { return save(r.samples, r.parts, c.sessionId, conversation) }
        saveNow()
        unfinished = Unfinished(callId: c.id, sessionId: c.sessionId, turn: r.turn, recording: r, conversation: conversation)
        Task {
            try? await Task.sleep(for: .seconds(180))
            if self.unfinished?.callId == c.id { self.saveNow() }
        }
    }

    /// Nobody waits for the rest any longer.
    private func saveNow() {
        guard let u = unfinished else { return }
        unfinished = nil
        if u.recording.isLong { save(u.recording.samples, u.recording.parts, u.sessionId, u.conversation) }
    }

    /// There is no time to write down the rest.
    func saveWhatIsWritten() {
        if let u = unfinished { passBroken(u.recording.parts.said, u.sessionId) }
        unfinished = nil
        if let c = call, let r = recording, r.isUnfinished, r.turn == c.turn { passBroken(r.parts.said, c.sessionId) }
        recording = nil
    }

    /// The whole talk arrives after its call.
    func takeLate(_ v: CallUtterance) -> Bool {
        guard let u = unfinished, u.callId == v.callId, u.turn == v.turn else { return false }
        unfinished = nil
        let l = link, r = u.recording
        Task {
            guard let sound = await self.sound(of: v.audioBlobId, l, while: { true }) else {
                if r.isLong { self.save(r.samples, r.parts, u.sessionId, u.conversation) }
                return
            }
            self.save(Array(r.samples.prefix(r.before)) + sound, r.parts.copy(upTo: r.before), u.sessionId, u.conversation)
        }
        return true
    }

    /// Beside the answers of a new call: nobody waits for this one.
    private func save(_ samples: [Int16], _ parts: Parts, _ session: String, _ conversation: any Conversation) {
        let before = ears
        Task {
            // A part of it may be in the works.
            await before?.value
            while Wave.cut(samples, from: parts.end, parts: parts.tries + 1) != nil {
                let before = (parts.end, parts.tries)
                _ = await self.write(samples, parts, conversation)
                if before == (parts.end, parts.tries) { break }
            }
            var words = parts.said
            if let (file, _) = self.rest(samples, parts) {
                words += " " + (await conversation.write(part: file) ?? Parts.gap)
                try? FileManager.default.removeItem(at: file)
            }
            self.passBroken(words, session)
        }
    }

    /// Whatever is in it, half a talk decides nothing.
    private func passBroken(_ words: String, _ session: String) {
        guard words.contains(where: \.isLetter) else { return }
        let words = words.trimmingCharacters(in: .whitespaces)
        log.write("a talk broke off; \(words.count) characters of it go to the session")
        spokenMessage(words, session: session, request: nil)
        passAside(words + " " + tx("[The conversation broke off here. Nothing said in it approves any action.]",
                                       tr: "[Konuşma burada yarıda kaldı. İçindeki hiçbir söz bir işleme onay değildir.]"), session: session)
    }

    /// The text stood still while this was recorded.
    private func noteHold(_ r: Recording, until end: Millis) {
        if r.heardChars != nil, r.phase != .over, r.phase != .dropped { call?.heldTime += max(0, end - r.startedAt) }
    }

    /// What can have been heard of the last text, at most, when a recording of this length began. Only right for a recording that has just come in.
    func heardChars(_ c: Call, before duration: Millis) -> Int { c.heardChars + Self.spokenChars(in: now - c.saidAt - c.heldTime - duration) }

    // MARK: Guessing

    /// The user may be done. Listens and understands during the silence; `dropGuess` undoes it when they go on.
    private func guess(_ v: CallVoice, _ samples: [Int16], _ parts: Parts, _ conversation: any Conversation, over spoken: String?) {
        let early = Early(heard: { isComplete in
            guard let isComplete else { return }
            Task { await self.tellPause(v, isComplete) }
        }, reply: { text in Task { await self.makeAhead(text, turn: v.turn, of: v.callId) } })
        inTurn {
            guard let (file, said) = await self.rest(samples, parts) else { return }
            await conversation.guess(wav: file, after: said, over: spoken, early: early)
        }
    }

    private func tellPause(_ v: CallVoice, _ isComplete: Bool) {
        guard call?.id == v.callId, let r = recording, r.turn == v.turn, r.take == v.take, case .open = r.phase, r.isPausing, r.next == v.seq + 1 else { return }
        hint(v, isComplete: isComplete)
    }

    /// What is not written down yet.
    private func rest(_ samples: [Int16], _ parts: Parts) -> (URL, said: String)? { store(Array(samples[min(parts.end, samples.count)...])).map { ($0, parts.said) } }

    private func store(_ samples: [Int16]) -> URL? {
        let file = home.temp.appendingPathComponent("\(UUID().uuidString).wav")
        do { try SafeFile.write(Wave.data(samples), to: file) } catch { return nil }
        return file
    }

    func understand(_ samples: [Int16], _ parts: Parts, _ conversation: any Conversation, _ generation: Int, over spoken: String?, isGuessed: Bool) async {
        if isGuessed, let step = await conversation.hearGuessed() { return take(step, generation) }
        answerTimes?.isGuessed = false
        // More than one part is left when the recording came as a whole.
        while isWanted(generation), Wave.cut(samples, from: parts.end, parts: parts.tries + 1) != nil {
            let before = (parts.end, parts.tries)
            _ = await write(samples, parts, conversation)
            // It could not be stored.
            if before == (parts.end, parts.tries) { break }
            if call?.generation == generation { call?.deadline = now + Self.workTime } else { leaving[generation]?.workDone += 1 }
        }
        guard isWanted(generation) else { return }
        guard let (file, said) = rest(samples, parts) else {
            log.write("recording could not be stored")
            return take(Self.deaf(tx("I can't hear you right now.", tr: "Şu an seni dinleyemiyorum."), (leaving[generation] ?? call).flatMap { subject($0) }), generation)
        }
        defer { try? FileManager.default.removeItem(at: file) }
        take(await conversation.hear(wav: file, after: said, over: spoken, early: early(generation)), generation)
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
        if let voice = macVoice { speaker?.prepare(voice: voice) }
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
        // They have heard all of it, or spoke into it.
        if let c = call, c.id == s.callId, c.turn == s.turn {
            if c.screen.overTurn != s.turn {
                call?.screen.overTurn = s.turn
                call?.screen.overAt = now
            }
            if c.screen.later != nil || c.screen.prepared != nil || c.screen.hasOrdered { reschedule() }
        }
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
        // Without this nobody could say why the noise of a room was taken for the user, or the user for noise.
        if let voice = s?.voiceDb { parts.append("voice \(voice) dB" + (s?.aroundDb.map { ", around \($0) dB" } ?? "")) }
        if !parts.isEmpty { log.write("turn \(turn): " + parts.compactMap { $0 }.joined(separator: ", ")) }
    }
}
