import EraCore
import Foundation

/// The limits of the account that `claude` itself uses, asked of Claude Code the way its own apps ask it. No model does any work for it,
/// and the login stays where it is.
enum UsageReader {
    private struct Line: Decodable {
        struct Reply: Decodable { var request_id: String; var response: Body? }
        struct Body: Decodable { var account: Account?; var rate_limits: Limits? }
        struct Account: Decodable { var email, subscriptionType: String? }
        struct Limits: Decodable { var five_hour, seven_day: Window?; var model_scoped: [Window]? }
        struct Window: Decodable { var utilization, utilization_precise: Double?; var resets_at, display_name: String? }
        var type: String
        var response: Reply?
    }

    static func read(claude: String) async -> AccountUsage? {
        // Without the last word it goes through every chat of the last week first, for ten seconds.
        let out = await ClaudeQuestions.ask(claude, model: nil, [("who", #"{"subtype":"initialize"}"#), ("usage", #"{"subtype":"get_usage","skip_behaviors":true}"#)])
        return parse(out, now: .now)
    }

    static func parse(_ out: Data, now: Millis) -> AccountUsage? {
        let replies = out.split(separator: 10).compactMap { try? JSONDecoder().decode(Line.self, from: Data($0)) }.filter { $0.type == "control_response" }.compactMap(\.response)
        guard let who = replies.first(where: { $0.request_id == "who" })?.response?.account, let email = who.email, !email.isEmpty,
              let l = replies.first(where: { $0.request_id == "usage" })?.response?.rate_limits else { return nil }
        func limit(_ w: Line.Window?, _ id: String, model: String? = nil) -> UsageLimit? {
            guard let w, let percent = w.utilization_precise ?? w.utilization, percent.isFinite else { return nil }
            return UsageLimit(id: id, percent: max(0, percent), resetsAt: w.resets_at.flatMap(date), model: model)
        }
        let limits = [limit(l.seven_day, UsageLimit.weekly), limit(l.five_hour, UsageLimit.session)].compactMap(\.self)
            + (l.model_scoped ?? []).compactMap { w in w.display_name.flatMap { limit(w, "\(UsageLimit.weekly):\($0)", model: $0) } }
        return limits.isEmpty ? nil : AccountUsage(id: email, plan: who.subscriptionType, limits: limits, at: now, isAsked: true)
    }

    static func date(_ s: String) -> Millis? {
        let plain = Date.ISO8601FormatStyle(), exact = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return ((try? plain.parse(s)) ?? (try? exact.parse(s))).map { Millis($0.timeIntervalSince1970 * 1000) }
    }
}

/// Puts questions to Claude Code that need no conversation.
enum ClaudeQuestions {
    /// `questions`: an id and the request, as JSON. Returns what it writes, a line for each answer.
    static func ask(_ claude: String, model: String?, _ questions: [(id: String, request: String)]) async -> Data {
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("era-questions")
        try? FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let lines = questions.map { #"{"type":"control_request","request_id":"\#($0.id)","request":\#($0.request)}"# + "\n" }.joined()
        // The plugins and hooks of the user have no part in this.
        return await Tools.run(claude, ["-p"] + (model.map { ["--model", $0] } ?? []) + ["--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                                        "--setting-sources", "project", "--strict-mcp-config", "--no-session-persistence"],
                               folder: empty, input: Data(lines.utf8), timeout: 30).out
    }
}

extension Service {
    /// As long as the user looks, the phone asks again and again.
    static let usageLife: Millis = 15_000, watchingTime: Millis = 60_000
    /// Good enough for what is said in a call.
    static let callUsageLife: Millis = 600_000

    func tellUsage() async {
        usageAskedAt = now
        // What is known already is on the screen at once.
        if let known = usageReport() { post(.usageReport(known), ttl: Self.startLife) }
        if usageReadAt.map({ now - $0 < Self.usageLife }) == true || isReadingUsage { return }
        guard let claude = Tools.claude(configured: config.claudePath) else { return post(.usageReport(usageReport() ?? UsageReport(accounts: [])), ttl: Self.startLife) }
        await readUsage(claude)
        post(.usageReport(usageReport() ?? UsageReport(accounts: [])), ttl: Self.startLife)
    }

    func readUsage(_ claude: String? = nil) async {
        guard !isReadingUsage, let claude = claude ?? Tools.claude(configured: config.claudePath) else { return }
        isReadingUsage = true
        defer { isReadingUsage = false }
        if let read = await deps.starter.usage(claude: claude) {
            usageReadAt = now
            var all = (state.usage ?? []).filter { $0.id != read.id }
            // Signed in with another one since.
            for i in all.indices { all[i].isAsked = nil }
            state.usage = [read] + all
            changed()
        } else { log.write("claude did not say how much was used") }
    }

    func usageReport() -> UsageReport? {
        // After a week every limit has begun anew.
        var all = (state.usage ?? []).filter { $0.isAsked == true || now - $0.at < 7 * 86_400_000 }
        // One that has not told anything yet is named too.
        for account in Set((state.accounts ?? [:]).values).sorted() where !account.isEmpty && !all.contains(where: { $0.id == account }) { all.append(AccountUsage(id: account, limits: [], at: 0)) }
        return all.isEmpty ? nil : UsageReport(accounts: all)
    }

    /// A session has got an answer, and with it how much its account has used. `account`: only the Claude app names it; any other session uses the one of `claude`.
    /// `isOld`: from an answer that the session got before it told.
    func learnUsage(_ limits: [UsageLimit], account: String?, of id: String, isOld: Bool) {
        let account = account ?? state.usage?.first { $0.isAsked == true }?.id
        guard let account, !account.isEmpty, account.count <= 200, let s = session(id) else { return }
        let limits = limits.filter { $0.id.count <= 60 && $0.percent.isFinite && $0.percent >= 0 }
        guard !limits.isEmpty else { return }
        let at = isOld ? min(now, s.info.lastActivityAt) : now
        var all = state.usage ?? []
        let i = all.firstIndex { $0.id == account } ?? { all.append(AccountUsage(id: account, limits: [], at: 0)); return all.count - 1 }()
        let before = all[i]
        // Claude has taken this limit away from the account.
        if !isOld { all[i].limits.removeAll { l in l.model == nil && !limits.contains { $0.id == l.id } } }
        for l in limits {
            if let j = all[i].limits.firstIndex(where: { $0.id == l.id }) { all[i].limits[j] = all[i].limits[j].with(l) } else { all[i].limits.append(l) }
        }
        all[i].limits.sort { ($0.id != UsageLimit.weekly ? 1 : 0, $0.id) < ($1.id != UsageLimit.weekly ? 1 : 0, $1.id) }
        // Something that was older than what is known says nothing about now.
        if limits.allSatisfy(all[i].limits.contains) { all[i].at = max(all[i].at, at) }
        guard all[i] != before else { return }
        state.usage = all
        changed()
        if let asked = usageAskedAt, now - asked < Self.watchingTime, let report = usageReport() { post(.usageReport(report), ttl: Self.startLife) }
    }
}
