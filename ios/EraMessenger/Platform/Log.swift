import OSLog

/// Never log message text, tokens or keys.
enum Log {
    static let call = Logger(subsystem: Bundle.main.bundleIdentifier ?? "messengera", category: "call")
    static let app = Logger(subsystem: Bundle.main.bundleIdentifier ?? "messengera", category: "app")
}
