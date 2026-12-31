import EraCore
import Foundation

enum Terminal {
    static var isInteractive: Bool { isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1 }
    static var columns: Int {
        var w = winsize()
        return ioctl(STDOUT_FILENO, TIOCGWINSZ, &w) == 0 && w.ws_col > 0 ? Int(w.ws_col) : 80
    }

    static func out(_ s: String = "") { FileHandle.standardOutput.write(Data((s + "\n").utf8)) }
    static func error(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
    /// Rewrites the current line.
    static func progress(_ s: String) { FileHandle.standardError.write(Data("\r\u{1B}[K\(s)".utf8)) }

    static func ask(_ question: String, default standard: String? = nil) -> String? {
        FileHandle.standardOutput.write(Data((question + (standard.map { " [\($0)]" } ?? "") + ": ").utf8))
        guard let line = readLine()?.trimmingCharacters(in: .whitespaces) else { return nil }
        return line.isEmpty ? standard : line
    }

    static func confirm(_ question: String, default yes: Bool) -> Bool {
        let choice = yes ? tx("Y/n", tr: "E/h") : tx("y/N", tr: "e/H")
        guard let a = ask("\(question) (\(choice))")?.lowercased(with: Language.current.locale) else { return yes }
        return ["e", "evet", "y", "yes"].contains(a)
    }

    /// Reads without showing what is typed.
    static func secret(_ question: String) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        defer { for i in buffer.indices { buffer[i] = 0 } }
        guard readpassphrase(question + ": ", &buffer, buffer.count, RPP_ECHO_OFF) != nil else { return nil }
        let s = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    static func ago(_ t: Millis, now: Millis = .now) -> String {
        let s = max(0, now - t) / 1000
        return s < 60 ? tx("just now", tr: "az önce") : s < 3600 ? tx("\(s / 60) min ago", tr: "\(s / 60) dk önce")
            : s < 86_400 ? tx("\(s / 3600) h ago", tr: "\(s / 3600) sa önce") : tx("\(s / 86_400) \(s < 172_800 ? "day" : "days") ago", tr: "\(s / 86_400) gün önce")
    }
    static func until(_ t: Millis, now: Millis = .now) -> String {
        let s = max(0, t - now) / 1000
        return s < 60 ? tx("in \(s) s", tr: "\(s) sn sonra") : s < 3600 ? tx("in \((s + 59) / 60) min", tr: "\((s + 59) / 60) dk sonra") : tx("in \(s / 3600) h", tr: "\(s / 3600) sa sonra")
    }
    static func size(_ bytes: Int64) -> String {
        let mb = Double(bytes) / 1_000_000
        return mb >= 1000 ? String(format: "%.2f GB", mb / 1000).replacingOccurrences(of: ".", with: Language.current == .tr ? "," : ".") : "\(Int(mb)) MB"
    }
}

/// Command line options, checked against what the command knows.
struct Options {
    var words: [String] = []
    private var values: [String: [String]] = [:]
    private var flags: Set<String> = []

    init(_ args: [String], values known: Set<String> = [], flags knownFlags: Set<String> = []) throws {
        var i = 0, isOnlyWords = false
        while i < args.count {
            let a = args[i]
            i += 1
            guard a.hasPrefix("--"), !isOnlyWords else { words.append(a); continue }
            if a == "--" { isOnlyWords = true; continue }
            let parts = a.dropFirst(2).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            if knownFlags.contains(parts[0]), parts.count == 1 { flags.insert(parts[0]); continue }
            guard known.contains(parts[0]) else { throw EraFailure(tx("Unknown option: --\(parts[0]). For help: era help", tr: "Bilinmeyen seçenek: --\(parts[0]). Yardım: era help")) }
            if parts.count == 2 { values[parts[0], default: []].append(parts[1]); continue }
            guard i < args.count else { throw EraFailure(tx("--\(parts[0]) needs a value.", tr: "--\(parts[0]) bir değer bekliyor.")) }
            values[parts[0], default: []].append(args[i])
            i += 1
        }
    }
    func has(_ flag: String) -> Bool { flags.contains(flag) }
    func all(_ name: String) -> [String] { values[name] ?? [] }
    subscript(_ name: String) -> String? { values[name]?.last }
}
