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
    private struct Start: Sendable { var command, path, run, summary: String? }
    private static let starts = OSAllocatedUnfairLock<[String: Start]>(initialState: [:])

    static func find(_ q: StepQuery, isRunning: Bool, projects: String = NSHomeDirectory() + "/.claude/projects") -> StepDetail {
        var out = StepDetail(sessionId: q.sessionId, toolUse: q.toolUse, parts: [], isRunning: isRunning)
        // Both become part of a path or are looked for, so they are what they claim to be.
        guard UUID(uuidString: q.sessionId) != nil, q.toolUse.wholeMatch(of: name) != nil, let file = StepDetails.transcript(of: q.sessionId, in: projects) else { return out }
        let folder = String(file.dropLast(".jsonl".count)) + "/subagents", helper = "\(folder)/agent-\(q.toolUse).jsonl"
        if FileManager.default.fileExists(atPath: helper) {
            let (done, words) = work(in: helper)
            out.parts = [.init(title: tx("What it has done", tr: "Yaptıkları"), text: done.joined(separator: "\n"), language: "text"),
                         .init(title: tx("Its last words", tr: "Son yazdığı"), text: words, language: "text"),
                         .init(title: tx("Task", tr: "Görev"), text: order(in: helper), language: "text")]
        } else if let start = start(of: q.toolUse, in: file, folder) {
            if let run = start.run {
                out.parts = workflow(in: "\(folder)/workflows/\(run)") + [.init(title: tx("Task", tr: "Görev"), text: start.summary ?? "", language: "text")]
            } else {
                // Of a watch nobody says where its lines are.
                let written = start.path.map(output(in:)).map { $0.isEmpty ? tx("It hasn't written anything yet.", tr: "Henüz bir şey yazmadı.") : $0 }
                out.parts = [.init(title: tx("Latest output", tr: "Son çıktı"), text: written ?? "", language: "text"),
                             .init(title: tx("Command", tr: "Komut"), text: start.command ?? "", language: "bash")]
            }
        }
        out.parts = out.parts.filter { !$0.text.isEmpty }.map(StepDetails.shown)
        return out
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
                (found, call) = (Start(path: file, run: run, summary: answer["summary"] as? String), use)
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

    /// Of each step the time and what it was, and the last thing it wrote.
    private static func work(in path: String) -> (done: [String], words: String) {
        var done: [String] = [], words = ""
        for j in entries(of: path) where j["type"] as? String == "assistant" {
            let time = (j["timestamp"] as? String).flatMap { try? Date($0, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)) }
            for block in (j["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? [] {
                switch block["type"] as? String {
                case "tool_use": done.append([time.map(clock), step(block["name"] as? String ?? "", block["input"] as? [String: Any] ?? [:])].compactMap(\.self).joined(separator: "  "))
                case "text": if let t = block["text"] as? String, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { words = t }
                default: break
                }
            }
        }
        return (done.suffix(steps), words)
    }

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

    static func step(_ tool: String, _ input: [String: Any]) -> String {
        func s(_ key: String) -> String? { (input[key] as? String).flatMap { $0.isEmpty ? nil : RequestTexts.cut($0.replacing("\n", with: " "), 100) } }
        func of(_ words: String, _ object: String?) -> String { object.map { "\(words): \($0)" } ?? words }
        let file = s("file_path").map { ($0 as NSString).lastPathComponent }
        return switch tool {
        case "Bash", "Monitor": s("description") ?? tx("Ran a command", tr: "Komut çalıştırdı")
        case "Read": of(tx("Read", tr: "Okudu"), file)
        case "Edit", "MultiEdit", "Write", "NotebookEdit": of(tx("Edited", tr: "Düzenledi"), file)
        case "Grep", "Glob": of(tx("Searched files", tr: "Dosyalarda aradı"), s("pattern"))
        case "WebSearch": of(tx("Searched the web", tr: "İnternette aradı"), s("query"))
        case "WebFetch": of(tx("Read a page", tr: "Sayfa okudu"), s("url").flatMap { URL(string: $0)?.host() })
        case "Agent", "Task": of(tx("Started a helper", tr: "Yardımcı başlattı"), s("description"))
        default: of(tx("Used a tool", tr: "Araç kullandı"), tool.hasPrefix("mcp__") ? tool.components(separatedBy: "__").dropFirst().joined(separator: " ").replacing("_", with: " ") : tool)
        }
    }

    /// Who is done, and what the others do.
    private static func workflow(in folder: String) -> [StepDetail.Part] {
        var order: [(id: String, label: String)] = [], over: Set<String> = []
        for j in entries(of: folder + "/journal.jsonl") {
            guard let id = j["agentId"] as? String, id.wholeMatch(of: name) != nil else { continue }
            if j["type"] as? String == "started" { order.append((id, j["label"] as? String ?? tx("Helper", tr: "Yardımcı"))) } else { over.insert(id) }
        }
        guard !order.isEmpty else { return [] }
        let text = order.map { id, label in over.contains(id) ? "✓ \(label)" : "• \(label)" + (work(in: "\(folder)/agent-\(id).jsonl").done.last.map { "\n   \($0)" } ?? "") }
        let done = order.count { over.contains($0.id) }
        return [.init(title: tx("Helpers, \(done) of \(order.count) done", tr: "Yardımcılar, \(order.count) işten \(done) tanesi bitti"), text: text.joined(separator: "\n"), language: "text")]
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
