import EraCore
import Foundation
import os

/// Both directions of the sound of a call, without the engine: what is said, what is heard, and how one gives way to the other.
/// Everything runs on the queue `q`, only `render` on the audio thread.
final class CallSound: @unchecked Sendable {
    var onEvent: (AudioEvent) -> Void = { _ in }
    /// A text begins to be heard.
    var onSound: () -> Void = {}
    /// The speed at which the engine must play from now on.
    var onSpeed: (Double) -> Void = { _ in }
    /// Seconds until the loudspeaker plays what was rendered.
    var latency = 0.0

    /// One text, however many sources its sound comes from.
    private final class Text: @unchecked Sendable {
        let id: Int, text: String
        /// Characters of the whole text that were said before this one, which is the rest of it.
        var before = 0
        var source: any SpeechSource
        var playout: Playout
        /// How much of the text was said up to which sample.
        var marks: [(sample: Int, characters: Int)] = []
        var isFromMac: Bool
        /// The phone's own voice, which says the rest as soon as the sound of the Mac is over.
        var next: Text?
        var hasBegun = false
        var drySince: Double?
        /// The text is heard to the end, but somebody may just have begun to speak.
        var overSince: Double?

        init(id: Int, _ text: String, _ source: any SpeechSource, _ playout: Playout, isFromMac: Bool) {
            self.id = id; self.text = text; self.source = source; self.playout = playout; self.isFromMac = isFromMac
        }
    }

    private let q: DispatchQueue
    private let clock: () -> Double
    private let speed: () -> Double
    private let ownVoice: (String) -> any SpeechSource
    private let stage = OSAllocatedUnfairLock<Playout?>(uncheckedState: nil)

    private var text: Text?
    private var isOnHold = false
    private var recorder: UtteranceRecorder?
    /// The recorder waits for somebody to talk over the phone's own voice.
    private var isOverSpeech = false
    private var listensLive: CallTurn?
    /// Also across an interruption by the system: the Mac takes no recording twice.
    private var takes: (turn: CallTurn, count: Int)?
    /// Characters of the text of the Mac that had been heard when the user began to speak over it.
    private var heardChars: Int?
    /// The same for a text that was given up while it was held. Whoever is asked to say it again has still not heard the rest.
    private var unfinished: (turn: Int, chars: Int)?
    /// About the text of the Mac that is being said, also across an interruption by the system.
    private var stats: CallStats?
    /// When the user's last voice was heard, and how long it took to see that it was the last. Until the answer to it is heard.
    private var answered: (at: Double, silence: Double)?
    private var levelAt = -1.0
    /// Where the detector began to listen to a long answer, and the end of the last voice in it. In samples that it was given.
    private var watchedFrom: Int?
    private var voiceEnd = 0
    private let detector: (any SpeechDetecting)?
    /// Samples the detector was given: in all, when the recorder began, and those it has judged.
    private var given = 0, givenBefore = 0, judged = -1
    private var voiceAt = -1.0

    /// How long to wait for the sound of the Mac.
    static let patience = 4.0

    init(_ q: DispatchQueue, clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }, speed: @escaping () -> Double = { Voices.speed() },
         ownVoice: @escaping (String) -> any SpeechSource = { SpeechRenderer(format: EngineCallAudio.playFormat, text: $0) },
         detector: (any SpeechDetecting)? = nil) {
        self.q = q; self.clock = clock; self.speed = speed; self.ownVoice = ownVoice; self.detector = detector
        detector?.onResult = { [weak self] isVoice, end in
            q.async { self?.judged(isVoice, until: end) }
        }
        // Its first answer takes longest.
        give([Int16](repeating: 0, count: Wav.rate))
    }

    func render(_ out: UnsafeMutableBufferPointer<Float>) {
        guard let p = stage.withLockUnchecked({ $0 }) else { return out.update(repeating: 0) }
        p.render(out)
    }

    // MARK: Speaking

    var isSpeaking: Bool { text != nil }

    /// `turn`: set for a text of the Mac. `live`: the turn that an answer over this text belongs to, when the Mac listens along.
    func speak(id: Int, _ words: String, from feed: SpeechFeed?, hears: Bool, turn: CallTurn?, live: CallTurn?) {
        drop()
        if let turn {
            unfinished = nil
            if stats.map({ CallTurn(callId: $0.callId, turn: $0.turn) != turn }) ?? true {
                report()
                stats = CallStats(callId: turn.callId, turn: turn.turn)
            }
        } else {
            report()
        }
        let t: Text
        if let r = feed.flatMap({ FeedRenderer($0, on: q) }) {
            t = Text(id: id, words, r, Playout(speed: speed(), tail: 0.12 + latency), isFromMac: true)
        } else {
            t = own(id, words)
        }
        text = t
        begin(t)
        render(t)
        if hears { listenOverSpeech(live) }
    }

    private func own(_ id: Int, _ words: String) -> Text { Text(id: id, words, ownVoice(words), Playout(tail: 0.12 + latency), isFromMac: false) }

    private func begin(_ t: Text) {
        // The phone's own voice knows its speed by itself.
        onSpeed(t.isFromMac ? speed() : 1)
        stage.withLockUnchecked { $0 = t.playout }
        if isOnHold { t.playout.hold() }
    }

    private func render(_ t: Text) {
        t.source.start { [weak self, weak t] output in
            guard let self, let t else { return }
            self.q.async { self.rendered(output, for: t) }
        }
    }

    private func rendered(_ output: SpeechOutput, for t: Text) {
        guard text === t || text?.next === t else { return }
        switch output {
        case .audio(let b, let textEnd):
            t.playout.add(b.buffer)
            if let textEnd { t.marks.append((t.playout.length, textEnd)) }
        case .end: t.playout.complete()
        case .broken: sayTheRest(of: t)
        }
    }

    /// The sound of the Mac stopped or never came. The phone goes on with a voice of its own, but says nothing twice.
    private func sayTheRest(of t: Text) {
        guard text === t, t.next == nil else { return }
        guard t.isFromMac else {
            Log.call.error("the voice stopped rendering")
            return t.playout.complete()
        }
        Log.call.error("no sound from the Mac")
        t.source.cancel()
        let rest: String
        if let m = t.marks.last {
            t.playout.cut(at: m.sample)
            rest = String(t.text.dropFirst(m.characters)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if t.hasBegun {
            t.playout.complete()
            rest = Self.rest(of: t.text, after: Double(t.playout.length) / Playout.rate)
        } else {
            t.playout.cut(at: 0)
            rest = t.text
        }
        guard rest.contains(where: { $0.isLetter || $0.isNumber }) else { return t.playout.complete() }
        let n = own(t.id, rest)
        n.before = t.before + t.text.count - rest.count
        t.next = n
        render(n)
        // Nothing of the first one is left to wait for.
        if !t.hasBegun, t.marks.isEmpty { goOn(from: t) }
    }

    private func goOn(from t: Text) {
        guard let n = t.next else { return }
        count(t, goesOn: true)
        n.hasBegun = t.hasBegun
        text = n
        begin(n)
    }

    /// Where to go on when the Mac did not say how far its sound went: with the sentence that broke off. Heard twice is better than never, above all in a read-back.
    static func rest(of text: String, after seconds: Double) -> String {
        let said = Int(seconds * slowest)
        guard said < text.count else { return "" }
        let place = text.index(text.startIndex, offsetBy: said)
        var start = text.startIndex
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { _, r, _, stop in
            if r.lowerBound <= place { start = r.lowerBound } else { stop = true }
        }
        return text[start...].trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// Characters per second: every voice of the Mac is faster than the first and slower than the second.
    static let slowest = 11.0, fastest = 22.0

    /// What can have been heard, at most, when a recording of this length began.
    private func heardChars(_ t: Text, before ms: Int) -> Int {
        t.before + min(t.text.count, Int(max(0, Double(t.playout.played) / Playout.rate - Double(ms) / 1000) * Self.fastest))
    }

    /// Must run about every 20 ms.
    func tick() {
        guard let t = text else { return }
        let now = clock(), s = t.playout.status
        if s.hasBegun, !t.hasBegun {
            t.hasBegun = true
            onSound()
            if let answered, stats != nil {
                stats?.waitMs = Int((now - answered.at) * 1000)
                stats?.silenceMs = Int(answered.silence * 1000)
                self.answered = nil
            }
        }
        if !isOnHold, now - voiceAt >= 0.1 {
            voiceAt = now
            onEvent(.voice(t.playout.loudness()))
        }
        if s.isOver {
            if t.next != nil { return goOn(from: t) }
            guard !isOnHold else { return }
            // An answer that begins with the last word would lose its first sound in a new recording.
            let since = t.overSince ?? now
            t.overSince = since
            if isOverSpeech, recorder?.isUndecided == true, now - since < 0.6 { return }
            drop()
            report()
            return onEvent(.speechFinished(id: t.id))
        }
        guard s.isDry, t.next == nil else { return t.drySince = nil }
        let since = t.drySince ?? now
        t.drySince = since
        // A voice that is broken or still downloading never calls back; the call must go on.
        if now - since >= Self.patience { sayTheRest(of: t) }
    }

    func resume(hears: Bool, live: CallTurn?) {
        guard let t = text, isOnHold else { return }
        cancelRecording()
        isOnHold = false
        // What was heard was no answer, so nothing answers it.
        answered = nil
        stats?.falseHolds += 1
        t.playout.release()
        if hears { listenOverSpeech(live) }
    }

    /// The text is not wanted any more.
    func stopSpeech() { drop(); report() }
    /// The system took the sound away. The same text may be said again afterwards.
    /// Whoever has talked for long has the end of an answer here: it goes to the Mac as it is. A short one is said again, because
    /// "Yes, but first…" cut after "Yes" would be an approval.
    func interrupt() {
        if let spoken = recorder?.spoken, spoken >= Self.kept, let words = lastWords() { heard(words) }
        drop()
    }
    /// Seconds. From here on the Mac takes it for a long talk, in which nothing is decided in passing.
    private static let kept = 31.0
    /// The call is over.
    func end() { drop(); report(); answered = nil }

    private func drop() {
        cancelRecording()
        if isOnHold, let stats, let heardChars { unfinished = (listensLive?.turn ?? stats.turn, heardChars) }
        isOnHold = false
        guard let t = text else { return }
        t.source.cancel()
        t.next?.source.cancel()
        count(t)
        text = nil
        stage.withLockUnchecked { $0 = nil }
        // Whoever moves with the voice falls silent with it.
        onEvent(.voice(0))
    }

    private func count(_ t: Text, goesOn: Bool = false) {
        let g = t.playout.gaps(goesOn: goesOn)
        stats?.gaps += g.count
        stats?.gapMs += g.ms
    }

    private func report() {
        if let stats { onEvent(.heard(stats)) }
        stats = nil
    }

    // MARK: Listening

    func listen(noSpeechSeconds: Double, live: CallTurn?) {
        cancelRecording()
        answered = nil
        recorder = UtteranceRecorder(.init(noSpeech: noSpeechSeconds), take: take(live, interrupts: nil))
    }

    private func listenOverSpeech(_ live: CallTurn?) {
        recorder = UtteranceRecorder(isDetectorAwake ? .overSpeechDetected : .overSpeech, take: take(live, interrupts: true))
        // One text without it tells more than ten with it.
        if stats != nil, stats?.tellsVoices != false { stats?.tellsVoices = isDetectorAwake }
        givenBefore = given
        isOverSpeech = true
        listensLive = live
    }

    /// Until it has said something, and when iOS stops it, loudness alone must do.
    private var isDetectorAwake: Bool { judged >= 0 && given - judged < Wav.rate }

    private func give(_ samples: [Int16]) {
        guard let detector else { return }
        given += samples.count
        detector.add(samples)
    }

    /// The noise of a street can be as loud as a voice, and would keep the recording going when they have long finished.
    private func endNoise() {
        guard !isOverSpeech || isOnHold, let r = recorder, r.spoken >= Self.watched else { return watchedFrom = nil }
        if watchedFrom == nil { watchedFrom = given; voiceEnd = given }
        guard isDetectorAwake, judged - voiceEnd >= Self.voiceless, let o = recorder?.stop() else { return }
        watchedFrom = nil
        heard(o)
    }
    /// Seconds of an answer after which the detector listens too.
    private static let watched = 45.0
    /// Samples. Longer than anybody stops to think while something else is as loud as they are.
    private static let voiceless = Wav.rate * 20

    private func judged(_ isVoice: Bool, until end: Int) {
        judged = max(judged, end)
        if isVoice { voiceEnd = max(voiceEnd, end) }
        if isOverSpeech, !isOnHold, let r = recorder, !r.needsDetector, !r.isUndecided, isDetectorAwake { return listenOverSpeech(listensLive) }
        // Half a second is judged at a time, and it may still be full of the user's last answer.
        guard isVoice, isOverSpeech, !isOnHold, end - givenBefore >= Wav.rate * 3 / 10 else { return }
        recorder?.detected(until: end - givenBefore)
    }

    private func take(_ turn: CallTurn?, interrupts: Bool?) -> LiveTake? {
        guard let turn else { return nil }
        if takes?.turn != turn { takes = (turn, 0) }
        return LiveTake(turn, number: takes!.count + 1, interrupts: interrupts)
    }

    func stopListening() { cancelRecording() }

    private func cancelRecording() {
        if let p = recorder?.cancel() { onEvent(.piece(withHeard(p))) }
        recorder = nil
        isOverSpeech = false
    }

    /// Ends the recording. Nil when nothing was said.
    func lastWords() -> UtteranceRecorder.Output? {
        guard !isOverSpeech || isOnHold, case .utterance(let d, let ms, let last)? = recorder?.stop() else { return nil }
        recorder = nil
        return .utterance(d, durationMs: ms, last: last.map(withHeard))
    }

    /// From here on nothing is heard, so what has just begun will not end by itself.
    func mute() {
        guard isOverSpeech, !isOnHold, recorder?.isUndecided == true else { return }
        text?.playout.unduck()
        listenOverSpeech(listensLive)
    }

    /// The same number in every piece.
    private func withHeard(_ p: CallVoice) -> CallVoice {
        // A text of the phone itself is no text of the Mac.
        if p.seq == 0, p.interrupts == true { heardChars = stats == nil ? nil : text.map { heardChars($0, before: p.durationMs) } }
        var p = p
        p.heardChars = (p.interrupts == true ? heardChars : nil) ?? unfinished.flatMap { $0.turn == p.turn ? $0.chars : nil }
        return p
    }

    func hint(_ h: CallHint) {
        if let o = recorder?.hint(h) { heard(o) }
    }

    /// The microphone is off for so many samples. Many say what they have to say and mute themselves against the noise around them: that is the end of it.
    /// Before anything was said nobody is hurried.
    func hearNothing(_ count: Int) {
        guard count > 0, recorder?.isInSpeech == true else { return }
        recorder?.addSilence(count).forEach(heard)
    }

    func hear(_ samples: [Int16]) {
        guard recorder != nil, !samples.isEmpty else { return }
        let now = clock()
        if !isOverSpeech || isOnHold, now - levelAt >= 0.05 {
            levelAt = now
            // -55 dB is a quiet room, -15 dB a close voice.
            onEvent(.level(Float(min(1, max(0, (UtteranceRecorder.level(samples[...]) + 55) / 40)))))
        }
        if isOverSpeech, !isOnHold {
            give(samples)
            if recorder?.needsDetector == true, !isDetectorAwake {
                Log.call.error("the voice detector went silent")
                recorder?.goOnWithoutDetector()
                if stats != nil { stats?.tellsVoices = false }
            }
        }
        if watchedFrom != nil { give(samples) }
        recorder?.add(samples).forEach(heard)
        endNoise()
    }

    private func heard(_ o: UtteranceRecorder.Output) {
        switch o {
        case .attention: text?.playout.duck()
        case .calm: text?.playout.unduck()
        case .speechStarted:
            guard isOverSpeech else { return onEvent(.speechStarted) }
            guard let text else { return }
            isOnHold = true
            // Follows with the first piece.
            heardChars = nil
            text.playout.hold()
            stats?.holds += 1
            onEvent(.cutIn(id: text.id))
        case .piece(let p):
            if p.seq == 0 { takes?.count = p.take }
            onEvent(.piece(withHeard(p)))
        case .utterance(let d, let ms, let last):
            let quiet = recorder?.quiet ?? 0
            answered = (clock() - quiet, quiet)
            recorder = nil
            isOverSpeech = false
            onEvent(.utterance(d, durationMs: ms, last: last.map(withHeard)))
        case .silence:
            if isOverSpeech, !isOnHold { return listenOverSpeech(listensLive) }
            recorder = nil
            isOverSpeech = false
            onEvent(.silence)
        }
    }
}
