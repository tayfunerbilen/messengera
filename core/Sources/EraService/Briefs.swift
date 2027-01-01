import EraCore
import EraVoice
import Foundation

/// The short account of a session, kept ready for its calls. `briefs/<session>.json`, readable for the user alone.
struct Brief: Codable, Sendable, Equatable {
    var text: String
    /// The time of the last entry of the session's record that is in it, as Claude Code wrote it.
    var end: String
}

struct BriefFiles: Sendable {
    let folder: URL
    /// The id becomes part of a path.
    private func file(_ id: String) -> URL? { UUID(uuidString: id).map { _ in folder.appendingPathComponent(id + ".json") } }
    func read(_ id: String) -> Brief? { file(id).flatMap { try? Data(contentsOf: $0) }.flatMap { try? EraJSON.decode(Brief.self, from: $0) } }
    func write(_ b: Brief, _ id: String) throws {
        guard let f = file(id) else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try SafeFile.write(EraJSON.encode(b), to: f)
    }
    func keep(only ids: Set<String>) {
        for f in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where !ids.contains(f.deletingPathExtension().lastPathComponent) { try? FileManager.default.removeItem(at: f) }
    }

    /// Characters of what came after the account that a call gets word for word.
    static let lately = 30_000
    /// So many make a new account worth its tokens. Less than `lately`, so that nothing falls between the two.
    static let enough = 20_000
    /// For the first account of a long session.
    static let first = 160_000

    /// What a call begins with. Reads the end of the record, so not on a thread that others wait for.
    func memory(of id: String, projects: String) -> Memory {
        let brief = read(id), entries = Story.entries(id, longest: Self.lately, after: brief?.end, isTalkOnly: true, projects: projects)
        // A summary says in many words what the account says in few.
        return Memory(brief: brief?.text ?? "", lately: Story.end(of: entries.filter { brief == nil || !$0.isSummary }, Self.lately))
    }

    /// What a new account would be made of. Nil: it is not worth it yet.
    func due(_ id: String, projects: String) -> (old: Brief?, new: String, end: String)? {
        let old = read(id)
        // The last summary tells what was before it.
        let entries = Story.entries(id, longest: Story.longest, after: old?.end, isTalkOnly: true, endsAtSummary: old == nil, projects: projects)
        let length = entries.reduce(0) { $0 + $1.text.count }
        guard length >= (old == nil ? Self.lately : Self.enough), let end = entries.last(where: { $0.at != nil })?.at else { return nil }
        let summary = entries.last { $0.isSummary }
        let text = Story.end(of: entries, Self.first)
        return (old, summary.map { text.contains($0.text) ? text : $0.text + "\n" + text } ?? text, end)
    }
}

extension Service {
    /// Between two looks at whether a session needs a new account.
    static let briefPause: Millis = 600_000
    /// After one that did not work out, for example because the limit of the Claude account is reached.
    static let briefRetry: Millis = 1_800_000

    var briefs: BriefFiles { BriefFiles(folder: home.briefs) }

    /// Called while a session works and when it comes to rest. Nobody waits for it, and a call goes first.
    func keepBrief(_ id: String) {
        guard briefing == nil, call == nil, let s = session(id), s.info.isEnabled, (briefNext[id] ?? 0) <= now else { return }
        briefNext[id] = now + Self.briefPause
        briefing = id
        let files = briefs, write = deps.writeBrief, voice = config.voice(home: home), projects = deps.projects
        Task {
            defer { self.briefing = nil }
            guard let due = await offPool({ files.due(id, projects: projects) }) else { return }
            guard let text = await write(due.old?.text ?? "", due.new, voice) else {
                self.briefNext[id] = self.now + Self.briefRetry
                return self.log.write("session \(id): no new account for calls")
            }
            // Its chat may have been switched off or deleted meanwhile.
            guard self.session(id)?.info.isEnabled == true else { return }
            do { try files.write(Brief(text: Redactor.redact(text), end: due.end), id) } catch { self.log.write("an account for calls could not be written: \(error)") }
        }
    }
}
