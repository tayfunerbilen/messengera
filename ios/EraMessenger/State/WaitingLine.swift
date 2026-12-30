import EraCore
import Foundation

/// Why an own message was not read yet, for all of them together. Stands under the line that says what Claude does.
struct WaitingLine: Equatable, Sendable {
    var text: String
    /// Offers [Hemen okusun] for this message.
    var urgent: String?

    /// What the message waits for. Nil: the clock or the line above says it already.
    static func text(for m: ChatMessage, _ status: ChatStatus) -> String? {
        switch status.kind {
        case .refused, .noNetwork, .connecting, .off: return nil
        case .macOffline: return "Mac'in açılınca iletilecek."
        default: break
        }
        // On its way to the Mac, or still being read there. Claude has nothing to do with that yet.
        switch m.stage {
        case .transcribing: return "Sesin yazıya dökülüyor."
        case nil where m.attachments.isEmpty || m.delivery != .sending: break
        case .file, nil: return m.voice != nil ? "Sesli mesajın Mac'e aktarılıyor." : "\(m.attachments.first?.word ?? "Dosya") Mac'e aktarılıyor."
        }
        return switch status.kind {
        case .closed, .away: "Mac'te bu sohbet açılınca okuyacak."
        // An older Mac hands messages over at the end of the turn, which may be far away: nothing is promised.
        case .writing, .working(.some), .waitingForModel: "Bu adım bitince okuyacak."
        case .compacting: "Özet bitince okuyacak."
        case .waitingAtMac: "Mac'teki pencere kapanınca okuyacak."
        case .limited(.some): "Mesajını o zaman okuyacak."
        case .stopped: "Claude'u Mac'te durdurdun. Mac'te bir şey yazınca okuyacak."
        case .idle, .background: "Claude'a iletiliyor."
        case .refused, .noNetwork, .connecting, .macOffline, .off, .silent, .working(nil), .waitingForYou, .limited(nil): nil
        }
    }

    /// Whether the present step can be broken off for this message.
    static func canHurry(_ m: ChatMessage, _ status: ChatStatus) -> Bool {
        guard m.delivery == .queued, m.stage == nil else { return false }
        return switch status.kind {
        case .writing, .working(.some), .waitingForModel: true
        default: false
        }
    }

    /// Own messages that nobody has read, oldest first. One that lies before a read one was overlooked by an older Mac.
    static func waiting(in messages: [ChatMessage], now: Millis) -> [ChatMessage] {
        let mine = messages.filter { $0.author == .user && !$0.isSpoken }
        let read = mine.last { $0.delivery == .delivered }?.createdAt ?? 0
        return mine.filter { [.sending, .queued].contains($0.delivery) && ($0.createdAt > read || $0.stage != nil) && $0.createdAt > now - 7 * 86_400_000 }
    }
}
