import EraCore
import Foundation
import WidgetKit

enum TurkishTime {
    /// "15.00'te".
    static func at(_ then: Date, calendar: Calendar = .current) -> String {
        let (h, min) = (calendar.component(.hour, from: then), calendar.component(.minute, from: then))
        // The ending follows the number that is said last.
        let last = min == 0 ? h : min
        let ones = ["da", "de", "de", "te", "te", "te", "da", "de", "de", "da"], tens = ["da", "da", "de", "da", "ta", "de"]
        return String(format: "%02d.%02d'", h, min) + (last % 10 == 0 ? tens[last / 10] : ones[last % 10])
    }
}

/// Where a tap on a widget leads.
enum WidgetLink: Equatable {
    case chat(String), usage

    var url: URL {
        var c = URLComponents()
        c.scheme = "messengera"
        switch self {
        case .chat(let id): c.host = "chat"; c.queryItems = [URLQueryItem(name: "id", value: id)]
        case .usage: c.host = "usage"
        }
        return c.url!
    }

    init?(_ url: URL) {
        guard url.scheme == "messengera" else { return nil }
        switch url.host() {
        case "usage": self = .usage
        case "chat":
            guard let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "id" })?.value, !id.isEmpty else { return nil }
            self = .chat(id)
        default: return nil
        }
    }
}

extension AppGroup {
    /// What the widgets show, as the Mac told it last.
    static var glance: Glance? {
        get { glanceFile.flatMap { try? Data(contentsOf: $0) }.flatMap { try? EraJSON.decode(Glance.self, from: $0) } }
        set {
            guard let glanceFile else { return }
            guard let newValue, let data = try? EraJSON.encode(newValue) else { return (try? FileManager.default.removeItem(at: glanceFile)) ?? () }
            // Widgets are drawn while the iPhone is locked too.
            try? data.write(to: glanceFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }
    private static let glanceFile = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Pairing.appGroup)?.appending(path: "glance.json")

    /// Pushes may overtake each other. Returns whether there is something new to show.
    @discardableResult
    static func keep(_ new: Glance) -> Bool {
        guard new.isNewer(than: glance) else { return false }
        glance = new
        WidgetCenter.shared.reloadAllTimelines()
        return true
    }

    static func forgetGlance() {
        glance = nil
        WidgetCenter.shared.reloadAllTimelines()
    }
}

extension Glance {
    func isNewer(than old: Glance?) -> Bool { old.map { at > $0.at } ?? true }
}
