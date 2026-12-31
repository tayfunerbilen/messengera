import Foundation

/// With which model, how hard and in which way Claude works in a chat. What the models are and how hard each can think is asked of Claude Code
/// itself, so a new one appears without a change here.
public struct ModelChoice: Codable, Sendable, Hashable, Identifiable {
    /// What Claude Code takes for it: a name that moves on with new versions, such as `opus`, or a full one.
    public var id: String
    /// For the user, such as "Opus 5.6".
    public var name: String
    /// The full name of what `id` stands for now.
    public var model: String
    /// From the lowest to the highest. Empty: this model has none.
    public var efforts: [String]
    /// There is a newer one of its kind.
    public var isOlder: Bool?
    public init(id: String, name: String, model: String, efforts: [String], isOlder: Bool? = nil) {
        self.id = id; self.name = name; self.model = model; self.efforts = efforts; self.isOlder = isOlder
    }
}

public struct ModelOptions: Codable, Sendable, Hashable {
    public var models: [ModelChoice]
    /// The full name of the strongest one, as Claude Code sees it. New chats begin with it.
    public var best: String
    /// How hard Claude works when nobody has chosen.
    public var effort: String?
    public var hasUltracode: Bool
    public init(models: [ModelChoice], best: String, effort: String?, hasUltracode: Bool) {
        self.models = models; self.best = best; self.effort = effort; self.hasUltracode = hasUltracode
    }

    /// `name`: a full one, also with a mark for a larger window behind it, or what Claude Code takes for it.
    public func choice(_ name: String) -> ModelChoice? {
        let plain = Tuning.plain(name == Tuning.best ? best : name)
        return models.first { $0.id == plain } ?? models.first { $0.model == plain }
    }
}

/// Each part is nil when it is not known, or in a wish when it shall stay as it is.
public struct Tuning: Codable, Sendable, Hashable {
    /// A full name in what the Mac reports. In a wish the `id` of a `ModelChoice`, or `best`.
    public var model: String?
    public var effort: String?
    /// Claude has several agents work on every larger task.
    public var ultracode: Bool?
    /// Claude Code's own word for the strongest model there is.
    public static let best = "best"
    public init(model: String? = nil, effort: String? = nil, ultracode: Bool? = nil) { self.model = model; self.effort = effort; self.ultracode = ultracode }

    public var isEmpty: Bool { self == Tuning() }
    /// What `newer` says goes before what is here.
    public func with(_ newer: Tuning?) -> Tuning {
        Tuning(model: newer?.model ?? model, effort: newer?.effort ?? effort, ultracode: newer?.ultracode ?? ultracode)
    }
    /// Without the mark for a larger window: `claude-opus-5-6[1m]`.
    public static func plain(_ model: String) -> String { model.firstIndex(of: "[").map { String(model[..<$0]) } ?? model }
    /// They become words of a command, so nothing else may stand in them.
    public var isSafe: Bool {
        (model?.wholeMatch(of: /[a-z0-9][a-z0-9.\-]{0,60}(\[[a-z0-9]{1,6}\])?/) != nil || model == nil) && (effort?.wholeMatch(of: /[a-z]{1,16}/) != nil || effort == nil)
    }
}

public struct TuningChange: Codable, Sendable, Hashable {
    public var sessionId: String
    public var tuning: Tuning
    public init(sessionId: String, tuning: Tuning) { self.sessionId = sessionId; self.tuning = tuning }
}
