import EraCore
import Foundation
import os

/// What stands behind something that goes on in the background: the newest lines of a command, or what a helper has done so far.
/// It is read where Claude Code itself keeps it, and only when it is asked for.
enum TaskDetails {
    /// So much of the end of a file is read.
    private static let tail: UInt64 = 2 << 20
    private static let lines = 200, steps = 40

    /// How it began. Kept, because that may be far up in a long conversation, and somebody who looks asks again and again.
    private struct Start: Sendable { var command, path, run, summary: String?, at: Date? }
    private static let starts = OSAllocatedUnfairLock<[String: Start]>(initialState: [:])

    /// `running`: what goes on in this session at the moment.
    static func find(_ q: StepQuery, running: [String], projects: String = NSHomeDirectory() + "/.claude/projects") -> StepDetail {
        let id = q.toolUse, isRunning = running.contains(id)
        var out = StepDetail(sessionId: q.sessionId, toolUse: id, parts: [], isRunning: isRunning, state: isRunning ? .running : nil)
        // Both become part of a path or are looked for, so they are what they claim to be.
        guard UUID(uuidString: q.sessionId) != nil, id.wholeMatch(of: name) != nil, let file = StepDetails.transcript(of: q.sessionId, in: projects) else { return out }
        let folder = String(file.dropLast(".jsonl".count)) + "/subagents", helper = "\(folder)/agent-\(id).jsonl", runs = "\(folder)/workflows"
        if FileManager.default.fileExists(atPath: helper) {
            out.parts = parts(ofHelper: helper)
            (out.since, out.until) = (born(helper)?.millis, isRunning ? nil : modified(helper).millis)
            if !isRunning { out.state = end(of: id, in: file) }
        } else if let run = (try? FileManager.default.contentsOfDirectory(atPath: runs))?.first(where: { FileManager.default.fileExists(atPath: "\(runs)/\($0)/agent-\(id).jsonl") }) {
            // One of a workflow.
            let began = running.lazy.compactMap { start(of: $0, in: file, folder) }.first { $0.run == run }
            let row = helpers(in: "\(runs)/\(run)", since: began.map { $0.at ?? .distantPast }).first { $0.id == id }
            out.parts = parts(ofHelper: "\(runs)/\(run)/agent-\(id).jsonl")
            (out.state, out.since, out.until, out.isRunning) = (row?.state, row?.since, row?.until, row?.state == .running)
        } else if let start = start(of: id, in: file, folder) {
            out.since = start.at?.millis
            if !isRunning { out.state = end(of: id, in: file) }
            if let run = start.run {
                let rows = helpers(in: "\(runs)/\(run)", since: isRunning ? start.at ?? .distantPast : nil)
                out.parts = [list(rows), .init(title: tx("Task", tr: "Görev"), text: start.summary ?? "", language: "markdown")]
                if !isRunning { out.until = rows.compactMap(\.until).max() }
            } else {
                // Of a watch nobody says where its lines are.
                let written = start.path.map(output(in:)).map { $0.isEmpty ? tx("It hasn't written anything yet.", tr: "Henüz bir şey yazmadı.") : $0 }
                out.parts = [.init(title: tx("Latest output", tr: "Son çıktı"), text: written ?? "", language: "text"),
                             .init(title: tx("Command", tr: "Komut"), text: start.command ?? "", language: "bash")]
                if !isRunning, let path = start.path, FileManager.default.fileExists(atPath: path) { out.until = modified(path).millis }
            }
        }
        out.parts = out.parts.filter { !$0.text.isEmpty }.map(StepDetails.shown)
        return out
    }

    private static func parts(ofHelper path: String) -> [StepDetail.Part] {
        let (done, words) = work(in: path)
        return [.init(title: tx("What it has done", tr: "Yaptıkları"), text: done.map { [$0.since.map { clock($0.date) }, line($0)].compactMap(\.self).joined(separator: "  ") }.joined(separator: "\n"), language: "text", rows: done),
                .init(title: tx("Its last words", tr: "Son yazdığı"), text: words, language: "markdown"),
                .init(title: tx("Task", tr: "Görev"), text: order(in: path), language: "markdown")]
    }

    /// How it ended stands in the notice that Claude got.
    private static func end(of id: String, in path: String) -> StepDetail.State? {
        var state: StepDetail.State?
        StepDetails.search("<task-id>\(id)</task-id>", in: path) { entry, _ in
            guard let text = (entry["message"] as? [String: Any])?["content"] as? String ?? entry["content"] as? String, text.contains("<task-id>\(id)</task-id>"),
                  let word = text.firstMatch(of: /<status>(\w+)<\/status>/)?.1 else { return false }
            state = switch word { case "completed": .done; case "failed": .failed; default: .stopped }
            return true
        }
        return state
    }

    private static var name: Regex<Substring> { /[A-Za-z0-9_\-]{4,100}/ }

    /// The call that began it, and what Claude Code answered. A helper may have made it: then it stands in its conversation.
    private static func start(of id: String, in path: String, _ helpers: String) -> Start? {
        if let known = starts.withLock({ $0[path + id] }) { return known }
        let others = ((try? FileManager.default.contentsOfDirectory(atPath: helpers)) ?? []).filter { $0.hasSuffix(".jsonl") }.map { "\(helpers)/\($0)" }
            .filter { modified($0).timeIntervalSinceNow > -86_400 }.sorted { modified($0) > modified($1) }.prefix(20)
        for file in [path] + others {
            var found: Start?, call: String?
            StepDetails.search(id, in: file) { entry, blocks in
                guard let answer = entry["toolUseResult"] as? [String: Any], let use = blocks.first(where: { $0["type"] as? String == "tool_result" })?["tool_use_id"] as? String else { return false }
                let run = (answer["runId"] as? String).flatMap { $0.wholeMatch(of: name) != nil ? $0 : nil }
                // A plan has numbers of its own.
                guard answer["backgroundTaskId"] as? String == id || answer["taskId"] as? String == id && (run != nil || answer["timeoutMs"] != nil) else { return false }
                // Only the file that Claude Code made for this very task.
                let file = (answer["backgroundOutputPath"] as? String).flatMap { $0.hasSuffix("/tasks/\(id).output") && !$0.contains("/../") ? $0 : nil }
                (found, call) = (Start(path: file, run: run, summary: answer["summary"] as? String, at: time(entry)), use)
                return true
            }
            guard var start = found, let call else { continue }
            if start.run == nil { start.command = (StepDetails.entries(call, in: file)?.use["input"] as? [String: Any])?["command"] as? String }
            starts.withLock { [start] in
                if $0.count > 100 { $0 = [:] }
                $0[path + id] = start
            }
            return start
        }
        return nil
    }

    private static func born(_ path: String) -> Date? { try? FileManager.default.attributesOfItem(atPath: path)[.creationDate] as? Date }
    private static func modified(_ path: String) -> Date { (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? .distantPast }

    // MARK: A command

    private static func output(in path: String) -> String { readable(String(decoding: (end(of: path) ?? Data()).suffix(64 << 10), as: UTF8.self)) }

    /// As a terminal would show it in the end: without colours, and of a bar that is drawn over and over only the last.
    static func readable(_ text: String) -> String {
        let plain = text.replacing(/\u{1B}(\[[0-?]*[ -\/]*[@-~]|\][^\u{07}\u{1B}]*(\u{07}|\u{1B}\\)?|[@-Z\\-_])/, with: "").replacing("\r\n", with: "\n")
        let all = plain.split(separator: "\n", omittingEmptySubsequences: false).map { line in line.split(separator: "\r").last.map(String.init) ?? "" }
        return all.suffix(lines).joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    // MARK: Helpers

    /// Its steps, and the last thing it wrote.
    private static func work(in path: String) -> (done: [StepDetail.Row], words: String) {
        var done: [StepDetail.Row] = [], words = ""
        for j in entries(of: path) where j["type"] as? String == "assistant" {
            for block in (j["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? [] {
                switch block["type"] as? String {
                case "tool_use":
                    var row = step(block["name"] as? String ?? "", block["input"] as? [String: Any] ?? [:])
                    row.since = time(j)?.millis
                    done.append(row)
                case "text": if let t = block["text"] as? String, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { words = t }
                default: break
                }
            }
        }
        return (done.suffix(steps), words)
    }

    private static func time(_ entry: [String: Any]) -> Date? {
        (entry["timestamp"] as? String).flatMap { try? Date($0, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)) }
    }

    private static func line(_ row: StepDetail.Row) -> String { row.object.map { "\(row.text): \($0)" } ?? row.text }

    /// What it was asked to do is the first thing in its conversation.
    private static func order(in path: String) -> String {
        guard let file = FileHandle(forReadingAtPath: path) else { return "" }
        defer { try? file.close() }
        guard let first = (try? file.read(upToCount: 1 << 20))?.split(separator: 10, maxSplits: 1).first, let j = try? JSONSerialization.jsonObject(with: Data(first)) as? [String: Any] else { return "" }
        let content = (j["message"] as? [String: Any])?["content"]
        return content as? String ?? (content as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: "\n") ?? ""
    }

    private static func clock(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    static func step(_ tool: String, _ input: [String: Any]) -> StepDetail.Row {
        func s(_ key: String) -> String? { (input[key] as? String).flatMap { $0.isEmpty ? nil : RequestTexts.cut($0.replacing("\n", with: " "), 100) } }
        let file = s("file_path").map { ($0 as NSString).lastPathComponent }
        return switch tool {
        case "Bash", "Monitor": .init(kind: .run, text: s("description") ?? tx("Ran a command", tr: "Komut çalıştırdı"))
        case "Read": .init(kind: .read, text: tx("Read", tr: "Okudu"), object: file)
        case "Edit", "MultiEdit", "Write", "NotebookEdit": .init(kind: .edit, text: tx("Edited", tr: "Düzenledi"), object: file)
        case "Grep", "Glob": .init(kind: .search, text: tx("Searched files", tr: "Dosyalarda aradı"), object: s("pattern"))
        case "WebSearch": .init(kind: .web, text: tx("Searched the web", tr: "İnternette aradı"), object: s("query"))
        case "WebFetch": .init(kind: .web, text: tx("Read a page", tr: "Sayfa okudu"), object: s("url").flatMap { URL(string: $0)?.host() })
        case "Agent", "Task": .init(kind: .agent, text: tx("Started a helper", tr: "Yardımcı başlattı"), object: s("description"))
        // By these a helper hands over what it found.
        case "StructuredOutput", "SubagentHandback": .init(kind: .other, text: tx("Handed over its result", tr: "Sonucunu teslim etti"))
        default: .init(kind: .other, text: tx("Used a tool", tr: "Araç kullandı"), object: tool.hasPrefix("mcp__") ? tool.components(separatedBy: "__").dropFirst().joined(separator: " ").replacing("_", with: " ") : tool)
        }
    }

    /// Who is done, and what the others do. `since`: when the workflow began, or was taken up again. Nil: it does not run.
    private static func helpers(in folder: String, since: Date?) -> [StepDetail.Row] {
        var order: [(id: String, label: String)] = [], ends: [String: StepDetail.State] = [:]
        for j in entries(of: folder + "/journal.jsonl") {
            guard let id = j["agentId"] as? String, id.wholeMatch(of: name) != nil else { continue }
            switch j["type"] as? String {
            case "started": order.append((id, j["label"] as? String ?? tx("Helper", tr: "Yardımcı")))
            case "result": ends[id] = .done
            default: ends[id] = .failed
            }
        }
        return order.map { id, label in
            let file = "\(folder)/agent-\(id).jsonl", exists = FileManager.default.fileExists(atPath: file)
            // Taken up again, a workflow begins with new helpers. Those of before never get a result.
            let state = ends[id] ?? (since.map { !exists || modified(file) >= $0 } == true ? .running : .stopped)
            return .init(id: id, text: label, state: state, now: state == .running ? work(in: file).done.last.map(line) : nil,
                         since: born(file)?.millis, until: state == .running || !exists ? nil : modified(file).millis)
        }
    }

    private static func list(_ rows: [StepDetail.Row]) -> StepDetail.Part {
        let done = rows.count { $0.state == .done }, all = rows.count { $0.state != .stopped }
        let text = rows.map { row in
            switch row.state {
            case .done: "✓ \(row.text)"
            case .running: "• \(row.text)" + (row.now.map { "\n   \($0)" } ?? "")
            default: "✕ \(row.text)"
            }
        }
        return .init(title: tx("Helpers, \(done) of \(all) done", tr: "Yardımcılar, \(all) işten \(done) tanesi bitti"), text: text.joined(separator: "\n"), language: "text", rows: rows)
    }

    // MARK: Files

    private static func entries(of path: String) -> [[String: Any]] {
        (end(of: path) ?? Data()).split(separator: 10).compactMap { try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] }
    }

    private static func end(of path: String) -> Data? {
        guard let file = FileHandle(forReadingAtPath: path), let size = try? file.seekToEnd() else { return nil }
        defer { try? file.close() }
        try? file.seek(toOffset: size > tail ? size - tail : 0)
        return try? file.readToEnd() ?? Data()
    }
}

private extension Date {
    var millis: Millis { Millis(timeIntervalSince1970 * 1000) }
}
