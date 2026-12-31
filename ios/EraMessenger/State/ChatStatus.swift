import EraCore
import Foundation

/// How a chat stands, from everything that is known. The only source for the header, the list, the line below the messages and VoiceOver.
struct ChatStatus: Equatable, Sendable {
    /// The first that fits.
    enum Kind: Equatable, Sendable {
        case refused, noNetwork, connecting, macOffline
        case off, closed, silent
        /// An older Mac does not say why the chat cannot be reached.
        case away
        case writing
        /// Nil: it is not known what is being done.
        case working(String?)
        case waitingForModel, compacting, waitingForYou
        case waitingAtMac(isPermission: Bool)
        case limited(until: Millis?)
        case stopped, background, idle
    }
    let kind: Kind
    /// When the present step began, by the clock of this phone.
    let since: Millis?
    /// What is being done now. Nil: nothing yet, or an older Mac or plugin does not say it.
    let group: StepGroup?
    /// `/callme off`, as far as the phone knows. Also without a connection: otherwise the message field would come and go with it.
    let isOff: Bool

    init(problem: ConnectionProblem?, session: SessionInfo?, live: ActivityStore.Live?) {
        isOff = session.map { !$0.isEnabled || $0.absence?.reason == .off } ?? false
        var since: Millis?
        kind = switch problem {
        case .refused: .refused
        case .noNetwork: .noNetwork
        case .connecting: .connecting
        case .macOffline: .macOffline
        case nil:
            switch session?.absence?.reason {
            case _ where isOff: .off
            case .closed, .off: .closed
            case .silent: .silent
            // The Mac does not know the chat any more.
            case nil where session == nil: .closed
            case nil where session?.isOnline != true: .away
            case nil:
                if let live { Self.kind(of: live, &since) } else { .idle }
            }
        }
        self.since = since
        group = switch kind {
        case .writing, .working, .waitingForModel, .compacting, .waitingForYou, .waitingAtMac: live?.group
        default: nil
        }
    }

    private static func kind(of a: ActivityStore.Live, _ since: inout Millis?) -> Kind {
        since = a.since
        return switch a.phase {
        case .writing: .writing
        case .working: .working(a.text.flatMap { $0.isEmpty ? nil : $0 })
        case .waitingForModel: .waitingForModel
        case .compacting: .compacting
        case .waitingForYou: .waitingForYou
        case .waitingAtMac: .waitingAtMac(isPermission: a.cause == .permission)
        case .limited: .limited(until: a.until)
        case .stopped: .stopped
        case .background: .background
        case .idle: .idle
        }
    }

    // MARK: Words

    /// Under the name.
    var header: String {
        switch kind {
        case .refused: "bağlı değil"
        case .noNetwork: "internet yok"
        case .connecting: "bağlanıyor…"
        case .macOffline: "Mac çevrimdışı"
        case .off: "kapalı"
        case .closed: "Mac'te kapalı"
        case .silent: "yanıt vermiyor"
        case .away: "çevrimdışı"
        case .writing: "yazıyor…"
        case .working, .waitingForModel, .compacting: "çalışıyor"
        case .waitingForYou: "cevabını bekliyor"
        case .waitingAtMac(let isPermission): isPermission ? "Mac'te izin bekliyor" : "Mac'te seni bekliyor"
        case .limited: "sınır doldu"
        case .background: "arka planda çalışıyor"
        case .stopped, .idle: "çevrimiçi"
        }
    }

    /// The same where the avatar beside it shows whether Claude is there and works. Nil: that says enough.
    var word: String? { isWorking || kind == .idle || kind == .stopped ? nil : header }

    /// In the chat list. Nil: the last message and the avatar say enough. A question speaks for itself there.
    var listWord: String? {
        switch kind {
        case .silent, .writing, .waitingAtMac, .limited: header
        case .refused, .noNetwork, .connecting, .macOffline, .off, .closed, .away, .waitingForYou, .stopped, .idle, .working, .waitingForModel, .compacting, .background: nil
        }
    }

    /// Below the last message.
    func line(now: Millis) -> String? {
        switch kind {
        case .silent: "Mac'inde bu sohbet yanıt vermiyor. Mac'ine bakman gerekebilir."
        case .working(let text): text.map { (group == nil ? $0 : String($0.trimmingPrefix("Şu an: "))) + minutes(now) }
        case .waitingForModel: (lasts(now) < 2 * Self.minute ? "Claude'un cevabı bekleniyor" : "Claude'dan cevap gelmiyor") + minutes(now)
        case .compacting: "Uzun sohbeti özetliyor" + minutes(now)
        case .waitingAtMac(true): "Mac'inde bir izin penceresi açık. Onaylanana kadar bekliyor."
        case .waitingAtMac(false): "Mac'inde bir pencere cevabını bekliyor."
        case .limited(let until?): "Kullanım sınırı \(When.moment(until, now: now)) açılacak."
        case .limited(nil): "Kullanım sınırı doldu."
        default: nil
        }
    }

    /// Stands in place of the message field when nothing can be sent.
    var bar: String? {
        if kind == .refused { return "Mac'in bu iPhone'u artık tanımıyor." }
        return isOff ? "Bu sohbetin telefon bağlantısı kapalı. Açmak için Mac'te bu sohbete /callme on yaz." : nil
    }

    // MARK: Facts

    var canSend: Bool { bar == nil }

    /// Claude would read a message now, or as soon as this step is over.
    var isOnline: Bool {
        switch kind {
        case .refused, .noNetwork, .connecting, .macOffline, .off, .closed, .silent, .away: false
        default: true
        }
    }
    /// The avatar turns its ring. While words are written the dots say it.
    var isWorking: Bool {
        switch kind {
        case .working, .waitingForModel, .compacting, .background: true
        default: false
        }
    }
    /// A turn goes on, also while it waits for the user.
    var isInTurn: Bool {
        switch kind {
        case .writing, .working, .waitingForModel, .compacting, .waitingForYou, .waitingAtMac: true
        default: false
        }
    }
    var presence: Avatar.Presence { isWorking ? .working : isOnline ? .online : .offline }
    /// Nothing goes on before the user does something. VoiceOver tells it at once.
    var needsUser: Bool {
        switch kind {
        case .refused, .silent, .waitingForYou, .waitingAtMac: true
        default: false
        }
    }

    // MARK: Time

    private static let minute: Millis = 60_000
    private func lasts(_ now: Millis) -> Millis { since.map { max(0, now - $0) } ?? 0 }
    private var isTimed: Bool {
        // The list of steps has a clock of its own.
        guard group == nil else { return false }
        return switch kind {
        case .working(.some), .waitingForModel, .compacting: since != nil
        default: false
        }
    }

    /// " · 4 dk", from the first minute on.
    private func minutes(_ now: Millis) -> String {
        let all = lasts(now) / Self.minute
        guard isTimed, all > 0 else { return "" }
        let (h, m) = (all / 60, all % 60)
        return " · " + [h > 0 ? "\(h) sa" : nil, m > 0 ? "\(m) dk" : nil].compactMap(\.self).joined(separator: " ")
    }

    /// When the line says something new although nothing happens.
    func nextLine(after now: Millis) -> Millis? {
        guard isTimed, let since else { return nil }
        return since + (lasts(now) / Self.minute + 1) * Self.minute
    }
}
