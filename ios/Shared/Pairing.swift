import CryptoKit
import EraCore
import Foundation

/// The paired Mac. Kept in the keychain group shared with the notification extension.
struct Pairing: Codable, Sendable, Equatable {
    var config: RelayConfig
    var macName: String

    /// Shows the code on the Mac.
    static let command = "era pair"
    /// Both ids come from `project.yml`, so another developer account changes them there only.
    static let appGroup = Bundle.main.object(forInfoDictionaryKey: "EraAppGroup") as? String ?? ""
    private static let account = "pairing"
    private static var group: String? { Bundle.main.object(forInfoDictionaryKey: "EraKeychainGroup") as? String }

    static func load() -> Pairing? { try? read() }
    /// Throws when the keychain is not readable yet.
    static func read() throws -> Pairing? {
        try Keychain.read(account, group: group).flatMap { try? EraJSON.decode(Pairing.self, from: $0) }
    }
    func save() throws { try Keychain.set(EraJSON.encode(self), for: Self.account, group: Self.group) }
    static func clear() { Keychain.delete(account, group: group) }
}

/// What the app tells the notification extension.
enum AppGroup {
    private static var defaults: UserDefaults? { UserDefaults(suiteName: Pairing.appGroup) }

    /// Chats with something new. Their number is the badge; the extension adds the chat of a message that arrives.
    static var unreadChats: Set<String> {
        get { Set(defaults?.stringArray(forKey: "unread") ?? []) }
        set { defaults?.set(newValue.sorted(), forKey: "unread") }
    }

    /// What the app speaks. iOS does not tell the extension when another language than that of the iPhone was chosen.
    static var language: Language? {
        get { defaults?.string(forKey: "language").flatMap(Language.init(rawValue:)) }
        set { defaults?.set(newValue?.rawValue, forKey: "language") }
    }

    static let avatars = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Pairing.appGroup)?.appending(path: "avatars")
    /// The square picture of a chat, 180 x 180. An id may hold a path of the Mac, which is no name for a file.
    static func avatar(of session: String) -> URL? { avatars?.appending(path: SHA256.hash(data: Data(session.utf8)).map { String(format: "%02x", $0) }.joined() + ".png") }
}

/// Opens the `era` field of push payloads. The text inside is written by the paired Mac only.
enum PushPayload {
    static func ring(_ payload: [AnyHashable: Any], pairing: Pairing?) -> CallRing? { open(CallRing.self, payload, "voip", pairing) }
    static func alert(_ payload: [AnyHashable: Any], pairing: Pairing?) -> AlertContent? { open(AlertContent.self, payload, "alert", pairing) }
    /// By itself, or beside an alert.
    static func glance(_ payload: [AnyHashable: Any], pairing: Pairing?) -> Glance? { open(Glance.self, payload, "glance", pairing, field: "glance") ?? open(Glance.self, payload, "glance", pairing) }

    /// The card on the lock screen has no payload around it.
    static func card(_ box: String, pairing: Pairing?) -> WorkCard? { open(WorkCard.self, ["era": box], "card", pairing) }

    private static func open<T: Decodable>(_ type: T.Type, _ payload: [AnyHashable: Any], _ kind: String, _ pairing: Pairing?, field: String = "era") -> T? {
        guard let box = payload[field] as? String, let pairing else { return nil }
        return try? pairing.config.channel(role: .phone).openPush(type, box, kind: kind)
    }
}
