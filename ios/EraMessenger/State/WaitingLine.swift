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
        case .macOffline: return String(localized: "Will be delivered when your Mac is back on.")
        default: break
        }
        // On its way to the Mac, or still being read there. Claude has nothing to do with that yet.
        switch m.stage {
        case .transcribing: return String(localized: "Turning your voice into text.")
        case nil where m.attachments.isEmpty || m.delivery != .sending: break
        case .file, nil: return m.voice != nil ? String(localized: "Sending your voice message to the Mac.") : String(localized: "\(m.attachments.first?.word ?? Attachment.anyWord) on its way to the Mac.")
        }
        return switch status.kind {
        case .closed, .away: String(localized: "Claude will read it when this chat opens on your Mac.")
        // An older Mac hands messages over at the end of the turn, which may be far away: nothing is promised.
        case .writing, .working(.some), .waitingForModel: String(localized: "Claude will read it after this step.")
        case .compacting: String(localized: "Claude will read it after the summary.")
        case .waitingAtMac: String(localized: "Claude will read it once the window on your Mac is closed.")
        case .limited(.some): String(localized: "Claude will read your message then.")
        case .stopped: String(localized: "You stopped Claude on your Mac. It will read this once you type something there.")
        case .idle, .background: String(localized: "On its way to Claude.")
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
