import EraCore
import Foundation

/// Starts the service at login and restarts it after a crash.
struct LaunchAgent {
    static let label = "com.tayfunerbilen.era"
    let home: EraHome
    var sign: @Sendable (URL, URL?) async -> Bool = { await Signing.sign($0, like: $1) }

    var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(Self.label).plist")
    }

    func plist(environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Data {
        var p: [String: Any] = [
            "Label": Self.label,
            "ProgramArguments": [home.binary.path, "daemon"],
            "RunAtLoad": true,
            "KeepAlive": true,
            "ThrottleInterval": 10,
            // Without this macOS may slow the process down while a call is running.
            "ProcessType": "Interactive",
            "StandardOutPath": home.logs.appendingPathComponent("launchd.log").path,
            "StandardErrorPath": home.logs.appendingPathComponent("launchd.log").path,
            "Umask": 0o077,
        ]
        var env: [String: String] = [:]
        if home != EraHome.standard { env["ERA_HOME"] = home.root.path }
        // launchd does not read the shell profile, and Claude's login is in this folder.
        env["CLAUDE_CONFIG_DIR"] = environment["CLAUDE_CONFIG_DIR"]
        if !env.isEmpty { p["EnvironmentVariables"] = env }
        return try PropertyListSerialization.data(fromPropertyList: p, format: .xml, options: 0)
    }

    /// Copies this program to a fixed place, so rebuilding the project does not disturb the running service.
    /// Signing may fail for many reasons, and none of them may stop the installation.
    func copyBinary(from source: URL) async throws {
        guard source.standardizedFileURL.path != home.binary.path else { return }
        let temp = home.binary.appendingPathExtension("new")
        try? FileManager.default.removeItem(at: temp)
        try FileManager.default.copyItem(at: source.resolvingSymlinksInPath(), to: temp)
        chmod(temp.path, 0o755)
        let signed = home.binary.appendingPathExtension("signed")
        try? FileManager.default.removeItem(at: signed)
        defer { try? FileManager.default.removeItem(at: signed) }
        if (try? FileManager.default.copyItem(at: temp, to: signed)) != nil, await sign(signed, home.binary) { rename(signed.path, temp.path) }
        guard rename(temp.path, home.binary.path) == 0 else { throw EraFailure(tx("The program couldn't be copied: \(home.binary.path)", tr: "Program kopyalanamadı: \(home.binary.path)")) }
    }

    private var domain: String { "gui/\(getuid())" }

    func install(program: URL) async throws {
        try home.prepare()
        try await copyBinary(from: program)
        try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try SafeFile.write(plist(), to: plistURL, mode: 0o644)
        _ = await Tools.run("/bin/launchctl", ["bootout", "\(domain)/\(Self.label)"], timeout: 15)
        // launchd needs a moment to forget the old job; bootstrap fails with 5 or 37 until then.
        // The old service first ends the chats that run under it, which can take many seconds.
        for _ in 0..<80 {
            if await Tools.run("/bin/launchctl", ["bootstrap", domain, plistURL.path], timeout: 15).status == 0 { return }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw EraFailure(tx("The service couldn't be started. For details: launchctl print \(domain)/\(Self.label)", tr: "Servis başlatılamadı. Ayrıntı: launchctl print \(domain)/\(Self.label)"))
    }

    func uninstall() async throws {
        _ = await Tools.run("/bin/launchctl", ["bootout", "\(domain)/\(Self.label)"], timeout: 15)
        try? FileManager.default.removeItem(at: plistURL)
        try? FileManager.default.removeItem(at: home.binary)
    }
}
