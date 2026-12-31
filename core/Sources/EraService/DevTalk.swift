import EraCore
import EraVoice
import Foundation

/// A recording as a phone would send it: it knows where the voice is, because it has seen all of it.
struct DevRecording: Sendable {
    static let frame = 320
    let samples: [Int16]
    /// 20 ms each.
    let isVoice: [Bool]
    /// Number of the frame behind the last voice.
    let voiceEnd: Int

    init(wav: Data) {
        // afconvert puts a filler before the sound.
        let start = wav.range(of: Data("data".utf8)).map { $0.upperBound + 4 } ?? wav.count
        samples = stride(from: start, to: wav.count - 1, by: 2).map { Int16(bitPattern: UInt16(wav[$0]) | UInt16(wav[$0 + 1]) << 8) }
        let samples = samples
        let levels = stride(from: 0, to: samples.count - Self.frame + 1, by: Self.frame).map { i in
            (samples[i..<(i + Self.frame)].reduce(0.0) { $0 + pow(Double($1) / 32768, 2) } / Double(Self.frame)).squareRoot()
        }
        let sorted = levels.sorted()
        let quiet = sorted.isEmpty ? 0 : sorted[sorted.count / 20], loud = sorted.isEmpty ? 1 : sorted[sorted.count * 9 / 10]
        let edge = max(0.003, quiet + (loud - quiet) * 0.12)
        var voice = levels.map { $0 > edge }
        // A click is no voice.
        for i in voice.indices where voice[i] && !(i > 0 && voice[i - 1]) && !(i + 1 < voice.count && voice[i + 1]) { voice[i] = false }
        isVoice = voice
        voiceEnd = (voice.lastIndex(of: true) ?? -1) + 1
    }
}

/// When the sound of one text would be heard, with the buffer of a phone: it starts with 0.3 s, and after a gap with 0.5 s.
struct DevPlayout: Sendable {
    let turn: Int
    var startedAt: Date?
    var gaps = 0
    var gapTime = 0.0
    var isComplete = false
    private var waiting = 0.0
    private(set) var until = Date.distantPast

    init(turn: Int) { self.turn = turn }

    /// The text is read by the phone itself.
    mutating func readAloud(_ text: String, _ now: Date) { startedAt = now; until = now + Double(text.count) / 15; isComplete = true }

    mutating func add(_ audio: Data, isLast: Bool, _ now: Date) {
        var i = 0, packets = 0
        let bytes = [UInt8](audio)
        while i + 2 <= bytes.count { i += 2 + Int(bytes[i]) + Int(bytes[i + 1]) << 8; packets += 1 }
        waiting += Double(packets) * 0.02
        isComplete = isComplete || isLast
        if startedAt == nil {
            guard waiting >= 0.3 || isLast else { return }
            startedAt = now; until = now + waiting; waiting = 0
        } else if now <= until { until += waiting; waiting = 0 } else if waiting > 0, waiting >= 0.5 || isLast {
            gaps += 1; gapTime += now.timeIntervalSince(until)
            until = now + waiting; waiting = 0
        }
    }
}

/// One answer on its way.
private struct DevTake {
    let recording: DevRecording
    let call: String, turn: Int, take: Int
    let isLive, over: Bool
    let first: Int
    let encoder = VoiceEncoder(rate: VoiceCodec.micRate)!
    var seq = 0
    var sentTo: Int
    var isSpoilt = false

    func bytes(_ from: Int, _ to: Int) -> Data {
        let n = DevRecording.frame, s = recording.samples
        return (from..<max(from, to)).reduce(into: Data()) { d, f in
            let part = (f + 1) * n <= s.count ? Array(s[(f * n)..<((f + 1) * n)]) : [Int16](repeating: 0, count: n)
            part.withUnsafeBytes { d.append(contentsOf: $0) }
        }
    }

    mutating func next(_ to: Int, isPause: Bool, isLast: Bool) -> CallVoice? {
        defer { seq += 1; sentTo = to }
        guard isLive, !isSpoilt else { return nil }
        let audio = to > sentTo ? encoder.encode(bytes(sentTo, to), isLast: isLast) : Data()
        return CallVoice(callId: call, turn: turn, take: take, seq: seq, audio: audio, isPause: isPause, isLast: isLast, durationMs: (to - first) * 20, interrupts: over ? true : nil)
    }
}

extension DevPhone {
    private func sendPiece(_ t: inout DevTake, _ to: Int, isPause: Bool = false, isLast: Bool = false) async throws {
        if let v = t.next(to, isPause: isPause, isLast: isLast) { try await send(.callAudio(v)) }
    }

    private func sendWhole(_ t: DevTake, _ to: Int) async throws {
        guard let client else { throw EraFailure("not connected") }
        let samples = t.bytes(t.first, to).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        let blob = try await client.upload(samples.count > 16_000 * 90 ? VoiceCodec.packed(samples) ?? Wave.data(samples) : Wave.data(samples))
        try await send(.callUtterance(CallUtterance(callId: t.call, turn: t.turn, audioBlobId: blob, durationMs: (to - t.first) * 20, interrupts: t.over ? true : nil)))
    }

    /// Speaks a recording in real time, by the rules of docs/PROTOCOL.md section 6, "Listening along", and waits for the first sound of the answer.
    func talk(_ wav: Data, over: Bool, live: Bool) async throws -> [String: JSONValue] {
        let r = DevRecording(wav: wav)
        guard r.voiceEnd > 0 else { throw EraFailure("no voice in the recording") }
        while lastSay == nil { try await Task.sleep(for: .milliseconds(20)) }
        // People answer when the question is over.
        if !over { while let p = playout, !p.isComplete || p.until > Date() { try await Task.sleep(for: .milliseconds(20)) }; try await Task.sleep(for: .milliseconds(300)) }
        // Nobody listens while somebody looks.
        while lastSay?.goesOn == true { try await Task.sleep(for: .milliseconds(20)) }
        if !over { while let p = playout, !p.isComplete || p.until > Date() { try await Task.sleep(for: .milliseconds(20)) } }
        guard let call = callId, let say = lastSay else { throw EraFailure("no call") }
        let isLive = live && say.listensLive == true
        take = say.turn == takeTurn ? take + 1 : 1
        takeTurn = say.turn
        hints = []
        let first = max(0, (r.isVoice.firstIndex(of: true) ?? 0) - 17)
        var t = DevTake(recording: r, call: call, turn: say.turn, take: take, isLive: isLive, over: over, first: first, sentTo: first)
        let began = Date()
        var i = first, isPausing = false, silence = 0, hintsUsed = "none", breaks = 0
        while true {
            i += 1
            // In step with the clock, however long the sending takes.
            let due = began + Double(i - first) * 0.02
            if due > Date() { try await Task.sleep(for: .seconds(due.timeIntervalSinceNow)) }
            t.isSpoilt = t.isSpoilt || hints.contains { $0.isReceived == false }
            if i - 1 < r.isVoice.count, r.isVoice[i - 1] {
                if silence >= 25 { breaks += 1 }
                silence = 0; isPausing = false
            } else { silence += 1 }
            // 0.2 s of voice count as speech.
            if t.seq == 0, i - first >= 27 || silence > 0 && i > first + 20 { try await sendPiece(&t, i) }
            guard t.seq > 0 else { continue }
            if silence == 8 || silence > 8 && !isPausing && t.sentTo < i { try await sendPiece(&t, i, isPause: true); isPausing = true } else if silence < 8, i - t.sentTo >= 10 { try await sendPiece(&t, i) }
            let hint = isPausing ? hints.last { $0.seq == t.seq - 1 && $0.isComplete != nil }?.isComplete : nil
            // Who has talked for long gets more time to think.
            let spoken = i - silence - first, more = spoken < 300 ? (0, 35, 0) : spoken < 750 ? (35, 60, 50) : spoken < 2250 ? (60, 100, 90) : (100, 175, 150)
            if silence >= (hint == true ? 25 + more.0 : hint == false ? 75 + more.1 : (isLive ? 60 : 45) + more.2) {
                hintsUsed = hint.map { $0 ? "complete" : "open" } ?? "none"
                break
            }
        }
        // More voice after this point: the user was cut off.
        let isCutOff = i < r.voiceEnd
        let voiceEnd = began + Double(i - silence - first) * 0.02
        let endedAt = Date()
        if isLive { try await sendPiece(&t, isPausing ? t.sentTo : i, isLast: true) }
        var isWhole = !isLive || t.isSpoilt
        if isWhole { try await sendWhole(t, i) }
        let limit = Date() + 60
        while !(lastSay.map { $0.turn > say.turn } ?? true) || playout?.startedAt == nil {
            guard callId != nil, Date() < limit else { throw EraFailure("no answer") }
            if !isWhole, Date().timeIntervalSince(endedAt) > 3, !hints.contains(where: { $0.isReceived == true }) { isWhole = true; try await sendWhole(t, i) }
            try await Task.sleep(for: .milliseconds(5))
        }
        guard let answer = lastSay, let sound = playout?.startedAt else { throw EraFailure("no answer") }
        func ms(_ t: Date) -> JSONValue { .int(Int64(t.timeIntervalSince(voiceEnd) * 1000)) }
        answered = (Int(sound.timeIntervalSince(voiceEnd) * 1000), Int(endedAt.timeIntervalSince(voiceEnd) * 1000))
        return ["voiceEndAt": .int(Int64(voiceEnd.timeIntervalSince1970 * 1000)), "waitMs": ms(sound), "silenceMs": ms(endedAt), "sayMs": ms(saidAt), "hint": .string(hintsUsed), "cutOff": .bool(isCutOff), "live": .bool(isLive && !isWhole), "pauses": .int(Int64(breaks)),
                "heard": .string(answer.heard ?? ""), "text": .string(answer.text), "expects": .string(answer.expects.rawValue)]
    }

    /// Waits until the last text would have been heard, tells the Mac how it went, and returns the gaps.
    func listenToTheEnd() async throws -> [String: JSONValue] {
        while let p = playout, !p.isComplete || p.until > Date() { try await Task.sleep(for: .milliseconds(20)) }
        guard let p = playout, let call = lastSay?.callId else { return [:] }
        try? await send(.callStats(CallStats(callId: call, turn: p.turn, waitMs: answered?.wait, silenceMs: answered?.silence, gaps: p.gaps, gapMs: Int(p.gapTime * 1000))))
        answered = nil
        return ["gaps": .int(Int64(p.gaps)), "gapMs": .int(Int64(p.gapTime * 1000)), "soundMs": .int(Int64(p.until.timeIntervalSince(p.startedAt ?? p.until) * 1000))]
    }
}
