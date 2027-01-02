import EraCore
import Foundation

/// Keeps the widgets of the phone up to date. While the phone is connected they get every change; otherwise it goes along with a notification,
/// or with a silent push, of which Apple delivers only a few.
struct GlanceNews: Sendable {
    var told: Glance?
    /// Since when something else is true than what the phone knows.
    var differsSince: Millis?
    var pushedAt: [Millis] = []
}

extension Service {
    static let glanceChats = 4
    /// Apple advises two or three in an hour.
    static let glancePushes = 3
    static let glancePause: Millis = 120_000, glanceSettling: Millis = 20_000, glanceRenewal: Millis = 45 * 60_000, glanceUsageLife: Millis = 30 * 60_000

    var wantsGlance: Bool { state.phone?.hello.showsGlance == true }

    func shortName(_ name: String) -> String { RequestTexts.cut(Redactor.redact(name), 40, bytes: 120) }

    func glance() -> Glance {
        var asking: [Glance.Chat] = [], working: [Glance.Chat] = []
        for s in state.sessions where s.info.isEnabled {
            let id = s.info.id, doing = shown(id)
            func chat(_ isAsking: Bool, _ since: Millis) -> Glance.Chat {
                .init(id: id, name: shortName(s.info.name), isAsking: isAsking, since: since)
            }
            if let r = state.requests.filter({ $0.isPublished && $0.request.status.isOpen && $0.request.sessionId == id }).map(\.request.createdAt).min() {
                asking.append(chat(true, r))
            } else if doing.phase == .waitingAtMac {
                asking.append(chat(true, doing.since))
            } else if doing.phase.isBusy {
                working.append(chat(false, workingSince[id] ?? doing.since))
            } else if doing.phase == .background {
                working.append(chat(false, doing.tasks?.compactMap(\.since).min() ?? doing.since))
            }
        }
        // Whoever waits longest, and what began last.
        asking.sort { ($0.since, $0.id) < ($1.since, $1.id) }
        working.sort { ($0.since, $0.id) > ($1.since, $1.id) }
        let accounts = (usageReport()?.accounts ?? []).prefix(4).map { a in
            var a = a
            a.limits.removeAll { $0.model != nil }
            return a
        }
        return Glance(at: now, chats: Array((asking + working).prefix(Self.glanceChats)), asking: asking.count, working: working.count, accounts: accounts)
    }

    func tellGlance() {
        guard wantsGlance else { return glanceNews = GlanceNews() }
        let g = glance()
        readUsageForGlance(g)
        if isPhoneOnline {
            guard g.differs(from: glanceNews.told, percent: 1) else { return }
            post(.glance(g), ttl: 60)
            return glanceTold(g)
        }
        let isOld = g.working > 0 && now - (glanceNews.told?.at ?? 0) >= Self.glanceRenewal
        let isOther = g.differs(from: glanceNews.told, percent: nil)
        guard isOther || isOld || g.differs(from: glanceNews.told, percent: 5) else { return glanceNews.differsSince = nil }
        let since = glanceNews.differsSince ?? now
        glanceNews.differsSince = since
        glanceNews.pushedAt.removeAll { now - $0 >= 3_600_000 }
        // Between two turns there is a moment in which nothing happens.
        guard let token = state.phone?.hello.alertToken, now - since >= Self.glanceSettling, glanceNews.pushedAt.count < Self.glancePushes,
              now - (glanceNews.pushedAt.last ?? 0) >= (isOther ? Self.glancePause : Self.glanceRenewal) else { return }
        glanceNews.pushedAt.append(now)
        push(.background, token: token, collapseId: "glance", expiresAt: now + Self.glanceRenewal) { try PushPayload.glance(g, channel: $0) }
        glanceTold(g)
    }

    /// Goes along with a notification.
    func glanceForAlert() -> Glance? {
        guard wantsGlance else { return nil }
        let g = glance()
        // The open app hears of it over the relay, which is surer.
        if !isPhoneOnline { glanceTold(g) }
        return g
    }

    private func glanceTold(_ g: Glance) {
        glanceNews.told = g
        glanceNews.differsSince = nil
    }

    /// Only while something uses it up, and once at the beginning.
    private func readUsageForGlance(_ g: Glance) {
        guard !isReadingUsage, now - (glanceUsageAt ?? 0) >= Self.glanceUsageLife, now - (usageReadAt ?? 0) >= Self.glanceUsageLife, g.working > 0 || usageReadAt == nil else { return }
        glanceUsageAt = now
        Task { await self.readUsage() }
    }
}

extension Glance {
    /// The times alone do not count. `percent`: from how many points on a limit counts; nil: the limits do not.
    func differs(from other: Glance?, percent: Double?) -> Bool {
        guard let other else { return true }
        if (asking, working) != (other.asking, other.working) || chats.map({ [$0.id, $0.name, "\($0.isAsking)"] }) != other.chats.map({ [$0.id, $0.name, "\($0.isAsking)"] }) { return true }
        guard let percent else { return false }
        guard accounts.map(\.id) == other.accounts.map(\.id) else { return true }
        return zip(accounts, other.accounts).contains { a, b in
            a.limits.map(\.id) != b.limits.map(\.id) || zip(a.limits, b.limits).contains { abs($0.percent - $1.percent) >= percent || abs(($0.resetsAt ?? 0) - ($1.resetsAt ?? 0)) > 5 * 60_000 }
        }
    }
}
