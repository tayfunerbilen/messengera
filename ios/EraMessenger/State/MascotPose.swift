import Foundation

/// What the mascot of the app is doing.
enum MascotMood: Hashable, Sendable, CaseIterable {
    case idle, calling, talking, listening, thinking, working, happy, sad
}

/// Everything about the mascot that can move, in units of its icon, which is 1024 wide. At rest it looks exactly like the icon:
/// a bubble with three bars of a voice in it, which are also two eyes and a nose.
struct MascotPose: Equatable, Sendable {
    /// Where the face is turned, in radians.
    var yaw = 0.0, pitch = 0.0
    /// The heights of the three.
    var left = Self.eye, nose = Self.noseHeight, right = Self.eye
    /// How far each of them has hopped.
    var leftHop = 0.0, noseHop = 0.0, rightHop = 0.0
    /// The eyes go from bars at 0 to arcs at 1.
    var smile = 0.0
    /// Degrees, turned about the foot.
    var lean = 0.0
    var y = 0.0
    /// Above 0 it is flat and wide, below 0 high and narrow.
    var squash = 0.0

    static let eye = 160.0, noseHeight = 312.0

    private static let all: [WritableKeyPath<MascotPose, Double> & Sendable] = [\.yaw, \.pitch, \.left, \.nose, \.right, \.leftHop, \.noseHop, \.rightHop, \.smile, \.lean, \.y, \.squash]

    /// `share` may go a little past 1.
    static func between(_ a: MascotPose, _ b: MascotPose, _ share: Double) -> MascotPose {
        var out = b
        for k in all { out[keyPath: k] = a[keyPath: k] + (b[keyPath: k] - a[keyPath: k]) * share }
        out.smile = min(1, max(0, out.smile))
        return out
    }
}

// MARK: How each mood moves

extension MascotPose {
    /// `time`: seconds since the mood began. `loudness`: of the voice that is heard, from 0 to 1.
    init(_ mood: MascotMood, at time: Double, loudness: Double = 0) {
        let t = max(0, time)
        squash = 0.010 * sin(t * 2 * .pi / 3.4)
        switch mood {
        case .idle: idle(t)
        case .calling: ring(t)
        case .talking: talk(t, loudness)
        case .listening: listen(t, loudness)
        case .thinking: think(t)
        case .working: work(t)
        case .happy: rejoice(t)
        case .sad:
            lean = -4; pitch = 0.24; yaw = -0.08
            left = 112; right = 112; nose = 250
            shut(Ease.blink(t.truncatingRemainder(dividingBy: 4.2), [1.6]))
        }
    }

    /// Without movement, for whoever does not want any.
    static func still(_ mood: MascotMood) -> MascotPose {
        var p = MascotPose()
        switch mood {
        case .idle, .calling, .working: break
        case .talking: p.left = 236; p.nose = 372; p.right = 236
        case .listening: p = MascotPose(.listening, at: 0)
        case .thinking: p.left = 88; p.nose = 88; p.right = 88
        case .happy: p.smile = 1; p.nose = 196
        case .sad: p = MascotPose(.sad, at: 0)
        }
        p.squash = 0
        return p
    }

    private mutating func shut(_ share: Double) {
        left += (26 - left) * share
        right += (26 - right) * share
    }

    /// Looks around and blinks, with long pauses in between.
    private mutating func idle(_ t: Double) {
        let t = t.truncatingRemainder(dividingBy: 9)
        yaw = Ease.track(t, [(0, 0), (1.6, -0.33), (2.6, 0.35), (3.8, 0)])
        pitch = Ease.track(t, [(0, 0), (1.6, -0.04), (2.6, 0.10), (3.8, 0)])
        lean = Ease.track(t, [(0, 0), (1.65, -3), (2.65, 3.5), (3.85, 0)], in: 0.5)
        shut(Ease.blink(t, [0.7, 2.58, 4.6, 7.2, 7.5]))
    }

    static let ringEvery = 1.5

    /// Shakes and pauses, as a phone does.
    private mutating func ring(_ t: Double) {
        let c = t.truncatingRemainder(dividingBy: Self.ringEvery), on = Ease.inOut(c / 0.10) * (1 - Ease.inOut((c - 0.85) / 0.18))
        lean = 8.5 * on * sin(c * 2 * .pi * 7.5)
        y = -26 * on
        left += 44 * on; right += 44 * on; nose += 12 * on
        squash -= 0.03 * on
        shut(Ease.blink(c, [1.2]))
    }

    /// The face is the voice, each of the three another band of it. Between two sentences it is a face again.
    private mutating func talk(_ t: Double, _ loudness: Double) {
        let on = min(1, loudness * 2.5), loud = 0.35 + 0.65 * loudness
        func band(_ a: Double, _ b: Double, _ c: Double) -> Double { 0.5 + 0.5 * sin(t * a + c) * cos(t * b + 2 * c) }
        left += (104 + 178 * loud * band(17, 6.1, 0.3) - left) * on
        right += (104 + 178 * loud * band(15, 7.3, 1.9) - right) * on
        nose += (150 + 236 * loud * band(13, 5.2, 4) - nose) * on
        y = -10 * loudness
        lean = 2.2 * sin(t * 2.6)
        yaw = 0.09 * sin(t * 1.9)
        shut(Ease.blink(t.truncatingRemainder(dividingBy: 3.7), [2.9]) * (1 - on))
    }

    /// Bends its head to whoever speaks, and nods now and then.
    private mutating func listen(_ t: Double, _ loudness: Double) {
        let c = t.truncatingRemainder(dividingBy: 5.2)
        func nod(_ at: Double, _ depth: Double) -> Double { depth * (Ease.inOut((c - at) / 0.16) - Ease.inOut((c - at - 0.2) / 0.22)) }
        lean = 9
        yaw = 0.24
        pitch = 0.05 + nod(2.25, 0.20) + nod(2.75, 0.16)
        left = 190 + 44 * loudness; right = left; nose = 262 + 70 * loudness
        shut(Ease.blink(c, [1.1, 3.6]))
    }

    /// The three become the dots of somebody who is writing.
    private mutating func think(_ t: Double) {
        func hop(_ late: Double) -> Double {
            let c = (t - late).truncatingRemainder(dividingBy: 1.05)
            return c < 0 || c > 0.5 ? 0 : -58 * sin(c / 0.5 * .pi)
        }
        left = 88; nose = 88; right = 88
        leftHop = hop(0.10); noseHop = hop(0.25); rightHop = hop(0.40)
        lean = -2 + 1.5 * sin(t * 2)
    }

    /// Reads line by line.
    private mutating func work(_ t: Double) {
        let line = 1.5, c = t.truncatingRemainder(dividingBy: line), n = Int(t / line) % 3
        yaw = -0.32 + 0.64 * Ease.inOut(c / 1.15) - 0.64 * Ease.inOut((c - 1.2) / 0.24)
        let row = Double(n) + (n == 2 ? -2 : 1) * Ease.inOut((c - 1.2) / 0.24)
        pitch = -0.05 + 0.09 * row
        left = 150; right = 150; nose = 280
        shut(n == 2 ? Ease.blink(c, [1.2]) : 0)
    }

    /// Two jumps for joy, the second one smaller, and then a smile that stays. A call that was hung up shows half a second of it: time for the first one.
    private mutating func rejoice(_ t: Double) {
        func jump(_ at: Double, _ height: Double) {
            let x = t - at, air = 0.32
            if x < -0.10 || x > air + 0.5 { return }
            if x < 0 {
                squash += 0.09 * Ease.inOut((x + 0.10) / 0.10)
            } else if x < air {
                let u = x / air
                y -= height * 4 * u * (1 - u)
                squash += 0.09 * (1 - Ease.inOut(u / 0.18)) - 0.07 * sin(u * .pi)
            } else {
                squash += 0.10 * exp((air - x) * 11) * cos((x - air) * 24)
            }
        }
        jump(0.12, 110)
        jump(0.60, 52)
        smile = 1
        nose = 196
        lean = t < 0.12 ? 0 : 5 * sin((t - 0.12) * 4.6) * exp((0.12 - t) * 0.9)
    }
}

enum Ease {
    static func inOut(_ x: Double) -> Double { let x = min(1, max(0, x)); return x * x * x * (x * (x * 6 - 15) + 10) }

    /// Goes a little past the goal and settles, like something with weight.
    static func spring(_ x: Double) -> Double { x <= 0 ? 0 : 1 - exp(-9 * x) * (cos(11 * x) + 9 / 11 * sin(11 * x)) }

    /// Stays at a value and goes over to the next one quickly, as eyes do.
    static func track(_ t: Double, _ points: [(at: Double, value: Double)], in seconds: Double = 0.24) -> Double {
        points.dropFirst().reduce(points[0].value) { $0 + ($1.value - $0) * inOut((t - $1.at) / seconds) }
    }

    /// 0 open, 1 shut.
    static func blink(_ t: Double, _ times: [Double]) -> Double {
        times.map { at in let x = t - at; return x < 0 || x > 0.24 ? 0 : x < 0.08 ? inOut(x / 0.08) : 1 - inOut((x - 0.08) / 0.16) }.max() ?? 0
    }
}

// MARK: From one mood to the next

/// Remembers what the mascot did, so that it goes over from there. No state of a view: it is asked anew for every picture.
@MainActor
final class MascotMotion {
    private var mood: MascotMood?
    private var since = 0.0
    private var from: MascotPose?
    private var shown = MascotPose()
    private var shownAt = 0.0
    private var loudness = 0.0
    /// When the present ringing began and until when it was shown. The rings of the one before still run out.
    private var rang: ClosedRange<Double>?
    private var fading: ClosedRange<Double>?

    static let change = 0.92, ringLasts = 1.15

    func pose(_ new: MascotMood, at now: Double, loudness heard: Double) -> MascotPose {
        if new != mood {
            from = mood == nil ? nil : shown
            mood = new
            since = now
            if new == .calling { (fading, rang) = (rang, nil) }
        }
        let passed = min(0.1, max(0, now - shownAt))
        // Up at once with a voice, down more slowly.
        loudness += (heard - loudness) * (1 - exp(-passed / (heard > loudness ? 0.05 : 0.14)))
        var p = MascotPose(new, at: now - since, loudness: loudness)
        if let start = from {
            if now - since < Self.change { p = .between(start, p, Ease.spring((now - since) / 0.48)) } else { from = nil }
        }
        if new == .calling { rang = since...max(now, since) }
        shown = p
        shownAt = now
        return p
    }

    /// The age of every ring that is on its way, from 0 to 1.
    func rings(at now: Double) -> [Double] {
        [fading, rang].compactMap { $0 }.filter { now - $0.upperBound < Self.ringLasts }.flatMap { rang in
            let first = Int(max(0, now - rang.lowerBound - Self.ringLasts - 1) / MascotPose.ringEvery)
            return (first...first + 3).flatMap { n in
                [0.06, 0.42].compactMap { late in
                    let left = rang.lowerBound + Double(n) * MascotPose.ringEvery + late, age = (now - left) / Self.ringLasts
                    return left <= rang.upperBound && age > 0 && age < 1 ? age : nil
                }
            }
        }
    }
}
