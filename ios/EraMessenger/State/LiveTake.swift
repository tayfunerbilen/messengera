import EraCore
import Foundation

/// The text of the Mac that an answer belongs to.
struct CallTurn: Hashable, Sendable {
    var callId: String
    var turn: Int
}

/// Cuts a recording into the pieces that go out while the user is still speaking.
struct LiveTake {
    /// About 200 ms.
    static let length = Wav.rate / 5

    private let turn: CallTurn, number: Int
    /// The same in every piece.
    private let interrupts: Bool?
    private let encoder: VoiceEncoder
    private var from = 0
    /// Everything before this sample is out.
    private(set) var sent = 0
    private(set) var hasBegun = false
    private var isOver = false
    private var seq = 0
    /// The newest pause, as long as nothing was said since.
    private var pause: Int?

    /// Nil when this system cannot encode.
    init?(_ turn: CallTurn, number: Int, interrupts: Bool?) {
        guard let e = VoiceEncoder(rate: VoiceCodec.micRate) else { return nil }
        self.turn = turn; self.number = number; self.interrupts = interrupts; encoder = e
    }

    mutating func begin(at sample: Int) { from = sample; sent = sample; hasBegun = true }

    /// Everything that is not out yet. Nil before the user has begun.
    mutating func piece(_ samples: ArraySlice<Int16>, isPause: Bool) -> CallVoice? {
        guard hasBegun, !isOver else { return nil }
        pause = isPause ? seq : nil
        return next(encode(samples), isPause: isPause)
    }

    /// `isPaused`: nothing was said since the last piece, and the Mac may use what it has understood.
    mutating func finish(_ samples: ArraySlice<Int16>, isPaused: Bool) -> CallVoice? {
        guard hasBegun, !isOver else { return nil }
        isOver = true
        return next(isPaused && pause != nil ? Data() : encode(samples, isLast: true), isLast: true)
    }

    mutating func cancel() -> CallVoice? {
        guard hasBegun, !isOver else { return nil }
        isOver = true
        return next(Data(), isLast: true, isCancelled: true)
    }

    func isAbout(_ h: CallHint) -> Bool { h.callId == turn.callId && h.turn == turn.turn && h.take == number && h.seq == pause }

    private mutating func encode(_ samples: ArraySlice<Int16>, isLast: Bool = false) -> Data {
        let new = samples[min(sent, samples.endIndex)...]
        sent = samples.endIndex
        return encoder.encode(new.withUnsafeBytes { Data($0) }, isLast: isLast)
    }

    private mutating func next(_ audio: Data, isPause: Bool = false, isLast: Bool = false, isCancelled: Bool? = nil) -> CallVoice {
        defer { seq += 1 }
        return CallVoice(callId: turn.callId, turn: turn.turn, take: number, seq: seq, audio: audio, isPause: isPause, isLast: isLast,
                         durationMs: (sent - from) * 1000 / Wav.rate, interrupts: interrupts, isCancelled: isCancelled)
    }
}
