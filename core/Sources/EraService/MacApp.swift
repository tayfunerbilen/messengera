import CoreGraphics
import Darwin
import Foundation

/// An app of this Mac that a session builds. `path`: the .app, or the program itself when it is none.
public struct MacApp: Sendable, Hashable {
    public var path: String
    public var name: String
    public var isRunning: Bool

    public enum Found: Sendable, Equatable {
        case app(MacApp)
        case unknown, ambiguous
        /// Not one that is built here.
        case refused
        /// It runs, but macOS does not let Messengera see windows yet.
        case noPermission(MacApp)
    }

    /// Installed apps show mails, chats and passwords. Only what is built on this Mac may be seen, and nothing of Messengera or macOS.
    static func isAllowed(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        let p = real(path).lowercased(), h = real(home).lowercased()
        let places = ["/system/", "/applications/", "/library/", "/usr/", "/bin/", "/sbin/", "/opt/", "\(h)/applications/", "\(h)/.era/"]
        // macOS runs a downloaded app from such a folder.
        if places.contains(where: p.hasPrefix) || p.contains("/apptranslocation/") { return false }
        return !p.hasPrefix("\(h)/library/") || p.hasPrefix("\(h)/library/developer/")
    }

    static func real(_ path: String) -> String { URL(fileURLWithPath: (path as NSString).expandingTildeInPath).resolvingSymlinksInPath().standardizedFileURL.path }

    /// The app around a program: "/a/Notes.app/Contents/MacOS/Notes" is "/a/Notes.app".
    static func bundle(of program: String) -> String {
        guard let r = program.range(of: ".app/Contents/MacOS/", options: .backwards) else { return program }
        return String(program[..<r.lowerBound]) + ".app"
    }

    static func name(of path: String) -> String { let n = (path as NSString).lastPathComponent; return n.lowercased().hasSuffix(".app") ? String(n.dropLast(4)) : n }

    /// `wanted`: a path, a bundle id or a name. `running`: the paths of everything that has a window.
    static func match(_ wanted: String, running: [String], id: (String) -> String?, exists: (String) -> Bool) -> Found {
        let all = Set(running.map { bundle(of: real($0)) })
        func found(_ path: String) -> Found { isAllowed(path) ? .app(MacApp(path: path, name: name(of: path), isRunning: all.contains(path))) : .refused }
        if wanted.hasPrefix("/") || wanted.hasPrefix("~") {
            let path = bundle(of: real(wanted))
            return exists(path) ? found(path) : .unknown
        }
        let bare = wanted.lowercased().hasSuffix(".app") ? String(wanted.dropLast(4)) : wanted
        let hits = all.filter { name(of: $0).caseInsensitiveCompare(bare) == .orderedSame || id($0)?.caseInsensitiveCompare(wanted) == .orderedSame }
        // An installed one of the same name is not meant.
        let allowed = hits.filter { isAllowed($0) }
        if allowed.count > 1 { return .ambiguous }
        return (allowed.first ?? hits.first).map(found) ?? .unknown
    }

    static func find(_ wanted: String) async -> Found {
        let r = match(wanted, running: windows(onScreen: false).compactMap { program(of: $0.pid) }, id: { Bundle(path: $0)?.bundleIdentifier }, exists: { FileManager.default.fileExists(atPath: $0) })
        guard case .app(let a) = r, a.isRunning else { return r }
        return await maySee() ? r : .noPermission(a)
    }

    // MARK: Windows

    struct Window: Equatable { var id: CGWindowID, pid: pid_t, size: CGSize; var area: CGFloat { size.width * size.height } }

    /// The newest in front first. Needs no permission, and tells no titles.
    static func windows(onScreen: Bool) -> [Window] {
        let all = CGWindowListCopyWindowInfo([onScreen ? .optionOnScreenOnly : .optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return all.compactMap { w in
            guard w[kCGWindowLayer as String] as? Int == 0, let id = w[kCGWindowNumber as String] as? CGWindowID, let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat], let width = b["Width"], let height = b["Height"], width >= 100, height >= 80 else { return nil }
            return Window(id: id, pid: pid, size: CGSize(width: width, height: height))
        }
    }

    static func windows(of path: String, onScreen: Bool) -> [Window] { windows(onScreen: onScreen).filter { w in program(of: w.pid).map { bundle(of: real($0)) } == path } }

    /// The one in front, unless it is only a small one over the real one.
    static func best(_ all: [Window]) -> Window? {
        let most = all.map(\.area).max() ?? 0
        return all.first { $0.area >= most * 0.3 }
    }

    static func program(of pid: pid_t) -> String? {
        var b = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &b, UInt32(b.count)) > 0 ? String(decoding: b.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self) : nil
    }

    // MARK: The permission

    /// A process that runs already may not learn that it was given meanwhile, so a new one looks.
    static func maySee() async -> Bool {
        guard let era = Bundle.main.executableURL else { return false }
        return await Tools.run(era.path, ["screen-access"], timeout: 10).status == 0
    }

    /// `era screen-access`. Without the permission macOS asks the user at the Mac, once. Only they can give it.
    static func access() -> Int32 { CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() ? 0 : 1 }
}
