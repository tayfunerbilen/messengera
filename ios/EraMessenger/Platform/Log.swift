import OSLog

/// Never log message text, tokens or keys.
enum Log {
    static let call = Logger(subsystem: "com.tayfunerbilen.eramessenger", category: "call")
    static let app = Logger(subsystem: "com.tayfunerbilen.eramessenger", category: "app")
}
