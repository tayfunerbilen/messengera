import EraCore
import Foundation

/// What a session shall change. It confirms with the id.
public struct TuningOrder: Codable, Sendable, Equatable {
    public var id: String
    public var model, effort: String?
    public var ultracode: Bool?
    /// The full name of the model that has to be there afterwards.
    public var expected: String?
}

/// Which models Claude Code has, in its own words. It is asked the way its own apps ask it, and no model does any work for it.
enum ModelList {
    private struct Line: Decodable {
        struct Reply: Decodable { var request_id: String; var response: Body? }
        struct Body: Decodable { var models: [Model]?; var applied: Applied? }
        struct Model: Decodable {
            var value: String; var resolvedModel, displayName: String?; var supportedEffortLevels: [String]?; var supportsEffort, overflow: Bool?
        }
        struct Applied: Decodable { var model, effort: String?; var ultracodeAvailable: Bool? }
        var type: String
        var response: Reply?
    }

    static func read(claude: String) async -> ModelOptions? {
        parse(await ClaudeQuestions.ask(claude, model: Tuning.best, [("list", #"{"subtype":"initialize"}"#), ("now", #"{"subtype":"get_settings"}"#)]),
              settings: FileManager.default.contents(atPath: NSHomeDirectory() + "/.claude/settings.json"))
    }

    /// The question leaves the settings of the user aside, because hooks and plugins would come with them. Only the effort that was saved for a model counts here.
    private struct Settings: Decodable {
        struct Model: Decodable { var effortLevel: String? }
        var modelSettings: [String: Model]?
    }

    static func parse(_ out: Data, settings: Data? = nil) -> ModelOptions? {
        let replies = out.split(separator: 10).compactMap { try? JSONDecoder().decode(Line.self, from: Data($0)) }.filter { $0.type == "control_response" }.compactMap(\.response)
        guard let listed = replies.first(where: { $0.request_id == "list" })?.response?.models, let now = replies.first(where: { $0.request_id == "now" })?.response?.applied,
              let best = now.model else { return nil }
        var models: [ModelChoice] = []
        // The first one is "whatever is recommended": it stands for one of the others.
        func full(_ m: Line.Model) -> String { Tuning.plain(m.resolvedModel ?? m.value) }
        for m in listed where m.value != "default" || !listed.contains(where: { $0.value != "default" && full($0) == full(m) }) {
            let model = full(m)
            guard Tuning(model: m.value).isSafe, !models.contains(where: { $0.id == m.value }) else { continue }
            models.append(ModelChoice(id: m.value, name: m.displayName ?? m.value, model: model,
                                      efforts: m.supportsEffort == true ? (m.supportedEffortLevels ?? []).filter { Tuning(effort: $0).isSafe } : [], isOlder: m.overflow == true ? true : nil))
        }
        guard !models.isEmpty else { return nil }
        let saved = settings.flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }?.modelSettings?[Tuning.plain(best)]?.effortLevel
        return ModelOptions(models: models, best: Tuning.plain(best), effort: saved.flatMap { Tuning(effort: $0).isSafe ? $0 : nil } ?? now.effort, hasUltracode: now.ultracodeAvailable == true)
    }
}

extension Service {
    /// New models are rare, but an update of Claude Code may bring one at any time, and asking takes less than a second.
    static let modelLife: Millis = 60_000

    func currentModels() async -> ModelOptions? {
        if let t = modelsReadAt, now - t < Self.modelLife, let known = state.models { return known }
        if let running = modelReading { return await running.value ?? state.models }
        guard let claude = Tools.claude(configured: config.claudePath) else { return state.models }
        let reading = Task { await deps.starter.models(claude: claude) }
        modelReading = reading
        let found = await reading.value
        modelReading = nil
        if let found {
            modelsReadAt = now
            if state.models != found { state.models = found; changed() }
        } else { log.write("claude did not name its models") }
        return found ?? state.models
    }

    func tellModels() async {
        if let models = await currentModels() { post(.modelOptions(models), ttl: Self.startLife) }
    }

    /// The user has chosen it on the phone, for this chat alone.
    func setTuning(_ wish: Tuning, of id: String) {
        guard !wish.isEmpty, wish.isSafe, let s = session(id), s.hasPlugin, s.info.isEnabled else { return log.write("a choice of the model for \(id) was ignored") }
        updateSession(id) {
            $0.info.nextTuning = ($0.info.nextTuning ?? Tuning()).with(wish)
            $0.tuningOrder = UUID().uuidString.lowercased()
        }
        log.write("session \(id): \(wish.model ?? "-") \(wish.effort ?? "-") \(wish.ultracode.map { $0 ? "ultracode" : "no ultracode" } ?? "-")")
        feedInbox(id)
        changed()
    }

    /// For the reader of the session. Each order goes there once, unless it gets lost on the way.
    func takeTuning(_ id: String) -> TuningOrder? {
        guard let s = session(id), let next = s.info.nextTuning, let order = s.tuningOrder, givenTunings[id] != order else { return nil }
        givenTunings[id] = order
        return TuningOrder(id: order, model: next.model, effort: next.effort, ultracode: next.ultracode,
                           expected: next.model.flatMap { state.models?.choice($0)?.model })
    }

    func returnTuning(_ order: TuningOrder?, of id: String) {
        if let order, givenTunings[id] == order.id { givenTunings[id] = nil }
    }

    /// The session says what it works with. `done`: the order it has carried out, or could not.
    func learnTuning(_ t: Tuning, of id: String, done: String?, problem: String?) {
        // Its own name of a model may look like none that the phone can choose.
        guard let s = session(id) else { return }
        let isDone = done != nil && done == s.tuningOrder
        updateSession(id) {
            if !t.isEmpty {
                var t = t
                // A new copy of the plugin does not know it before Claude works again.
                if t.effort == nil, t.model == $0.info.tuning?.model { t.effort = $0.info.tuning?.effort }
                $0.info.tuning = t
            }
            if isDone { $0.info.nextTuning = nil; $0.tuningOrder = nil }
        }
        if isDone, let problem, !problem.isEmpty { systemMessage(RequestTexts.cut(problem, 300), session: id) }
        changed()
    }

    /// A process begins anew with nothing of what was chosen for the last one. Ultracode has no option of its own, so the session switches it on.
    func beginTuning(_ id: String) -> Tuning {
        guard let s = session(id) else { return Tuning() }
        let all = (s.info.tuning ?? Tuning()).with(s.info.nextTuning)
        let model = all.model.map { state.models?.choice($0)?.model ?? $0 }
        if !all.isEmpty {
            updateSession(id) {
                $0.info.tuning = Tuning(model: model, effort: all.effort, ultracode: false)
                $0.info.nextTuning = all.ultracode == true ? Tuning(ultracode: true) : nil
                $0.tuningOrder = all.ultracode == true ? UUID().uuidString.lowercased() : nil
            }
        }
        return Tuning(model: all.model, effort: all.effort)
    }
}
