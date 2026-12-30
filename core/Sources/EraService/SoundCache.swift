import Foundation

/// One sentence in one voice, perhaps still being made.
final class SpokenSound {
    struct Key: Hashable { let voice: String, text: String }
    let key: Key
    /// 24 kHz mono Int16.
    var samples = Data()
    var isDone = false
    init(_ key: Key) { self.key = key }
}

/// Keeps the sounds that were used last. In memory only: they say what the user's sessions are about.
struct SoundCache {
    /// About a quarter of an hour.
    let limit: Int
    private var sounds: [SpokenSound.Key: SpokenSound] = [:]
    private var order: [SpokenSound.Key] = []

    init(limit: Int = 45 << 20) { self.limit = limit }

    func has(_ key: SpokenSound.Key) -> Bool { sounds[key]?.isDone == true }

    mutating func sound(_ key: SpokenSound.Key) -> SpokenSound {
        if let s = sounds[key] {
            order.removeAll { $0 == key }
            order.append(key)
            return s
        }
        let s = SpokenSound(key)
        sounds[key] = s
        order.append(key)
        return s
    }

    mutating func forget(_ key: SpokenSound.Key) {
        sounds[key] = nil
        order.removeAll { $0 == key }
    }

    mutating func trim() {
        var size = sounds.values.reduce(0) { $0 + $1.samples.count }
        for key in order where size > limit {
            guard let s = sounds[key], s.isDone else { continue }
            size -= s.samples.count
            forget(key)
        }
    }
}
