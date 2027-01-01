import EraCore
import Foundation

/// What became of a recording that went out while it was being spoken. Until the Mac has all of it, it may have to be sent again as a whole.
@MainActor
final class LiveAnswer {
    enum State: Equatable {
        case open
        /// The Mac has all of it.
        case received
        /// The Mac misses something.
        case refused
        /// Nobody waits for it any more: the Mac has gone on, or the call is over.
        case over
    }
    struct Recording {
        var wav: Data
        var durationMs: Int
        var interrupts: Bool?
    }

    let turn: CallTurn, take: Int, heardChars: Int?
    /// What the relay does not have yet can be taken back under this name.
    var group: String { "\(turn.callId) \(turn.turn) \(take)" }
    /// Ends the take without an answer, whatever the Mac has of it.
    var cancellation: CallVoice?
    private(set) var state = State.open
    /// Kept until the Mac goes on.
    var recording: Recording?
    var isUploaded = false
    private let (changes, change) = AsyncStream.makeStream(of: Void.self)

    init(_ v: CallVoice) { turn = CallTurn(callId: v.callId, turn: v.turn); take = v.take; heardChars = v.heardChars }

    func has(_ v: CallVoice) -> Bool { turn == CallTurn(callId: v.callId, turn: v.turn) && take == v.take }
    func has(_ h: CallHint) -> Bool { turn == CallTurn(callId: h.callId, turn: h.turn) && take == h.take }

    func settle(_ s: State) {
        guard state != .over else { return }
        state = s
        change.finish()
    }

    /// False when the recording must be sent as a whole.
    func arrives(within seconds: Double) async -> Bool {
        if state == .open {
            let timeout = Task { [change] in try? await Task.sleep(for: .seconds(seconds)); change.finish() }
            for await _ in changes {}
            timeout.cancel()
        }
        return state == .received || state == .over
    }
}
