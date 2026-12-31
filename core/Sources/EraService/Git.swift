import EraCore
import Foundation

/// Reads how a project stands. Never writes, never fetches, and takes no lock that Claude's own git would stumble over.
enum Git {
    /// More than these are only counted.
    static let listed = 200
    /// New files whose lines are counted.
    private static let counted = 500
    private static let largest = 1_000_000
    private static let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

    /// Nil: no git project, or it could not be read.
    static func state(of folder: String) async -> GitState? {
        guard let root = await root(of: folder), let status = await git(["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all"], in: root) else { return nil }
        var (out, base) = parse(status)
        let numbers = await git(["diff", base, "--numstat", "-z", "-M"] + plain, in: root).map(counts) ?? [:]
        for (i, c) in out.changes.enumerated() {
            if c.kind == .new, numbers[c.path] == nil {
                if i < counted { out.changes[i].added = lines(root + "/" + c.path) }
            } else if let n = numbers[c.path] { (out.changes[i].added, out.changes[i].removed) = n }
        }
        out.files = out.changes.count
        out.added = out.changes.reduce(0) { $0 + $1.added }
        out.removed = out.changes.reduce(0) { $0 + $1.removed }
        out.changes = Array(out.changes.prefix(listed))
        base = await git(["remote", "get-url", "origin"], in: root) ?? ""
        out.page = page(of: base.trimmingCharacters(in: .whitespacesAndNewlines))
        return out
    }

    /// The latest commits, one per line.
    static func latest(in folder: String) async -> String? { await git(["log", "-15", "--date=format:%d.%m. %H:%M", "--format=%h %ad %s"], in: folder) }

    /// What is new in one file. Empty: it has no change any more. Only files that git itself names are opened.
    static func change(_ path: String, in folder: String) async -> [StepDetail.Part] {
        await change(of: path, in: folder).map { var p = $0; p.text = Redactor.redact(p.text); return p }
    }

    private static func change(of path: String, in folder: String) async -> [StepDetail.Part] {
        guard let root = await root(of: folder), let status = await git(["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all"], in: root) else { return [] }
        let (state, base) = parse(status)
        guard let c = state.changes.first(where: { $0.path == path }) else { return [] }
        let diff = await git(["diff", base, "--no-color"] + plain + ["--", ":(literal)" + path], in: root) ?? ""
        if diff.isEmpty, c.kind == .new {
            guard let text = text(root + "/" + path) else { return [note(tx("This file can't be shown here.", tr: "Bu dosyanın içi burada gösterilemiyor."))] }
            return [.init(title: path, text: shortened(text.isEmpty ? "" : text.split(separator: "\n", omittingEmptySubsequences: false).map { "+ " + $0 }.joined(separator: "\n")), language: "diff")]
        }
        let parts = hunks(diff)
        if parts.isEmpty { return [note(diff.contains("\nBinary files ") ? tx("This file can't be shown here.", tr: "Bu dosyanın içi burada gösterilemiyor.") : tx("No lines changed in this file.", tr: "Dosyanın içinde değişen satır yok."))] }
        return parts.enumerated().map { i, t in .init(title: i == 0 ? path : "", text: t, language: "diff") }
    }

    private static func note(_ text: String) -> StepDetail.Part { .init(title: "", text: text, language: "text") }
    private static func shortened(_ text: String) -> String { text.count > 60_000 ? text.prefix(60_000) + "\n…" : text }

    // MARK: Reading what git says

    /// Also what the changes are compared with.
    static func parse(_ status: String) -> (GitState, base: String) {
        var out = GitState(branch: nil), base = "HEAD", fields = status.split(separator: "\0", omittingEmptySubsequences: true)[...]
        while let f = fields.popFirst() {
            func path(after n: Int) -> String { String(f.split(separator: " ", maxSplits: n, omittingEmptySubsequences: false).last ?? "") }
            func add(_ path: String, _ kind: GitChange.Kind) { out.changes.append(GitChange(path: path, kind: kind)) }
            let xy = f.dropFirst(2).prefix(2)
            switch f.first {
            case "#":
                let w = f.split(separator: " ")
                if f.hasPrefix("# branch.head "), !f.hasSuffix("(detached)") { out.branch = String(f.dropFirst(14)) }
                if f.hasPrefix("# branch.oid "), f.hasSuffix("(initial)") { base = emptyTree }
                if f.hasPrefix("# branch.ab "), w.count == 4 { out.unpushed = Int(w[2].dropFirst()) }
            case "1": add(path(after: 8), xy.contains("D") ? .deleted : xy.first == "A" ? .new : .changed)
            case "2": add(path(after: 9), .renamed); _ = fields.popFirst()
            case "u": add(path(after: 10), .changed)
            case "?": add(String(f.dropFirst(2)), .new)
            default: break
            }
        }
        return (out, base)
    }

    /// Added and removed lines by path. A binary file has none.
    static func counts(_ numstat: String) -> [String: (Int, Int)] {
        var out: [String: (Int, Int)] = [:], fields = numstat.split(separator: "\0", omittingEmptySubsequences: false)[...]
        while let f = fields.popFirst() {
            let w = f.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard w.count == 3 else { continue }
            var path = String(w[2])
            // Renamed: the old and the new path follow.
            if path.isEmpty { _ = fields.popFirst(); path = fields.popFirst().map(String.init) ?? "" }
            out[path] = (Int(w[0]) ?? 0, Int(w[1]) ?? 0)
        }
        return out
    }

    /// The changed places, with the marks the phone knows: `- `, `+ ` and two spaces.
    static func hunks(_ diff: String) -> [String] {
        var out: [[String]] = []
        for l in shortened(diff).split(separator: "\n", omittingEmptySubsequences: false) {
            if l.hasPrefix("@@") { out.append([]) } else if !out.isEmpty, let mark = l.first, "+- ".contains(mark) { out[out.count - 1].append("\(mark) \(l.dropFirst())") }
        }
        return out.filter { !$0.isEmpty }.map { $0.joined(separator: "\n") }
    }

    /// The page of the repository. Whatever name or password stands in the address stays on the Mac.
    static func page(of remote: String) -> String? {
        var host = "", path = ""
        if let u = URLComponents(string: remote), let scheme = u.scheme, let h = u.host, ["https", "http", "ssh", "git"].contains(scheme) {
            (host, path) = (h + (scheme.hasPrefix("http") ? u.port.map { ":\($0)" } ?? "" : ""), u.path)
        } else if let m = remote.wholeMatch(of: /(?:[^@\/:]+@)?([A-Za-z0-9.\-]+\.[A-Za-z0-9\-]+):(?!\/\/)(.+)/) { (host, path) = (String(m.1), String(m.2)) }
        path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.hasSuffix(".git") { path.removeLast(4) }
        guard !host.isEmpty, !path.isEmpty else { return nil }
        var page = URLComponents()
        page.scheme = "https"
        let named = host.split(separator: ":")
        page.host = String(named[0]); page.port = named.count > 1 ? Int(named[1]) : nil
        page.path = "/" + path
        return page.string
    }

    // MARK: Files

    private static func text(_ path: String) -> String? {
        let url = URL(fileURLWithPath: path)
        // A link could lead out of the project.
        guard let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), v.isRegularFile == true, v.fileSize ?? 0 <= largest,
              let data = try? Data(contentsOf: url), !data.prefix(8_000).contains(0) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func lines(_ path: String) -> Int {
        guard let t = text(path), !t.isEmpty else { return 0 }
        return t.utf8.count { $0 == 10 } + (t.utf8.last == 10 ? 0 : 1)
    }

    // MARK: Git itself

    /// Nothing of the project's own settings may start a program.
    private static let plain = ["--no-ext-diff", "--no-textconv"]

    static func root(of folder: String) async -> String? {
        guard FileManager.default.fileExists(atPath: folder) else { return nil }
        return await git(["rev-parse", "--show-toplevel"], in: folder).flatMap { $0.hasSuffix("\n") ? String($0.dropLast()) : nil }
    }

    /// Two folders with the same first commits hold the same project.
    static func beginnings(of folder: String) async -> String? {
        await git(["rev-list", "--max-parents=0", "HEAD"], in: folder).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// When something was last changed there: by the last commit, or in a file that is not committed.
    static func lastChange(in root: String) async -> Date {
        let commit = await git(["log", "-1", "--format=%ct"], in: root).flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        let files = await git(["ls-files", "-z", "--modified", "--others", "--exclude-standard"], in: root)?.split(separator: "\0") ?? []
        return files.prefix(2000).compactMap { try? FileManager.default.attributesOfItem(atPath: "\(root)/\($0)")[.modificationDate] as? Date }.max().map { max($0, Date(timeIntervalSince1970: commit)) } ?? Date(timeIntervalSince1970: commit)
    }

    /// Nil: no git project. What git ignores is left out.
    static func files(in root: String) async -> [String]? {
        await git(["ls-files", "-z", "--cached", "--others", "--exclude-standard"], in: root)?.split(separator: "\0").map(String.init)
    }

    /// By folder. Of a very large project only the folders, with the number of their files.
    static func listed(_ files: [String], limit: Int = 24_000) -> String {
        let folders = Dictionary(grouping: files) { ($0 as NSString).deletingLastPathComponent }.sorted { $0.key < $1.key }
        let all = folders.map { "\($0.key.isEmpty ? "." : $0.key)/: \($0.value.map { ($0 as NSString).lastPathComponent }.joined(separator: " "))" }.joined(separator: "\n")
        guard all.count > limit else { return all }
        return String(folders.map { "\($0.key.isEmpty ? "." : $0.key)/: \($0.value.count) files" }.joined(separator: "\n").prefix(limit))
    }

    private static func git(_ args: [String], in folder: String) async -> String? {
        let r = await Tools.run("/usr/bin/git", ["-c", "core.fsmonitor=false", "-c", "core.quotePath=false"] + args, env: ["GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C"],
                                folder: URL(fileURLWithPath: folder, isDirectory: true), timeout: 8)
        return r.status == 0 && !r.timedOut ? String(decoding: r.out, as: UTF8.self) : nil
    }
}

extension Service {
    /// The phone looks at a chat, or at one file of its project.
    func tellGit(_ q: GitQuery) {
        guard let s = session(q.sessionId), s.info.isEnabled, !readingGit.contains(q) else { return }
        readingGit.insert(q)
        Task {
            if let path = q.path {
                self.post(.stepDetail(StepDetail(sessionId: q.sessionId, toolUse: q.detailId, parts: await Git.change(path, in: s.cwd))), ttl: 60)
            } else {
                self.post(.gitReport(GitReport(sessionId: q.sessionId, git: await Git.state(of: s.cwd))), ttl: 60)
            }
            self.readingGit.remove(q)
        }
    }
}
