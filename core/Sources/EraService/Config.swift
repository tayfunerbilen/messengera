import EraCore
import EraVoice
import Foundation

/// `config.json`. Nothing secret.
public struct EraConfig: Codable, Sendable, Equatable {
    /// http(s) origin of the relay, without a trailing slash.
    public var relay: String?
    public var macName: String?
    public var apnsTeamId: String?
    public var apnsKeyId: String?
    public var claudePath: String?
    public var claudeModel: String?
    public var whisperPath: String?
    public var modelPath: String?
    public init() {}

    public func voice(home: EraHome) -> VoiceConfig {
        VoiceConfig(whisperPath: Tools.whisper(configured: whisperPath) ?? "/opt/homebrew/bin/whisper-cli",
                    modelPath: modelPath ?? home.model.path,
                    claudePath: Tools.claude(configured: claudePath) ?? "claude",
                    claudeModel: claudeModel ?? "opus", quickModel: claudeModel ?? "sonnet", earFolder: home.ear)
    }
}

/// `secrets.json`, mode 0600.
public struct EraSecrets: Codable, Sendable, Equatable {
    /// The relay owner's secret; only needed to create a room.
    public var relaySecret: String?
    /// Room, Mac token and root key of the current pairing.
    public var pairing: RelayConfig?
    /// Content of the .p8 file.
    public var apnsKey: String?
    public init() {}
}

/// A partial change, sent by `era setup` to a running service or applied directly when none runs.
public struct SetupChange: Codable, Sendable, Equatable {
    public var relay: String?
    public var relaySecret: String?
    public var apnsKey: String?
    public var apnsKeyId: String?
    public var apnsTeamId: String?
    public var macName: String?
    public init() {}

    func apply(to config: inout EraConfig, _ secrets: inout EraSecrets) {
        if let relay { config.relay = relay }
        if let macName { config.macName = macName }
        if let apnsKeyId { config.apnsKeyId = apnsKeyId }
        if let apnsTeamId { config.apnsTeamId = apnsTeamId }
        if let relaySecret { secrets.relaySecret = relaySecret }
        if let apnsKey { secrets.apnsKey = apnsKey }
    }

    /// Accepts what people paste and returns the bare origin, or nil.
    public static func relayOrigin(_ text: String) -> String? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.contains("://") { t = "https://" + t }
        guard let u = URLComponents(string: t), let host = u.host, !host.isEmpty,
              u.scheme == "https" || u.scheme == "http", u.user == nil, u.password == nil else { return nil }
        return "\(u.scheme!)://\(host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host)" + (u.port.map { ":\($0)" } ?? "")
    }
}

public struct SettingsStore: Sendable {
    let home: EraHome
    public init(home: EraHome) { self.home = home }

    public func load() throws -> (EraConfig, EraSecrets) {
        (try read(EraConfig.self, home.config) ?? EraConfig(), try read(EraSecrets.self, home.secrets) ?? EraSecrets())
    }
    public func save(_ c: EraConfig) throws { try SafeFile.write(EraJSON.encode(c), to: home.config) }
    public func save(_ s: EraSecrets) throws { try SafeFile.write(EraJSON.encode(s), to: home.secrets) }

    private func read<T: Decodable>(_ type: T.Type, _ url: URL) throws -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do { return try EraJSON.decode(type, from: Data(contentsOf: url)) }
        catch { throw EraFailure(tx("\(url.lastPathComponent) can't be read or is damaged: \(url.path)", tr: "\(url.lastPathComponent) okunamadı ya da bozuk: \(url.path)")) }
    }
}
