import Foundation

/// Tells the voice at the phone from voices farther away: a television or people in the room are voices too, only quieter.
/// Nothing about them is known beforehand, so it learns during a call how loud the user is and how loud the rest.
struct Nearness: Equatable, Sendable {
    /// The loudest syllables of the user. Nil until they have said something.
    private(set) var voice: Double?
    /// The same of everything else, while the user says nothing.
    private(set) var around: Double?

    /// Whoever speaks comes this close to their loudest again and again, at least every half second. Decibels.
    /// Where something else is nearly as loud, only the loudest syllables tell them apart.
    var reach: Double {
        guard let voice, let around, isNoisy else { return 10 }
        return min(10, max(6.5, voice - around - 5))
    }
    static let breath = 0.5
    /// Without anything else to hear, a much quieter voice is the user's as well: they have put the phone down.
    private static let quietReach = 20.0
    /// Quieter than this is no voice that anybody could mix up with the first answer of a call.
    private static let loud = -48.0

    /// Something is loud enough to be mixed up with the user.
    var isNoisy: Bool { voice.map { v in around.map { $0 > v - 25 } ?? false } ?? false }

    /// As loud as this may be the beginning of an answer.
    var beginning: Double {
        guard let voice else { return around.map { $0 > Self.loud ? $0 + 6 : -90 } ?? -90 }
        guard isNoisy, let around else { return voice - Self.quietReach }
        return min(voice - 7, max(around + 6, voice - Self.quietReach))
    }

    /// In the middle of an answer: as loud as this is the user.
    func isUser(_ level: Double) -> Bool { level >= (voice ?? -90) - reach }

    /// Every frame of an answer.
    mutating func hear(user level: Double, for dt: Double) {
        guard let v = voice else { return voice = level }
        // Somebody who becomes quieter is followed slowly, or a television would be taken for them in the end.
        voice = level > v ? v + (level - v) * min(1, dt * 8) : isUser(level) ? v - dt : v
    }

    /// Every frame in which the user is silent for certain.
    mutating func hear(around level: Double, for dt: Double) {
        guard let a = around else { return around = level }
        around = level > a ? a + (level - a) * min(1, dt * 4) : max(level, a - dt * 3)
    }

    /// Nobody was heard for a while. Perhaps they did speak, only more quietly than before. What is around them still does not count.
    mutating func doubt() {
        if let v = voice { voice = min(v, max(v - 6, (around ?? -90) + 12)) } else { around = around.map { $0 - 6 } }
    }
}
