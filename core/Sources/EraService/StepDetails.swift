import EraCore
import Foundation

/// What stands behind one step, for the user who taps it: a change, a file that was read, a command and what came out.
/// It is looked up in the conversation that Claude Code keeps on this Mac, and only when it is asked for.
enum StepDetails {
    static let maxText = 40_000
    /// The step belongs to a turn that is under way or just over, so it stands near the end of the file.
    private static let farthest = 200 << 20, chunk = 4 << 20

    static func find(_ q: StepQuery, projects: String = NSHomeDirectory() + "/.claude/projects") -> StepDetail {
        var out = StepDetail(sessionId: q.sessionId, toolUse: q.toolUse, parts: [])
        // Both become part of a path or are looked for, so they are what they claim to be.
        guard UUID(uuidString: q.sessionId) != nil, q.toolUse.wholeMatch(of: /[A-Za-z0-9_\-]{8,100}/) != nil, let file = transcript(of: q.sessionId, in: projects),
              let (use, result, patch) = entries(q.toolUse, in: file) else { return out }
        let input = use["input"] as? [String: Any] ?? [:], tool = use["name"] as? String ?? ""
        out.parts = parts(tool, input, result.map(text), isFailed: result?["is_error"] as? Bool ?? false, patch).filter { !$0.text.isEmpty || $0.language != "text" && StepDetails.isPicture($0.title) }.map(shown)
        out.isRunning = result == nil
        return out
    }

    /// Without secrets, and no longer than a phone can show.
    static func shown(_ p: StepDetail.Part) -> StepDetail.Part {
        var p = p
        let safe = Redactor.redact(p.text)
        p.rows = p.rows?.map { row in
            var row = row
            row.text = Redactor.redact(row.text); row.object = row.object.map(Redactor.redact); row.now = row.now.map(Redactor.redact)
            return row
        }
        p.text = safe.count > maxText ? String(safe.prefix(maxText)) + "\n\n" + tx("[… \(safe.count - maxText) more characters; all of it is on your Mac]", tr: "[… \(safe.count - maxText) karakter daha var; tamamı Mac'te]") : safe
        return p
    }

    /// What Claude itself saw: the file may be gone or another one by now.
    static func pictures(_ q: StepQuery, projects: String = NSHomeDirectory() + "/.claude/projects") -> [(name: String, data: Data)] {
        guard UUID(uuidString: q.sessionId) != nil, q.toolUse.wholeMatch(of: /[A-Za-z0-9_\-]{8,100}/) != nil, let file = transcript(of: q.sessionId, in: projects),
              let (use, result, _) = entries(q.toolUse, in: file) else { return [] }
        let path = (use["input"] as? [String: Any])?["file_path"] as? String ?? ""
        return (result?["content"] as? [[String: Any]] ?? []).compactMap { block -> Data? in
            guard block["type"] as? String == "image", let text = (block["source"] as? [String: Any])?["data"] as? String else { return nil }
            return Data(base64Encoded: text)
        }.prefix(10).enumerated().map { i, d in (path.isEmpty ? "gorsel-\(i + 1).png" : (path as NSString).lastPathComponent, d) }
    }

    static func isPicture(_ name: String) -> Bool { ["png", "jpg", "jpeg", "gif", "webp", "heic"].contains((name as NSString).pathExtension.lowercased()) }

    static func transcript(of session: String, in projects: String) -> String? {
        let all = (try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? []
        return all.map { "\(projects)/\($0)/\(session).jsonl" }.filter(FileManager.default.fileExists)
            .max { modified($0) < modified($1) }
    }

    private static func modified(_ path: String) -> Date { (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? .distantPast }

    /// From the end to the beginning: the result stands behind the call. Nil: it is not there.
    static func entries(_ id: String, in path: String) -> (use: [String: Any], result: [String: Any]?, patch: [[String: Any]])? {
        var result: [String: Any]?, use: [String: Any]?, patch: [[String: Any]] = [], pieces = 0
        search(id, in: path) { j, blocks in
            use = use ?? blocks.first { $0["type"] as? String == "tool_use" && $0["id"] as? String == id }
            if let found = blocks.first(where: { $0["type"] as? String == "tool_result" && $0["tool_use_id"] as? String == id }) {
                result = found
                patch = (j["toolUseResult"] as? [String: Any])?["structuredPatch"] as? [[String: Any]] ?? []
            }
            return use != nil && result != nil
        } isEnough: {
            // A call may be written once more behind its result. One that still runs has none.
            if use != nil { pieces += 1 }
            return pieces == 2
        }
        return use.map { ($0, result, patch) }
    }

    /// Entries of the conversation in which the word stands, the newest first, until one is taken. `isEnough` is asked after each piece of the file.
    static func search(_ word: String, in path: String, _ take: (_ entry: [String: Any], _ blocks: [[String: Any]]) -> Bool, isEnough: () -> Bool = { false }) {
        guard let file = FileHandle(forReadingAtPath: path), let size = try? file.seekToEnd() else { return }
        defer { try? file.close() }
        let mark = Data(word.utf8)
        var end = size, rest = Data()
        while end > 0, size - end < farthest {
            let start = end > UInt64(chunk) ? end - UInt64(chunk) : 0
            guard (try? file.seek(toOffset: start)) != nil, let data = try? file.read(upToCount: Int(end - start)) else { return }
            var lines = (data + rest).split(separator: 10, omittingEmptySubsequences: true)
            end = start
            // The first one may have begun before this piece.
            rest = start > 0 && !lines.isEmpty ? Data(lines.removeFirst()) : Data()
            for line in lines.reversed() where line.range(of: mark) != nil {
                guard let j = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
                if take(j, (j["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []) { return }
            }
            if isEnough() { return }
        }
    }

    private static func text(_ result: [String: Any]) -> String {
        if let s = result["content"] as? String { return s }
        return (result["content"] as? [[String: Any]] ?? []).compactMap { b in
            switch b["type"] as? String {
            case "text": b["text"] as? String
            // They come by themselves.
            case "image": nil
            default: tx("[file]", tr: "[dosya]")
            }
        }.joined(separator: "\n")
    }

    private static func parts(_ tool: String, _ input: [String: Any], _ result: String?, isFailed: Bool, _ patch: [[String: Any]]) -> [StepDetail.Part] {
        func s(_ key: String) -> String { input[key] as? String ?? "" }
        let path = s("file_path").isEmpty ? s("notebook_path") : s("file_path"), shown = path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        let ending = (path as NSString).pathExtension
        let output = StepDetail.Part(title: isFailed ? tx("Error", tr: "Hata") : tx("Result", tr: "Sonuç"), text: result ?? "", language: "text")
        switch tool {
        case "Read" where !isFailed: return [.init(title: shown, text: withoutNumbers(result ?? ""), language: ending)]
        case "Write": return [.init(title: shown, text: s("content"), language: ending)] + (isFailed ? [output] : [])
        case "Edit", "MultiEdit":
            // With the lines around it, as Claude Code noted it.
            let hunks = patch.compactMap { $0["lines"] as? [String] }.filter { !$0.isEmpty }
            if !hunks.isEmpty {
                return hunks.enumerated().map { i, lines in .init(title: i == 0 ? shown : "", text: lines.map { $0.prefix(1) + " " + $0.dropFirst() }.joined(separator: "\n"), language: "diff") }
            }
            let edits = input["edits"] as? [[String: Any]] ?? [input]
            return edits.enumerated().map { i, e in
                .init(title: i == 0 ? shown : "", text: difference(e["old_string"] as? String ?? "", e["new_string"] as? String ?? ""), language: "diff")
            } + (isFailed ? [output] : [])
        case "NotebookEdit": return [.init(title: shown, text: s("new_source"), language: "python")] + (isFailed ? [output] : [])
        case "Bash", "Monitor": return [.init(title: tx("Command", tr: "Komut"), text: s("command"), language: "bash"), .init(title: isFailed ? tx("Error", tr: "Hata") : tx("Output", tr: "Çıktı"), text: result ?? "", language: "text")]
        case "Agent", "Task": return [.init(title: tx("Task", tr: "Görev"), text: s("prompt"), language: "text"), output]
        default:
            let json = input.isEmpty ? nil : try? JSONSerialization.data(withJSONObject: input, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            return [.init(title: tx("Input", tr: "Verilen bilgi"), text: json.map { String(decoding: $0, as: UTF8.self) } ?? "", language: "json"), output]
        }
    }

    /// Claude Code writes the number of its line before each.
    static func withoutNumbers(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.replacing(/^\s*\d+[\t→]/, with: "", maxReplacements: 1) }.joined(separator: "\n")
    }

    /// Lines that went, lines that came, and those between them that stayed.
    static func difference(_ old: String, _ new: String) -> String {
        let a = old.split(separator: "\n", omittingEmptySubsequences: false).map(String.init), b = new.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        // Comparing takes longer the more lines there are.
        guard !old.isEmpty, a.count + b.count < 3_000 else { return ((old.isEmpty ? [] : a.map { "- " + $0 }) + b.map { "+ " + $0 }).joined(separator: "\n") }
        var gone: Set<Int> = [], came: Set<Int> = []
        for c in b.difference(from: a) {
            switch c {
            case .remove(let i, _, _): gone.insert(i)
            case .insert(let i, _, _): came.insert(i)
            }
        }
        var out: [String] = [], i = 0, k = 0
        while i < a.count || k < b.count {
            if i < a.count, gone.contains(i) { out.append("- " + a[i]); i += 1 }
            else if k < b.count, came.contains(k) { out.append("+ " + b[k]); k += 1 }
            else { if i < a.count { out.append("  " + a[i]) }; i += 1; k += 1 }
        }
        return out.joined(separator: "\n")
    }
}

extension Service {
    func tellStep(_ q: StepQuery) {
        guard session(q.sessionId)?.info.isEnabled == true else { return }
        // A call is always named like this, a task in the background never.
        guard q.toolUse.hasPrefix("toolu_") else {
            let running = (life[q.sessionId]?.doing?.tasks ?? []).map(\.id)
            Task { self.post(.stepDetail(await Self.aside { TaskDetails.find(q, running: running) }), ttl: 60) }
            return
        }
        Task {
            // The file can be large.
            var (detail, found) = await Self.aside { (StepDetails.find(q), StepDetails.pictures(q)) }
            let pictures = found.isEmpty ? [] : await self.uploaded(found, q.toolUse)
            // A picture that was read has only its path beside it.
            let title = detail.parts.first.map { $0.text.isEmpty ? $0.title : "" } ?? ""
            if !title.isEmpty { detail.parts.removeFirst() }
            detail.parts += pictures.enumerated().map { i, p in .init(title: i == 0 ? title : "", text: "", language: "image", picture: p) }
            if pictures.count < found.count { detail.parts.append(.init(title: "", text: tx("The picture couldn't be sent. Try again in a moment.", tr: "Görsel şu an gönderilemedi. Biraz sonra yeniden dene."), language: "text")) }
            self.post(.stepDetail(detail), ttl: 60)
        }
    }

    private static func aside<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { done in Thread.detachNewThread { done.resume(returning: work()) } }
    }

    private func uploaded(_ found: [(name: String, data: Data)], _ toolUse: String) async -> [Attachment] {
        // The relay keeps them for a week.
        if let old = stepPictures[toolUse], now - old.at < 86_400_000 { return old.pictures }
        guard let link else { return [] }
        let home = home, ready = await Self.aside { found.compactMap { Pictures.prepare($0.data, name: $0.name, home: home) } }
        var out: [Attachment] = []
        for p in ready {
            guard let blob = try? await link.upload(p.data) else { return out }
            out.append(Attachment(id: blob, number: out.count + 1, name: p.name, mime: p.mime, size: p.data.count, width: p.width, height: p.height))
        }
        if stepPictures.count > 100 { stepPictures = [:] }
        stepPictures[toolUse] = (now, out)
        return out
    }

    /// A small square for each picture that was read. Once: the phone keeps it.
    func sendPreviews(_ g: StepGroup) {
        for step in g.steps where step.isDone && step.kind == .read && StepDetails.isPicture(step.object ?? "") {
            guard let id = step.toolUse, life[g.sessionId]?.previewed.contains(id) != true else { continue }
            life[g.sessionId, default: Life()].previewed.insert(id)
            let home = home, q = StepQuery(sessionId: g.sessionId, toolUse: id)
            Task {
                // The conversation is written a moment after the step is over.
                for wait in [0, 1, 3, 8] {
                    try? await Task.sleep(for: .seconds(wait))
                    guard let small = await Self.aside({ StepDetails.pictures(q).first.flatMap { Pictures.preview($0.data, home: home) } }) else { continue }
                    return self.post(.stepPreview(StepPreview(sessionId: q.sessionId, toolUse: q.toolUse, data: small)))
                }
            }
        }
    }
}
