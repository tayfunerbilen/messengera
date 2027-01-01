import EraCore
import Foundation

/// What each chat does now, as the Mac told it last. Only in memory: a state from yesterday would be a lie.
struct ActivityStore: Equatable, Sendable {
    /// A state that still counts, in the clock of this phone.
    struct Live: Equatable, Sendable {
        var phase: SessionActivity.Phase
        var text: String?
        var cause: SessionActivity.Cause?
        var until: Millis?
        /// Nil: an older Mac does not say it.
        var since: Millis?
        /// What is being done now.
        var group: StepGroup?
        /// What goes on beside the conversation.
        var tasks: [SessionTask] = []
        var heardAt: Millis
        fileprivate var endsAt: Millis
    }

    /// Without news for this long the state is over, whatever became of its owner.
    static func life(of phase: SessionActivity.Phase) -> Millis { phase == .writing ? 45_000 : 150_000 }

    private var live: [String: Live] = [:]
    private var revs: [String: Int64] = [:]
    /// Chats in which an older Mac says that Claude works. It says no more than that.
    private var working: Set<String> = []
    /// The Mac tells activities, so its `isWorking` is only meant for older apps.
    private var knowsActivities = false

    mutating func apply(_ message: Message, now: Millis) {
        switch message {
        case .snapshot(let s):
            // It replaces everything, also numbers from before the Mac was set up anew.
            live = [:]; revs = [:]; working = []
            for i in s.sessions { take(i, now) }
        case .session(let i): take(i, now)
        case .activity(let a): take(a, now)
        default: break
        }
    }

    private mutating func take(_ i: SessionInfo, _ now: Millis) {
        if let a = i.activity { take(a, now) }
        if i.isWorking == true { working.insert(i.id) } else { working.remove(i.id) }
        if !i.isOnline { live[i.id] = nil }
    }

    private mutating func take(_ a: SessionActivity, _ now: Millis) {
        knowsActivities = true
        guard a.rev > revs[a.sessionId] ?? .min else { return }
        revs[a.sessionId] = a.rev
        guard a.phase != .idle else { return live[a.sessionId] = nil }
        // The two clocks may differ; what counts is how long it lasted when it was sent.
        live[a.sessionId] = Live(phase: a.phase, text: a.text?.trimmed, cause: a.cause, until: a.until, since: min(now, a.since + now - a.at),
                                 group: a.group, tasks: a.tasks ?? [], heardAt: now,
                                 endsAt: min(now + Self.life(of: a.phase), a.phase == .limited ? a.until ?? .max : .max))
    }

    func current(_ session: String, now: Millis) -> Live? {
        if knowsActivities { return live[session].flatMap { $0.endsAt > now ? $0 : nil } }
        return working.contains(session) ? Live(phase: .working, heardAt: 0, endsAt: .max) : nil
    }

    /// When the next state ends by itself.
    func nextEnd(after now: Millis) -> Millis? { live.values.map(\.endsAt).filter { $0 > now }.min() }
}
