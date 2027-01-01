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
    static let projects = NSHomeDirectory() + "/.claude/projects"
    private static let farthest = 60 << 20, chunk = 4 << 20

    /// One thing that was said or done. `at`: when, as Claude Code wrote it; such times sort as text.
    struct Entry {
        var at: String?
        var text: String
        var isSummary = false
    }

    static func tell(_ session: String, longest: Int = longest, projects: String = projects) -> String {
        entries(session, longest: longest, projects: projects).map(\.text).joined(separator: "\n")
    }

    /// The newest last. `after`: nothing that is as old as this. `isTalkOnly`: without the results of tools.
    static func entries(_ session: String, longest: Int = longest, after: String? = nil, isTalkOnly: Bool = false, endsAtSummary: Bool = false, projects: String = projects) -> [Entry] {
        // It becomes part of a path.
        guard UUID(uuidString: session) != nil, let path = StepDetails.transcript(of: session, in: projects), let file = FileHandle(forReadingAtPath: path), let size = try? file.seekToEnd() else { return [] }
        defer { try? file.close() }
        var end = size, rest = Data(), found: [Entry] = [], length = 0, isDone = false, old = 0
        while end > 0, size - end < farthest, length < longest, !isDone {
            let start = end > UInt64(chunk) ? end - UInt64(chunk) : 0
            guard (try? file.seek(toOffset: start)) != nil, let data = try? file.read(upToCount: Int(end - start)) else { break }
            var lines = (data + rest).split(separator: 10, omittingEmptySubsequences: true)
            end = start
            // The first one may have begun before this piece.
            rest = start > 0 && !lines.isEmpty ? Data(lines.removeFirst()) : Data()
            for line in lines.reversed() {
                guard length < longest, !isDone, let j = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any], let text = entry(j, isTalkOnly: isTalkOnly) else { continue }
                let at = j["timestamp"] as? String, isSummary = j["isCompactSummary"] as? Bool == true
                if let after, let at, at <= after {
                    // After a compaction a few older lines may stand between the new ones.
                    old += 1
                    isDone = old > 40
                    continue
                }
                found.append(Entry(at: at, text: text, isSummary: isSummary))
                length += text.count + 1
                if endsAtSummary, isSummary { isDone = true }
            }
        }
        return found.reversed()
    }

    /// The newest of them, whole, as many as fit. Of a single one that is too long, its end.
    static func end(of entries: [Entry], _ limit: Int) -> String {
        var out: [String] = [], length = 0
        for e in entries.reversed() {
            guard length + e.text.count <= limit else {
                if out.isEmpty { out.append("[…] " + e.text.suffix(limit)) }
                break
            }
            out.append(e.text)
            length += e.text.count + 1
        }
        return out.reversed().joined(separator: "\n")
    }

    /// Folders that the session has worked in lately, the newest first.
    static func places(in story: String) -> [String] {
        var found: [String] = []
        for line in story.suffix(150_000).split(separator: "\n").reversed() where line.contains("  did ") {
            guard let m = line.firstMatch(of: /did (?:Edit|Write|MultiEdit): .*?(\/[^|]+)\/[^\/|]+|did Bash: .*?\bcd "?(\/[^\s;&|"']+)/), let p = (m.1 ?? m.2).map(String.init), !found.contains(p) else { continue }
            found.append(p)
            if found.count == 12 { break }
        }
        return found
    }

    /// Nil: nothing that was said or done. Each part is free of secrets by itself: once it is cut, nobody can tell a key by how it begins.
    static func entry(_ j: [String: Any], isTalkOnly: Bool = false) -> String? {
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
                if isTalkOnly { return nil }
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
        let files = briefs, projects = deps.projects
        return LookPlace(folders: { await Self.folders(of: s.cwd, story: $0) }, map: { await ProjectReader.map(of: $0) }, names: { await ProjectReader.names(in: $0) }, open: { await ProjectReader.open($0, in: $1) }, facts: { [weak self] in await self?.facts(id) ?? "" }, story: { n in
            await offPool { Story.tell(id, longest: n, projects: projects) }
        }, memory: { await offPool { files.memory(of: id, projects: projects) } }, clean: Redactor.redact)
    }

    /// The whole project, also when the session was started in one of its folders, and the copy of it where the work is done.
    static func folders(of cwd: String, story: String, home: String = NSHomeDirectory()) async -> [String] {
        guard let own = readable(cwd, home: home) else { return [] }
        let root = await Git.root(of: own)
        let folder = root.flatMap { readable($0, home: home) } ?? own
        guard root != nil, let first = await Git.beginnings(of: folder) else { return [folder] }
        var others: Set<String> = []
        for place in Story.places(in: story) {
            guard let copy = await Git.root(of: place).flatMap({ readable($0, home: home) }), !others.contains(copy) else { continue }
            // Whoever is back in their own folder has the newest code there.
            if copy == folder { break }
            // Another project is none of this session's business, however often it went there.
            guard await Git.beginnings(of: copy) == first else { others.insert(copy); continue }
            // It may only have looked at an older version there.
            guard await Git.lastChange(in: copy) > Git.lastChange(in: folder) else { others.insert(copy); continue }
            return [folder, copy]
        }
        return [folder]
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
        func time(_ d: Date) -> String { d.formatted(Date.FormatStyle(date: .complete, time: .shortened, locale: Language.current.locale)) }
        var out = ["Now: \(time(clock))", "Session: \(s.info.name)"]
        let doing = shown(id)
        out.append("The session itself: \(doing.phase.isBusy ? "works right now\(doing.text.map { " (\($0))" } ?? "")" : "waits, does nothing at the moment")")
        if let g = await Git.state(of: s.cwd) {
            out.append("Git: branch \(g.branch ?? "none"), \(g.files) files not committed (+\(g.added) -\(g.removed)), \(g.unpushed.map { "\($0) commits not pushed" } ?? "the branch exists only on this Mac")")
            out += g.changes.prefix(40).map { "  \($0.kind.rawValue) \($0.path) +\($0.added) -\($0.removed)" }
            if let log = await Git.latest(in: s.cwd) { out.append("Latest commits:\n\(log)") }
        }
        // The question is often about these, and the answer must not be from yesterday.
        // Asking for them takes seconds, so it is done while the call begins.
        if usageReadAt.map({ now - $0 < Self.callUsageLife }) != true { await tellUsage() }
        for a in usageReport()?.accounts ?? [] {
            let limits = a.limits.map { l in
                "\(l.id == UsageLimit.session ? "5-hour limit" : l.id.hasPrefix(UsageLimit.weekly) ? "weekly limit\(l.model.map { " for \($0) alone" } ?? "")" : l.id) \(l.percent.formatted())% used\(l.resetsAt.map { ", starts anew \(time(Date(timeIntervalSince1970: Double($0) / 1000)))" } ?? "")"
            }
            out.append("Claude account \(a.id)\(a.plan.map { " (\($0))" } ?? ""): \(limits.isEmpty ? "nothing known about its limits" : limits.joined(separator: "; ") + ". It has no other limits. Known since \(time(Date(timeIntervalSince1970: Double(a.at) / 1000)))")")
        }
        return Redactor.redact(out.joined(separator: "\n"))
    }
}
