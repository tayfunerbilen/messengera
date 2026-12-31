import Foundation

/// The languages in which Messengera speaks, listens and writes.
///
/// The phone decides: it follows its own settings and tells the Mac in `PhoneHello`. Before a phone is paired, the Mac follows macOS.
public enum Language: String, Codable, Sendable, CaseIterable {
    case en, tr

    /// One that only a newer version knows must not make the whole message unreadable.
    public init(from d: Decoder) throws { self = Language(rawValue: try d.singleValueContainer().decode(String.self)) ?? .en }

    /// The language of what is written or understood right now.
    public static var current: Language { override ?? process }

    /// For one piece of work and everything that it starts, whatever the rest of the program uses. For tests.
    @TaskLocal public static var override: Language?

    /// For the whole program.
    public static var process: Language {
        get { stored.withLock { $0 } }
        set { stored.withLock { $0 = newValue } }
    }
    private static let stored = Locked(system)

    /// `ERA_LANGUAGE` counts more than the settings of the system.
    public static var system: Language {
        if let l = ProcessInfo.processInfo.environment["ERA_LANGUAGE"].flatMap(Language.init(rawValue:)) { return l }
        return best(of: Locale.preferredLanguages)
    }

    /// The first one that is known here. English for everybody else.
    public static func best(of codes: [String]) -> Language {
        codes.lazy.compactMap { Language(rawValue: String($0.lowercased().prefix { $0.isLetter })) }.first ?? .en
    }

    /// For dates, numbers and upper case.
    public var locale: Locale { Locale(identifier: self == .tr ? "tr_TR" : "en_US") }
    /// For voices: "en-US".
    public var tag: String { self == .tr ? "tr-TR" : "en-US" }
    /// As Claude is told: "Turkish".
    public var englishName: String { self == .tr ? "Turkish" : "English" }
}

/// A text in the language of this moment: `tx("Okay.", tr: "Tamam.")`. Both stand side by side, so that nobody changes one and forgets the other.
/// The iPhone app has a string catalog instead; this is for the Mac and for what both share.
public func tx(_ english: @autoclosure () -> String, tr turkish: @autoclosure () -> String) -> String {
    guard Language.current == .tr else { return english() }
    return Manner.current.style == .formal ? Manner.politely(turkish()) : turkish()
}

final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    func withLock<R>(_ f: (inout T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return f(&value) }
}
