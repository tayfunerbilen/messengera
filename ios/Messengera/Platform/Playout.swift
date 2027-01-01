import AVFoundation
import os

/// The sound of one text on its way to the loudspeaker. It holds a little back, so that nobody hears when a piece is late.
/// `render` runs on the audio thread, everything else on the queue of the owner.
final class Playout: Sendable {
    struct Config: Sendable {
        /// Seconds of sound that must be there before the text begins, and before it goes on after it ran dry.
        var start = 0.3
        var again = 0.5
    }
    struct Status: Sendable {
        /// Something of the text was heard.
        var hasBegun = false
        /// There is not enough sound to go on.
        var isDry = false
        /// Heard to the end.
        var isOver = false
    }

    static let rate = 24_000.0
    private static let fade = 192

    private struct Inside {
        var chunks: [[Float]] = []
        var count = 0
        /// The next sample to play, also as a place in `chunks`.
        var position = 0
        var chunk = 0
        var offset = 0
        var isComplete = false
        var isPlaying = false
        var hasBegun = false
        /// Silence after the text that is still to come.
        var tail: Int
        var gain: Float = 0
        var target: Float = 1
        var step: Float = 1 / Float(Playout.fade)
        var isHeld = false
        var heldAt = 0
        /// Samples of silence since the sound ran dry. Counts as a gap only when more of the text follows.
        var dry = 0
        var gaps = 0
        var gapSamples = 0
        var energy: Float = 0
        var metered = 0
    }
    private let inside: OSAllocatedUnfairLock<Inside>
    private let config: Config
    /// How much faster than recorded the sound is played. A second of it lasts less then.
    private let speed: Double

    /// `tail`: seconds of silence at the end, so that the last word is out of the loudspeaker before the microphone opens.
    init(speed: Double = 1, tail: Double = 0.12, _ config: Config = .init()) {
        self.speed = speed; self.config = config
        inside = OSAllocatedUnfairLock(uncheckedState: Inside(tail: Int(tail * speed * Self.rate)))
    }

    // MARK: Filling

    func add(_ b: AVAudioPCMBuffer) {
        guard let p = b.floatChannelData?[0], b.frameLength > 0 else { return }
        let new = Array(UnsafeBufferPointer(start: p, count: Int(b.frameLength)))
        inside.withLockUnchecked { $0.chunks.append(new); $0.count += new.count }
    }

    /// No more sound will come.
    func complete() { inside.withLockUnchecked { $0.isComplete = true } }

    /// Ends the text at this sample, or at once if that has been played already.
    func cut(at sample: Int) {
        inside.withLockUnchecked { s in
            var end = max(sample, min(s.count, s.position + Self.fade))
            s.count = end
            var kept: [[Float]] = []
            for c in s.chunks where end > 0 {
                kept.append(end < c.count ? Array(c[..<end]) : c)
                end -= c.count
            }
            // The last sample must not click.
            if var c = kept.popLast() {
                let n = min(Self.fade, c.count)
                for i in 0..<n { c[c.count - 1 - i] *= Float(i) / Float(n) }
                kept.append(c)
            }
            s.chunks = kept
            s.isComplete = true
        }
    }

    /// Samples that have arrived.
    var length: Int { inside.withLockUnchecked { $0.count } }
    /// Samples that were heard, up to now or to where the text is held.
    var played: Int { inside.withLockUnchecked { $0.isHeld ? $0.heldAt : $0.position } }

    // MARK: Giving way

    /// Quieter, while it is not certain that somebody speaks.
    func duck() { ramp(to: 0.3, seconds: 0.06) }
    func unduck() { ramp(to: 1, seconds: 0.25) }

    private func ramp(to gain: Float, seconds: Double) {
        inside.withLockUnchecked { s in
            guard !s.isHeld else { return }
            s.target = gain
            s.step = 1 / Float(seconds * Self.rate)
        }
    }

    /// Fades out and stays where it is.
    func hold() {
        inside.withLockUnchecked { s in
            s.isHeld = true
            s.heldAt = s.position
            s.target = 0
            s.step = 1 / Float(0.04 * Self.rate)
        }
    }

    /// Goes on from the last quiet moment, so that no word begins in its middle.
    func release() {
        inside.withLockUnchecked { s in
            guard s.isHeld else { return }
            s.isHeld = false
            s.gain = 0
            s.target = 1
            s.step = 1 / Float(0.1 * Self.rate)
            if s.heldAt < s.count { Self.rewind(&s, by: 0.6) }
        }
    }

    private static func rewind(_ s: inout Inside, by seconds: Double) {
        let window = Int(rate * 0.02), from = max(0, s.heldAt - Int(rate * seconds))
        guard s.heldAt - from >= window else { return }
        var samples: [Float] = [], start = 0
        for c in s.chunks {
            let a = max(from, start), b = min(s.heldAt, start + c.count)
            if a < b { samples += c[(a - start)..<(b - start)] }
            start += c.count
        }
        let place = stride(from: 0, through: samples.count - window, by: window / 2).min { a, b in
            func energy(_ i: Int) -> Float { samples[i..<i + window].reduce(0) { $0 + $1 * $1 } }
            return energy(a) < energy(b)
        }!
        s.position = from + place
        s.chunk = 0
        s.offset = s.position
        while s.chunk < s.chunks.count, s.offset >= s.chunks[s.chunk].count { s.offset -= s.chunks[s.chunk].count; s.chunk += 1 }
    }

    // MARK: Looking

    var status: Status {
        inside.withLockUnchecked { Status(hasBegun: $0.hasBegun, isDry: !$0.isPlaying && !$0.isHeld, isOver: $0.isComplete && $0.position >= $0.count && $0.tail <= 0) }
    }

    /// How often and how long the sound was missing in the middle of the text. `goesOn`: more of it follows from somewhere else.
    func gaps(goesOn: Bool = false) -> (count: Int, ms: Int) {
        inside.withLockUnchecked { s in
            let open = goesOn && s.dry > 0
            return (s.gaps + (open ? 1 : 0), Int(Double(s.gapSamples + (open ? s.dry : 0)) / Self.rate / speed * 1000))
        }
    }

    /// Loudness since the last question, from 0 to 1.
    func loudness() -> Float {
        let (energy, n) = inside.withLockUnchecked { s in
            defer { s.energy = 0; s.metered = 0 }
            return (s.energy, s.metered)
        }
        // A voice lies between -45 dB and -15 dB.
        return n == 0 ? 0 : min(1, max(0, (10 * log10(energy / Float(n) + 1e-9) + 45) / 30))
    }

    // MARK: Playing

    func render(_ out: UnsafeMutableBufferPointer<Float>) {
        out.update(repeating: 0)
        inside.withLockUnchecked { s in
            defer { s.metered += out.count }
            if s.isHeld, s.gain == 0 { return }
            if !s.isPlaying {
                guard fill(&s) else {
                    if s.isHeld { s.gain = 0 }
                    if s.hasBegun { s.dry += out.count }
                    return
                }
            }
            let there = s.count - s.position, n = min(there, out.count)
            copy(&s, n, to: out)
            if s.isComplete {
                s.tail -= out.count - n
            } else if there < out.count + Self.fade {
                // It ends here for now, so it must not end with a click.
                for i in 0..<min(Self.fade, n) { out[n - 1 - i] *= Float(i) / Float(min(Self.fade, n)) }
                s.isPlaying = false
                s.dry = out.count - n
            }
        }
    }

    /// Whether the text can begin or go on.
    private func fill(_ s: inout Inside) -> Bool {
        let there = s.count - s.position
        guard s.isComplete || Double(there) >= (s.hasBegun ? config.again : config.start) * speed * Self.rate else { return false }
        if s.hasBegun, there > Self.fade {
            s.gaps += 1
            s.gapSamples += s.dry
            s.dry = 0
        }
        if !s.isHeld {
            s.gain = 0
            s.target = s.target == 0 ? 1 : s.target
            s.step = 1 / Float(Self.fade)
        }
        s.isPlaying = true
        s.hasBegun = s.hasBegun || there > 0
        return true
    }

    private func copy(_ s: inout Inside, _ n: Int, to out: UnsafeMutableBufferPointer<Float>) {
        var done = 0
        while done < n, s.chunk < s.chunks.count {
            let m = min(n - done, s.chunks[s.chunk].count - s.offset)
            s.chunks[s.chunk].withUnsafeBufferPointer { c in
                for i in 0..<m {
                    if s.gain != s.target { s.gain = s.gain < s.target ? min(s.target, s.gain + s.step) : max(s.target, s.gain - s.step) }
                    let v = c[s.offset + i] * s.gain
                    s.energy += v * v
                    out[done + i] = v
                }
            }
            done += m
            s.offset += m
            s.position += m
            if s.offset == s.chunks[s.chunk].count { s.chunk += 1; s.offset = 0 }
        }
    }
}
