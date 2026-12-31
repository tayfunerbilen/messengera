import EraCore
import EraVoice
import Foundation

/// Slow work that waits for the disk or keeps a core busy, away from the threads that everything else runs on.
func offPool<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { done in Thread.detachNewThread { done.resume(returning: work()) } }
}

/// What was written and done in a session, as plain text, for whoever looks something up during a call.
/// Claude Code keeps it on this Mac; it is read from its end, and only when somebody asks.
enum Story {
    /// Characters. A question about the work is hardly ever about more than the last days of it.
    static let longest = 400_000
    private static let farthest = 60 << 20, chunk = 4 << 20

    static func tell(_ session: String, projects: String = NSHomeDirectory() + "/.claude/projects") -> String {
        // It becomes part of a path.
        guard UUID(uuidString: session) != nil, let path = StepDetails.transcript(of: session, in: projects), let file = FileHandle(forReadingAtPath: path), let size = try? file.seekToEnd() else { return "" }
        defer { try? file.close() }
        var end = size, rest = Data(), entries: [String] = [], length = 0
        while end > 0, size - end < farthest, length < longest {
            let start = end > UInt64(chunk) ? end - UInt64(chunk) : 0
            guard (try? file.seek(toOffset: start)) != nil, let data = try? file.read(upToCount: Int(end - start)) else { break }
            var lines = (data + rest).split(separator: 10, omittingEmptySubsequences: true)
            end = start
            // The first one may have begun before this piece.
            rest = start > 0 && !lines.isEmpty ? Data(lines.removeFirst()) : Data()
            for line in lines.reversed() {
                guard length < longest, let j = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any], let entry = entry(j) else { continue }
                entries.append(entry)
                length += entry.count + 1
            }
        }
        return entries.reversed().joined(separator: "\n")
    }

    /// Nil: nothing that was said or done. Each part is free of secrets by itself: once it is cut, nobody can tell a key by how it begins.
    static func entry(_ j: [String: Any]) -> String? {
        guard let type = j["type"] as? String, type == "user" || type == "assistant", j["isSidechain"] as? Bool != true, j["isMeta"] as? Bool != true, let content = (j["message"] as? [String: Any])?["content"] else { return nil }
        let time = (j["timestamp"] as? String).flatMap { try? Date($0, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)) }
            .map { $0.formatted(.verbatim("\(day: .twoDigits).\(month: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)", locale: Locale(identifier: "tr_TR"), timeZone: .current, calendar: .init(identifier: .gregorian))) + " " } ?? ""
        let isSummary = j["isCompactSummary"] as? Bool == true
        let blocks = content as? [[String: Any]] ?? (content as? String).map { [["type": "text", "text": $0]] } ?? []
        let parts = blocks.compactMap { b -> String? in
            switch b["type"] as? String {
            case "text":
                let text = short(b["text"] as? String ?? "", isSummary ? 40_000 : 6_000)
                return text.isEmpty ? nil : "\(time)\(isSummary ? "SUMMARY OF EVERYTHING BEFORE" : type == "user" ? "USER" : "CLAUDE"): \(text)"
            case "tool_use":
                let input = b["input"] as? [String: Any] ?? [:]
                let what = ["description", "file_path", "command", "pattern", "query", "url", "prompt"].compactMap { k in (input[k] as? String).map { short($0, 300) } }.prefix(3).joined(separator: " | ")
                return "\(time)  did \(b["name"] as? String ?? "?"): \(what)"
            case "tool_result":
                let text = b["content"] as? String ?? (b["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
                // How a test or a build went stands at the end.
                let all = clean(text)
                return all.isEmpty ? nil : "  \(b["is_error"] as? Bool == true ? "failed" : "result"): \(all.count > 700 ? all.prefix(300) + " […] " + all.suffix(350) : all[...])"
            default: return nil
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    /// Of a very long text the middle is left out first; nothing of it is shown anyway.
    private static func clean(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.utf8.count > 100_000 else { return Redactor.redact(t) }
        return Redactor.redact(String(t.prefix(45_000))) + " […] " + Redactor.redact(String(t.suffix(20_000)))
    }

    private static func short(_ s: String, _ limit: Int) -> String {
        let t = clean(s)
        return t.count > limit ? t.prefix(limit) + " […]" : t
    }
}

extension Service {
    /// Where to look when the user asks something during a call about this session.
    func lookPlace(_ id: String) -> LookPlace? {
        guard let s = session(id) else { return nil }
        return LookPlace(folder: Self.readable(s.cwd), facts: { [weak self] in await self?.facts(id) ?? "" }, story: {
            await offPool { Story.tell(id) }
        }, clean: Redactor.redact)
    }

    /// A project, but not the home folder or anything around it: nobody asked to have all of that read.
    static func readable(_ cwd: String, home: String = NSHomeDirectory()) -> String? {
        let folder = URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path, home = URL(fileURLWithPath: home).resolvingSymlinksInPath().path
        guard cwd.hasPrefix("/"), folder != "/", !(home + "/").hasPrefix(folder + "/"), !["Desktop", "Documents", "Downloads", "Library"].contains(where: { folder == "\(home)/\($0)" }), !folder.hasPrefix(home + "/Library/"),
              !folder.hasPrefix(home + "/."), FileManager.default.fileExists(atPath: folder) else { return nil }
        return folder
    }

    /// How things stand right now, as far as this Mac knows.
    private func facts(_ id: String) async -> String {
        guard let s = session(id) else { return "" }
        let clock = Date(timeIntervalSince1970: Double(now) / 1000)
        func time(_ d: Date) -> String { d.formatted(Date.FormatStyle(date: .complete, time: .shortened, locale: Locale(identifier: "tr_TR"))) }
        var out = ["Now: \(time(clock))", "Session: \(s.info.name)"]
        let doing = shown(id)
        out.append("The session itself: \(doing.phase.isBusy ? "works right now\(doing.text.map { " (\($0))" } ?? "")" : "waits, does nothing at the moment")")
        if let g = await Git.state(of: s.cwd) {
            out.append("Git: branch \(g.branch ?? "none"), \(g.files) files not committed (+\(g.added) -\(g.removed)), \(g.unpushed.map { "\($0) commits not pushed" } ?? "the branch exists only on this Mac")")
            out += g.changes.prefix(40).map { "  \($0.kind.rawValue) \($0.path) +\($0.added) -\($0.removed)" }
            if let log = await Git.latest(in: s.cwd) { out.append("Latest commits:\n\(log)") }
        }
        // The question is often about these, and the answer must not be from yesterday.
        if usageReadAt.map({ now - $0 < Self.usageLife }) != true { await tellUsage() }
        for a in usageReport()?.accounts ?? [] {
            let limits = a.limits.map { l in
                "\(l.id == UsageLimit.session ? "5-hour limit" : l.id.hasPrefix(UsageLimit.weekly) ? "weekly limit\(l.model.map { " for \($0) alone" } ?? "")" : l.id) \(l.percent.formatted())% used\(l.resetsAt.map { ", starts anew \(time(Date(timeIntervalSince1970: Double($0) / 1000)))" } ?? "")"
            }
            out.append("Claude account \(a.id)\(a.plan.map { " (\($0))" } ?? ""): \(limits.isEmpty ? "nothing known about its limits" : limits.joined(separator: "; ") + ". It has no other limits. Known since \(time(Date(timeIntervalSince1970: Double(a.at) / 1000)))")")
        }
        return Redactor.redact(out.joined(separator: "\n"))
    }
}
