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
    /// What Claude started and does not wait for.
    let tasks: [SessionTask]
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
        tasks = switch kind {
        case .writing, .working, .waitingForModel, .compacting, .waitingForYou, .waitingAtMac, .limited, .stopped, .background: live?.tasks ?? []
        default: []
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
        case .refused: String(localized: "not connected")
        case .noNetwork: String(localized: "no internet")
        case .connecting: String(localized: "connecting…")
        case .macOffline: String(localized: "Mac offline")
        case .off: String(localized: "turned off")
        case .closed: String(localized: "closed on your Mac")
        case .silent: String(localized: "not responding")
        case .away: String(localized: "offline")
        case .writing: String(localized: "typing…")
        case .working, .waitingForModel, .compacting: String(localized: "working")
        case .waitingForYou: String(localized: "waiting for your answer")
        case .waitingAtMac(let isPermission): isPermission ? String(localized: "needs permission on your Mac") : String(localized: "waiting for you on your Mac")
        case .limited: String(localized: "limit reached")
        case .background: String(localized: "working in the background")
        case .stopped, .idle: String(localized: "online")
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
        case .silent: String(localized: "This chat isn't responding on your Mac. You may need to take a look there.")
        case .working(let text): text.map { (group == nil ? $0 : Self.withoutNow($0)) + minutes(now) }
        case .waitingForModel: (lasts(now) < 2 * Self.minute ? String(localized: "Waiting for Claude's answer") : String(localized: "No answer from Claude yet")) + minutes(now)
        case .compacting: String(localized: "Summarizing the long chat") + minutes(now)
        case .waitingAtMac(true): String(localized: "A permission window is open on your Mac. Claude is waiting until you approve it.")
        case .waitingAtMac(false): String(localized: "A window on your Mac is waiting for your answer.")
        case .limited(let until?): String(localized: "Your usage limit resets \(When.moment(until, now: now)).")
        case .limited(nil): String(localized: "You've reached your usage limit.")
        default: nil
        }
    }

    /// Stands in place of the message field when nothing can be sent.
    var bar: String? {
        if kind == .refused { return String(localized: "Your Mac no longer recognizes this iPhone.") }
        return isOff ? String(localized: "This chat isn't connected to your phone. To connect it, type /callme on in the chat on your Mac.") : nil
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

    /// The Mac begins what goes on with "Right now: ". Beside a sign that moves this is needless.
    static func withoutNow(_ text: String) -> String {
        for now in ["Right now: ", "Şu an: "] where text.hasPrefix(now) { return String(text.dropFirst(now.count)) }
        return text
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

    /// " · 4 min", from the first minute on.
    private func minutes(_ now: Millis) -> String {
        let all = lasts(now) / Self.minute
        guard isTimed, all > 0 else { return "" }
        let (h, m) = (all / 60, all % 60)
        return " · " + [h > 0 ? String(localized: "\(h) hr") : nil, m > 0 ? String(localized: "\(m) min") : nil].compactMap(\.self).joined(separator: " ")
    }

    /// When the line says something new although nothing happens.
    func nextLine(after now: Millis) -> Millis? {
        guard isTimed, let since else { return nil }
        return since + (lasts(now) / Self.minute + 1) * Self.minute
    }
}
