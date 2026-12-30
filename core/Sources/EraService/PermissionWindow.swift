import CoreGraphics
import EraCore
import Foundation

/// Finds out whether macOS shows a window in which it asks for a permission ("… would like to access files in your Documents folder").
/// It only looks: at who owns the windows on the screen, never at their titles or pictures, and at what macOS notes about its own question.
actor PermissionWindow {
    static let shared = PermissionWindow()

    /// `tccd` has its question drawn by this program (macOS 27.2: it calls `CFUserNotificationCreate`).
    static let owner = "/System/Library/CoreServices/UserNotificationCenter.app/"

    typealias WindowId = Int
    private let windows: @Sendable () -> Set<WindowId>
    private let questions: @Sendable () async -> Bool?
    /// Of the windows that are still there: how often macOS knew of no question behind them, and which one is a question.
    private var others: [WindowId: Int] = [:]
    private var found: Set<WindowId> = []

    init(windows: @escaping @Sendable () -> Set<WindowId> = PermissionWindow.windowsOnScreen, questions: @escaping @Sendable () async -> Bool? = PermissionWindow.isAsking) {
        self.windows = windows; self.questions = questions
    }

    func isOpen() async -> Bool {
        let now = windows()
        others = others.filter { now.contains($0.key) }
        found.formIntersection(now)
        // The same program draws "… quit unexpectedly" and may leave it there for days. Two looks: the note may come a moment later than the window.
        let new = now.filter { !found.contains($0) && others[$0, default: 0] < 2 }
        guard !new.isEmpty else { return !found.isEmpty }
        // Who may not read the notes of macOS has only the owner to go by.
        if await questions() ?? true { found.formUnion(new) } else { for id in new { others[id, default: 0] += 1 } }
        return !found.isEmpty
    }

    static let windowsOnScreen: @Sendable () -> Set<WindowId> = {
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? []
        var paths: [pid_t: String] = [:]
        return Set(all.compactMap { w in
            guard let id = w[kCGWindowNumber] as? Int, let pid = w[kCGWindowOwnerPID] as? pid_t else { return nil }
            let path = paths[pid] ?? path(of: pid)
            paths[pid] = path
            return path.hasPrefix(owner) ? id : nil
        })
    }

    private static func path(of pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return n > 0 ? String(decoding: buffer.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : ""
    }

    /// Whether a question of macOS is without an answer. Nil when this user may not read the system log.
    static let isAsking: @Sendable () async -> Bool? = {
        let log = await Tools.run("/usr/bin/log", ["show", "--last", "10m", "--style", "compact", "--predicate",
                                                   #"process == "tccd" AND (eventMessage BEGINSWITH "AUTHREQ_PROMPTING" OR eventMessage BEGINSWITH "AUTHREQ_RESULT")"#], timeout: 10)
        return log.status == 0 && !log.timedOut ? hasOpenQuestion(String(decoding: log.out, as: UTF8.self)) : nil
    }

    static func hasOpenQuestion(_ log: String) -> Bool {
        var open: Set<Substring> = []
        for line in log.split(separator: "\n") {
            guard let m = line.firstMatch(of: /AUTHREQ_(PROMPTING|RESULT): msgID=([^,\s]+)/) else { continue }
            if m.1 == "PROMPTING" { open.insert(m.2) } else { open.remove(m.2) }
        }
        return !open.isEmpty
    }
}
