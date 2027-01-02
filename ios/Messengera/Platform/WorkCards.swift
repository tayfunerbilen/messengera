import ActivityKit
import EraCore

/// Learns from iOS by which addresses the Mac can begin the card on the lock screen and change it. The Mac does the rest with its pushes.
@MainActor
final class WorkCards {
    private(set) var startToken: String?
    var onChange: () -> Void = {}
    private var tasks: [Task<Void, Never>] = []
    private var followed: Set<String> = []

    /// On every launch: iOS starts the app in the background when a card has begun, so that it can pass the address on.
    func follow() {
        guard tasks.isEmpty else { return }
        if #available(iOS 17.2, *) {
            startToken = Activity<WorkAttributes>.pushToStartToken?.hex
            tasks.append(Task { [weak self] in
                for await t in Activity<WorkAttributes>.pushToStartTokenUpdates { self?.startToken = t.hex; self?.onChange() }
            })
        }
        tasks.append(Task { [weak self] in
            for await enabled in ActivityAuthorizationInfo().activityEnablementUpdates where !enabled { self?.startToken = nil; self?.onChange() }
        })
        Activity<WorkAttributes>.activities.forEach(follow)
        tasks.append(Task { [weak self] in for await a in Activity<WorkAttributes>.activityUpdates { self?.follow(a) } })
    }

    /// Nil: there is a card, but iOS has not named its address yet.
    var tokens: CardTokens? {
        guard let card = Self.current else { return CardTokens(start: startToken) }
        return card.pushToken.map { CardTokens(start: startToken, card: $0.hex) }
    }

    func endAll() async { await Self.end { _ in true } }

    private nonisolated static func end(_ which: @Sendable (String) -> Bool) async {
        for a in Activity<WorkAttributes>.activities where which(a.id) { await a.end(nil, dismissalPolicy: .immediate) }
    }

    private static var current: Activity<WorkAttributes>? { Activity<WorkAttributes>.activities.last { $0.activityState == .active || $0.activityState == .stale } }

    private func follow(_ a: Activity<WorkAttributes>) {
        guard followed.insert(a.id).inserted else { return }
        // The Mac knows only the newest one.
        let older = followed.subtracting([a.id])
        Task { await Self.end { older.contains($0) } }
        tasks.append(Task { [weak self] in for await _ in a.pushTokenUpdates { self?.onChange() } })
        tasks.append(Task { [weak self] in
            for await s in a.activityStateUpdates where s == .dismissed || s == .ended { self?.onChange() }
        })
    }
}
