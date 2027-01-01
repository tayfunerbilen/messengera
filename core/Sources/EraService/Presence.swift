import EraCore
import EraVoice
import Foundation

/// A running process. Its number is given to others later, so the time of its start counts too.
public struct ProcessMark: Codable, Sendable, Equatable {
    var id: Int32
    var startedAt: UInt64

    /// Nil when no such process runs.
    public init?(id: Int32) {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard id > 1, proc_pidinfo(id, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        self.init(id: id, startedAt: info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec)
    }
    init(id: Int32, startedAt: UInt64) { self.id = id; self.startedAt = startedAt }
}

/// What a session does and how its plugin is heard. Kept in memory only: after a restart of the service the plugin says it again.
struct Life: Sendable {
    struct Doing: Sendable, Equatable {
        var phase: SessionActivity.Phase
        var text: String?
        var cause: SessionActivity.Cause?
        var until: Millis?
        var since: Millis
        var group: StepGroup?
        var tasks: [SessionTask]?
    }
    /// Nil: idle, or nothing is known.
    var doing: Doing?
    /// When the plugin last said so, and when it last said something new.
    var heardAt: Millis = 0
    var changedAt: Millis = 0
    /// Its plugin sends activities. An older one only says that a turn runs, once.
    var tellsActivity = false
    /// Claude Code itself. Nil for older plugins, which do not name it.
    var process: ProcessMark?
    /// Since when it is this one.
    var processSince: Millis = 0
    var commandAt: Millis = 0
    /// Since when no command of the session waits here. Nil while one does, and before the first.
    var quietSince: Millis?
    /// It fell silent while the permission window opened.
    var isFrozen = false
    /// The last turn ended because nothing more was heard of it, so what comes next may well be its rest.
    var wasCut = false
    /// A message or a decision from the phone is part of what it does now.
    var isForPhone = false
    /// The steps that the phone got for good. The plugin tells them more than once.
    var toldGroups: [StepGroup] = []
    /// The steps whose pictures the phone has.
    var previewed: Set<String> = []
    /// What the phone was told last, and when.
    var told: Doing?
    var toldAt: Millis = 0
}

/// The window in which macOS asks for a permission.
struct WindowWatch: Sendable {
    var lookedAt: Millis = 0
    var isLooking = false
    /// Looks in a row that found it, or did not.
    var found = 0, missed = 0
    var firstSeenAt: Millis?
    var isOpen = false
    var isTold = false
}

extension SessionActivity.Phase {
    /// A turn is under way.
    var isBusy: Bool {
        switch self {
        case .writing, .working, .waitingForModel, .compacting, .waitingForYou, .waitingAtMac: true
        case .background, .limited, .stopped, .idle: false
        }
    }
}

struct ActivityInput: Decodable {
    var sessionId: String
    var phase: SessionActivity.Phase
    var text, tool: String?
    var cause: SessionActivity.Cause?
    var until, since: Millis?
    var pid: Int32?
    var groups: [Group]?
    var tasks: [SessionTask]?
    /// Plugins before 0.10 tell all steps of the turn as one.
    var steps: [ActivityStep]?
    var stepsSince: Millis?

    struct Group: Decodable {
        var id: String
        var after: String?
        var since: Millis
        var until: Millis?
        var steps: [ActivityStep]
    }
}

/// What each session does now, whether it can be reached, and what of it the phone is told.
extension Service {
    static let activityLife: Millis = 150_000
    static let quietLimit: Millis = 15_000
    static let answerLimit: Millis = 90_000
    static let processCheck: Millis = 10_000
    /// The plugin tries again after 1, 2, 5, 10 and 20 s when the service was away.
    static let returnTime: Millis = 45_000
    static let windowCheck: Millis = 3_000
    static let activityTTL: TimeInterval = 60
    private static func renewal(_ p: SessionActivity.Phase) -> Millis { p == .writing ? 20_000 : 60_000 }

    // MARK: Told by the plugin

    /// Changes nothing but the activity.
    func updateActivity(_ i: ActivityInput) throws {
        guard let s = session(i.sessionId) else { throw EraFailure(tx("This chat isn't known here.", tr: "Bu sohbet tanınmıyor.")) }
        guard !hasEnded(i.sessionId) else { throw EraFailure(Self.hasEnded) }
        seen(i.sessionId, pid: i.pid)
        life[i.sessionId, default: Life()].tellsActivity = true
        life[i.sessionId]?.heardAt = now
        defer { changed() }
        let groups = s.info.isEnabled ? (i.groups ?? i.steps.map { [.init(id: "tur-\(i.stepsSince ?? 0)", after: lastWords(of: i.sessionId, since: i.stepsSince ?? i.since), since: i.stepsSince ?? i.since ?? now, steps: $0)] } ?? []).compactMap { group($0, of: i.sessionId) } : []
        // Before the state that comes after them, so that nothing is missing in between.
        for g in groups where g.until != nil { keep(g) }
        groups.forEach(sendPreviews)
        guard s.info.isEnabled, i.phase != .idle else {
            setDoing(i.sessionId, nil)
            return keepBrief(i.sessionId)
        }
        defer { keepBrief(i.sessionId) }
        setDoing(i.sessionId, Life.Doing(phase: i.phase, text: i.phase == .working ? ActivityText.clean(i.text, tool: i.tool) : nil, cause: i.phase == .waitingAtMac ? i.cause : nil,
                                         until: i.phase == .limited ? i.until : nil, since: min(i.since ?? now, now),
                                         group: i.phase.isBusy ? groups.last { $0.until == nil } : nil, tasks: ActivityText.clean(i.tasks, now: now)))
    }

    /// An older plugin has one list for a whole turn. What goes on now belongs below everything that Claude has written in it so far.
    private func lastWords(of id: String, since: Millis?) -> String? {
        guard let since, let m = state.messages.last(where: { $0.message.sessionId == id && $0.message.author == .agent })?.message, m.createdAt >= since else { return nil }
        return m.id
    }

    private func group(_ g: ActivityInput.Group, of id: String) -> StepGroup? {
        ActivityText.clean(g.steps).map { StepGroup(id: g.id, sessionId: id, after: g.after, since: min(g.since, now), until: g.until.map { min($0, now) }, steps: $0) }
    }

    /// The phone keeps it. It also gets there when the phone is away.
    private func keep(_ g: StepGroup) {
        guard life[g.sessionId]?.toldGroups.contains(g) != true else { return }
        life[g.sessionId, default: Life()].toldGroups = Array(((life[g.sessionId]?.toldGroups ?? []).filter { $0.id != g.id } + [g]).suffix(8))
        post(.steps(g))
    }

    /// An older plugin says with its `session` only that a turn runs.
    func updateWorking(_ id: String, _ isWorking: Bool) {
        guard life[id]?.tellsActivity != true else { return }
        if isWorking, life[id]?.doing != nil { return }
        setDoing(id, isWorking ? Life.Doing(phase: .working, since: now) : nil)
    }

    /// The turn is over.
    func rest(_ id: String) { setDoing(id, nil) }

    private func setDoing(_ id: String, _ new: Life.Doing?, isCut: Bool = false) {
        var l = life[id] ?? Life()
        let wasBusy = l.doing?.phase.isBusy ?? false, isBusy = new?.phase.isBusy ?? false
        if l.doing != new { l.changedAt = now }
        let left = l.doing?.group
        l.doing = new
        l.isFrozen = false
        if wasBusy, !isBusy { l.isForPhone = false }
        // The words that belong to a question are looked for since then.
        if isBusy, !wasBusy, !l.wasCut { workingSince[id] = new?.since }
        l.wasCut = isCut && (wasBusy || l.wasCut)
        life[id] = l
        // The turn was cut off, so its plugin does not say how they ended.
        if var left, left.id != new?.group?.id, !l.toldGroups.contains(where: { $0.id == left.id }) {
            left.until = now
            for k in left.steps.indices { left.steps[k].isDone = true }
            keep(left)
        }
        tell(id)
    }

    /// For the helper of a call and for the risk of what was asked during this turn.
    func isBusy(_ id: String) -> Bool { life[id]?.doing?.phase.isBusy ?? false }

    // MARK: Told to the phone

    /// The window of macOS stands above what the plugin knows, but not above a question the user can answer on the phone.
    func shown(_ id: String) -> Life.Doing {
        if isHeldByWindow(id) { return Life.Doing(phase: .waitingAtMac, cause: .permission, since: window.firstSeenAt ?? now, tasks: life[id]?.doing?.tasks) }
        return life[id]?.doing ?? Life.Doing(phase: .idle, since: life[id]?.changedAt ?? now)
    }

    /// Only a change counts, unless `again`.
    func tell(_ id: String, again: Bool = false) {
        let d = shown(id), before = life[id]?.told
        guard again || d.phase != (before?.phase ?? .idle) || d.phase != .idle && d != before else { return }
        life[id, default: Life()].told = d
        life[id]?.toldAt = now
        // Later it would be old news: the snapshot says how it stands by then.
        guard isPhoneOnline else { return }
        // Older apps know only this.
        if (d.phase == .writing) != (before?.phase == .writing), let s = session(id) { post(.session(wire(s)), ttl: Self.activityTTL) }
        post(.activity(activity(id, d)), ttl: Self.activityTTL)
    }

    private func activity(_ id: String, _ d: Life.Doing) -> SessionActivity {
        lastRev = max(lastRev + 1, now)
        return SessionActivity(sessionId: id, phase: d.phase, text: d.text, cause: d.cause, until: d.until, since: d.since, at: now, rev: lastRev, group: d.group, tasks: d.tasks)
    }

    /// The session as the phone gets it. What passes must not wait at the relay for a phone that is away.
    func wire(_ s: StoredSession, inSnapshot: Bool = false) -> SessionInfo {
        var i = s.info
        i.isWorking = isPhoneOnline && shown(i.id).phase == .writing
        if inSnapshot, s.hasPlugin, isPhoneOnline {
            let d = shown(i.id)
            i.activity = activity(i.id, d)
            life[i.id, default: Life()].told = d
            life[i.id]?.toldAt = now
        }
        return i
    }

    // MARK: Reachable or not

    /// It said goodbye, or its process is gone. Only its plugin's `session` brings it back.
    func hasEnded(_ id: String) -> Bool { session(id)?.away?.reason == .closed }

    /// The plugin asked for something, so its session is alive, whatever we thought before. Each command is a process of its own:
    /// one that was sent before the goodbye can arrive after it, and proves nothing.
    func seen(_ id: String, pid: Int32? = nil) {
        contact[id] = now
        guard !hasEnded(id) else { return }
        guard let i = state.sessions.firstIndex(where: { $0.info.id == id }), state.sessions[i].hasPlugin else { return }
        life[id, default: Life()].commandAt = now
        life[id]?.isFrozen = false
        if let pid, life[id]?.process?.id != pid {
            life[id]?.process = deps.process(pid)
            life[id]?.processSince = now
            state.sessions[i].process = life[id]?.process
        }
        if session(id)?.info.isOnline == false { updateSession(id) { $0.info.isOnline = true; $0.offlineSince = nil; $0.setAway(nil, at: now) } }
        if life[id]?.told?.phase == .waitingAtMac { tell(id) }
    }

    /// The conversation goes on in another process that runs: the goodbye of the older one takes back only what that one still asked.
    func isSucceeded(_ id: String, pid: Int32?) -> Bool {
        guard let pid, let l = life[id], let p = l.process, p.id != pid, deps.process(p.id) == p else { return false }
        for r in state.requests where r.isFromPlugin && r.request.sessionId == id && r.request.createdAt < l.processSince { close(r.request.id, as: .cancelled) }
        return true
    }

    /// The session cannot be reached any more. It may have messages in its hands that nobody read, so they are offered again.
    func goAway(_ id: String, _ reason: SessionAbsence.Reason) {
        log.write("session \(id) is \(reason.rawValue)")
        setDoing(id, nil, isCut: reason == .silent)
        if reason == .closed, let i = state.sessions.firstIndex(where: { $0.info.id == id }) {
            life[id]?.process = nil
            state.sessions[i].process = nil
        }
        updateSession(id) { $0.info.isOnline = false; $0.offlineSince = $0.offlineSince ?? now; $0.setAway(reason, at: now) }
        for i in state.inbox.indices where state.inbox[i].sessionId == id { state.inbox[i].handedOutAt = nil }
    }

    /// One that fell silent can still turn out to be closed: a program that hangs is often ended by hand.
    private func canEnd(_ s: StoredSession) -> Bool {
        s.hasPlugin && (s.info.isOnline || s.away?.reason == .silent && life[s.info.id]?.process != nil)
    }

    func checkLives(_ t: Millis) {
        for s in state.sessions where canEnd(s) {
            let id = s.info.id, l = life[id] ?? Life()
            guard let p = l.process else {
                // An older plugin does not say who it is: only a long silence tells.
                if !isConnected(id), t - (contact[id] ?? startedAt) >= Self.silenceLimit { goAway(id, .silent) }
                continue
            }
            guard deps.process(p.id) == p else {
                goAway(id, .closed)
                continue
            }
            guard s.info.isOnline, s.info.isEnabled, isSilent(id, l, t) else { continue }
            if window.isOpen, let since = window.firstSeenAt, l.commandAt > since - Self.renewal(.working) - Self.windowSlack {
                life[id]?.isFrozen = true
                tell(id)
            } else if window.found == 0 || window.isOpen { goAway(id, .silent) }
        }
        for (id, l) in life {
            if let d = l.doing, l.tellsActivity, d.phase != .idle, !l.isFrozen, !isHeldByWindow(id), t - l.heardAt >= Self.activityLife { setDoing(id, nil, isCut: true) }
            if isPhoneOnline, let d = life[id]?.told, d.phase != .idle, t - (life[id]?.toldAt ?? t) >= Self.renewal(d.phase) { tell(id, again: true) }
        }
    }

    private func isSilent(_ id: String, _ l: Life, _ t: Millis) -> Bool {
        if l.doing != nil, l.tellsActivity, t - l.heardAt >= Self.activityLife { return true }
        guard !isConnected(id) else { return false }
        if let since = l.quietSince, t - max(since, l.commandAt) >= Self.quietLimit { return true }
        return state.inbox.contains { $0.sessionId == id && $0.handedOutAt.map { t - $0 >= Self.answerLimit && l.commandAt <= $0 } ?? false }
    }

    /// The Mac slept, or a window of macOS held everything up: nobody could report in, so nobody is late.
    func forgive(_ id: String) {
        life[id]?.heardAt = now
        life[id]?.commandAt = now
        if life[id]?.quietSince != nil { life[id]?.quietSince = now }
    }

    // MARK: The permission window of macOS

    private static let windowSlack: Millis = 3_000

    /// A session that did something new after the window came up is not the one that waits for it.
    private func isHeldByWindow(_ id: String) -> Bool {
        guard window.isOpen, let since = window.firstSeenAt, let l = life[id], session(id)?.info.isEnabled == true else { return false }
        if l.isFrozen { return true }
        guard let d = l.doing, [.working, .waitingForModel, .compacting, .background].contains(d.phase) else { return false }
        return d.since <= since + Self.windowSlack
    }

    private var mustLook: Bool {
        guard state.phone != nil else { return false }
        return window.isOpen || window.found > 0 || state.sessions.contains { s in
            guard s.hasPlugin, s.info.isEnabled else { return false }
            guard s.info.isOnline else { return s.away?.reason == .silent && life[s.info.id]?.process != nil }
            return life[s.info.id]?.doing.map { $0.phase != .limited && $0.phase != .stopped } ?? state.inbox.contains { $0.sessionId == s.info.id && $0.handedOutAt != nil }
        }
    }

    func lookForWindow(_ t: Millis) {
        guard mustLook, !window.isLooking, t - window.lookedAt >= Self.windowCheck || t < window.lookedAt else { return }
        window.isLooking = true
        window.lookedAt = t
        Task { self.looked(await self.deps.permissionWindow()) }
    }

    /// Two looks have to agree: the window is drawn anew while it moves or changes its text.
    private func looked(_ isThere: Bool) {
        window.isLooking = false
        if isThere {
            if window.firstSeenAt == nil { window.firstSeenAt = window.lookedAt }
            window.found += 1; window.missed = 0
            if window.found >= 2, !window.isOpen {
                window.isOpen = true
                log.write("macOS asks for a permission")
                let since = window.firstSeenAt ?? now
                // One that fell silent just then is not lost: it stands behind the window.
                for s in state.sessions where s.away.map({ $0.reason == .silent && $0.since >= since - Self.processCheck }) ?? false && life[s.info.id]?.process != nil {
                    life[s.info.id]?.isFrozen = true
                    updateSession(s.info.id) { $0.info.isOnline = true; $0.offlineSince = nil; $0.setAway(nil, at: now) }
                }
                state.sessions.forEach { tell($0.info.id) }
            }
            if window.isOpen { tellOfWindow() }
        } else {
            window.missed += 1
            if window.isOpen, window.missed < 2 { return reschedule() }
            // Nobody has to hurry to the Mac any more.
            if let since = window.firstSeenAt { unsentAlerts[Self.alertId(since)] = nil }
            let held = window.isOpen ? state.sessions.map(\.info.id).filter(isHeldByWindow) : []
            window = WindowWatch(lookedAt: window.lookedAt)
            for id in held {
                life[id]?.isFrozen = false
                forgive(id)
                tell(id)
            }
        }
        reschedule()
    }

    private static func alertId(_ since: Millis) -> String { "izin-\(since)" }

    /// Once per window, from the chat that did something last.
    private func tellOfWindow() {
        guard !window.isTold else { return }
        let held = state.sessions.filter { isHeldByWindow($0.info.id) }
        func isMuted(_ s: StoredSession) -> Bool { (s.info.settings?.mutedUntil ?? 0) > now }
        guard let s = held.max(by: { (isMuted($0) ? 0 : 1, life[$0.info.id]?.changedAt ?? 0) < (isMuted($1) ? 0 : 1, life[$1.info.id]?.changedAt ?? 0) }) else { return }
        window.isTold = true
        alert(title: s.info.name, body: tx("A permission window is open on your Mac. I'm waiting until it's answered.", tr: "Mac'inde bir izin penceresi açık. Onaylanana kadar bekliyorum."), sessionId: s.info.id,
              collapseId: Self.alertId(window.firstSeenAt ?? now), kind: .message, urgency: .urgent)
    }

    // MARK: Time

    /// Everything here that becomes due.
    func livesWake(_ t: Millis) -> [Millis] {
        var times: [Millis] = []
        for s in state.sessions where canEnd(s) {
            guard let l = life[s.info.id] else { continue }
            if l.process != nil { times.append(lastTick + Self.processCheck) }
            if s.info.isOnline, let since = l.quietSince { times.append(max(since, l.commandAt) + Self.quietLimit) }
        }
        for l in life.values {
            if l.doing != nil, l.tellsActivity { times.append(l.heardAt + Self.activityLife) }
            if isPhoneOnline, let d = l.told, d.phase != .idle { times.append(l.toldAt + Self.renewal(d.phase)) }
        }
        if !life.isEmpty { times += state.inbox.compactMap { $0.handedOutAt.map { $0 + Self.answerLimit } } }
        if mustLook, !window.isLooking { times.append(window.lookedAt + Self.windowCheck) }
        // What the last look found due and left alone must not keep the timer busy.
        return times.map { $0 <= lastTick ? t + 1_000 : $0 }
    }

    // MARK: Keeping the Mac awake

    /// On mains power for as long as a chat can be reached; on battery only while somebody waits for something.
    func mustStayAwake() -> Bool {
        guard state.phone != nil else { return false }
        if state.requests.contains(where: { $0.request.status.isOpen }) { return true }
        return state.sessions.contains { s in
            guard s.hasPlugin, s.info.isEnabled, s.info.isOnline else { return false }
            return life[s.info.id]?.isForPhone == true && isBusy(s.info.id) || state.inbox.contains { $0.sessionId == s.info.id } || deps.isOnMains()
        }
    }
}
