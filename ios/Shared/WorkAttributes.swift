import ActivityKit
import EraCore
import Foundation

/// The card on the lock screen and in the Dynamic Island while Claude works for long. The Mac names this type in its pushes, see `PushPayload.card` there.
struct WorkAttributes: ActivityAttributes {
    /// iOS reads the push itself and hands it on as it is, so what the card shows is opened only when it is drawn.
    struct ContentState: Codable, Hashable {
        var era: String

        func card(_ pairing: @autoclosure () -> Pairing? = Pairing.load()) -> WorkCard? {
            #if DEBUG
            if era.hasPrefix(Self.sample) { return Data(base64Encoded: String(era.dropFirst(Self.sample.count))).flatMap { try? EraJSON.decode(WorkCard.self, from: $0) } }
            #endif
            return PushPayload.card(era, pairing: pairing())
        }

        #if DEBUG
        private static let sample = "sample:"
        init(sample card: WorkCard) { era = Self.sample + ((try? EraJSON.encode(card)) ?? Data()).base64EncodedString() }
        #endif
    }
}
