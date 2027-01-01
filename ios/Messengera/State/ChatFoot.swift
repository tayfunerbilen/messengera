import EraCore
import Foundation

/// What stands below the last message: the dots, one line, and why a message waits. Decides only when each of them comes, changes and goes.
struct ChatFoot: Equatable, Sendable {
    private(set) var showsDots = false
    private(set) var line: String?
    private(set) var waiting: WaitingLine?

    private struct Wait: Equatable { var seenAt: Millis; var arrivedAt: Millis? }
    private var waits: [String: Wait] = [:]
    private var hurriedAt: [String: Millis] = [:]
    private var dotsSince: Millis = 0
    private var lineSince: Millis = 0
    /// Of the bubble that arrived last.
    private var newest: String?
    private var isNew = true
    /// Until then a bubble is taken for the last one.
    private var restsUntil: Millis = 0
    private var writingSince: Millis?

    /// Dots that only flash up, and a line that changes faster than it can be read, are worse than none.
    static let shortestDots: Millis = 1_000, shortestLine: Millis = 2_000
    static let beforeWait: Millis = 2_000, beforeIdleWait: Millis = 5_000, beforeHurry: Millis = 20_000, hurry: Millis = 20_000
    /// The Mac tells of a state at most every 1.5 s, so the end of the writing may come that long after the bubble.
    static let macPause: Millis = 1_700

    /// Returns when to look again, although nothing may have happened by then. `heardAt`: when the Mac told of the present state.
    mutating func follow(_ status: ChatStatus, _ messages: [ChatMessage], heardAt: Millis?, now: Millis) -> Millis? {
        var next: [Millis] = []
        followDots(status, messages.last { $0.author == .agent }?.id, heardAt, now, &next)
        followLine(status, now, &next)
        followWaiting(status, messages, now, &next)
        isNew = false
        return next.filter { $0 > now }.min()
    }

    mutating func hurry(_ message: String, now: Millis) { hurriedAt[message] = now }

    private mutating func followDots(_ status: ChatStatus, _ bubble: String?, _ heardAt: Millis?, _ now: Millis, _ next: inout [Millis]) {
        let isWriting = status.kind == .writing
        if isWriting, status.since ?? now > (writingSince ?? 0) + 1_000 { restsUntil = 0; writingSince = status.since }
        if bubble != newest {
            newest = bubble
            // It takes the place of the dots. They come back when more is being written; after the last bubble they would only flash up.
            if !isNew { showsDots = false; restsUntil = max(now + 400, (heardAt ?? 0) + Self.macPause) }
        }
        if !isWriting { restsUntil = 0 }
        if isWriting, !showsDots {
            if now < restsUntil { next.append(restsUntil) } else { showsDots = true; dotsSince = now }
        } else if !isWriting, showsDots {
            if status.isOnline, now < dotsSince + Self.shortestDots { next.append(dotsSince + Self.shortestDots) } else { showsDots = false }
        }
    }

    private mutating func followLine(_ status: ChatStatus, _ now: Millis, _ next: inout [Millis]) {
        // Never both at once.
        let new = showsDots ? nil : status.line(now: now)
        if new != line {
            if line != nil, new != nil, now < lineSince + Self.shortestLine {
                next.append(lineSince + Self.shortestLine)
            } else {
                line = new
                lineSince = now
            }
        }
        if new != nil, let at = status.nextLine(after: now) { next.append(at) }
    }

    private mutating func followWaiting(_ status: ChatStatus, _ messages: [ChatMessage], _ now: Millis, _ next: inout [Millis]) {
        let all = WaitingLine.waiting(in: messages, now: now)
        var known: [String: Wait] = [:]
        for m in all {
            var w = waits[m.id] ?? Wait(seenAt: now)
            // One that was at the Mac before the chat was opened has waited since it was written.
            if m.delivery == .queued, w.arrivedAt == nil { w.arrivedAt = waits[m.id] == nil ? min(now, m.createdAt) : now }
            known[m.id] = w
        }
        waits = known
        hurriedAt = hurriedAt.filter { known[$0.key] != nil }
        waiting = nil
        guard let first = all.first, let wait = known[first.id], let text = WaitingLine.text(for: first, status) else { return }

        let isIdle = [.idle, .background].contains(status.kind) && first.stage == nil
        let from = max(wait.seenAt + Self.beforeWait, isIdle ? (wait.arrivedAt ?? wait.seenAt) + Self.beforeIdleWait : 0)
        guard now >= from else { return next.append(from) }
        waiting = WaitingLine(text: text)
        guard let hurried = all.first(where: { WaitingLine.canHurry($0, status) }), let arrivedAt = known[hurried.id]?.arrivedAt else { return }
        if let at = all.compactMap({ hurriedAt[$0.id] }).max(), now < at + Self.hurry {
            waiting?.text = String(localized: "Delivering your message…")
            return next.append(at + Self.hurry)
        }
        // The same step still goes on.
        let late = max(arrivedAt, status.since ?? now) + Self.beforeHurry
        if now >= late { waiting?.urgent = hurried.id } else { next.append(late) }
    }
}
