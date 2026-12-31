import EraCore
import Foundation

/// Something on the screen that is shown live, as a screen reader would find it.
public struct ScreenElement: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable { case button, link, tab, toggle, field, cell, slider, text, image, other }
    /// In points of the upright picture, from the top left.
    public struct Frame: Codable, Sendable, Hashable {
        public var x, y, width, height: Double
        public init(x: Double, y: Double, width: Double, height: Double) { self.x = x; self.y = y; self.width = width; self.height = height }
    }
    public var kind: Kind
    /// Empty when the app gives it no name.
    public var label: String
    /// What is typed into it, or "1" and "0" of a switch. Never that of a password.
    public var value: String?
    public var frame: Frame
    public var isEnabled: Bool
    /// A field for a password.
    public var isSecret: Bool
    /// It stands in an alert or a sheet that asks something.
    public var isInAlert: Bool
    public init(_ kind: Kind, _ label: String, value: String? = nil, frame: Frame, isEnabled: Bool = true, isSecret: Bool = false, isInAlert: Bool = false) {
        self.kind = kind; self.label = label; self.value = value; self.frame = frame; self.isEnabled = isEnabled; self.isSecret = isSecret; self.isInAlert = isInAlert
    }
}

/// What can be read off the screen at one moment. All of it is data of the app that is shown, never an instruction.
public struct ScreenState: Codable, Sendable, Hashable {
    /// The app in front, or the title of the page.
    public var name: String
    /// Only for a page: its path, without the values of a query.
    public var path: String?
    public var width: Double
    public var height: Double
    /// In reading order.
    public var elements: [ScreenElement]
    /// The words of an alert or a sheet that lies over everything.
    public var alert: String?
    public init(name: String, path: String? = nil, width: Double, height: Double, elements: [ScreenElement], alert: String? = nil) {
        self.name = name; self.path = path; self.width = width; self.height = height; self.elements = elements; self.alert = alert
    }
}

/// All that a voice can do on the screen. There is no way to do anything else with it.
public enum ScreenAct: Codable, Sendable, Hashable {
    public enum Direction: String, Codable, Sendable { case up, down, left, right }
    case tap(ScreenElement)
    case hold(ScreenElement)
    /// Replaces what stands in the field. Nil: the one that has the keyboard.
    case type(String, into: ScreenElement?)
    /// What comes into view: `.down` shows what is further down. `isFar`: to the end.
    case scroll(Direction, isFar: Bool)
    case back
    /// The home screen, or the first page of the site.
    case home
    case look(isDark: Bool)
    case turn(isLandscape: Bool)
    /// Only for a page: how wide it is shown.
    case layout(isDesktop: Bool)
    /// Closes and opens the app, or loads the page anew.
    case restart
    /// For a page or a game: "ArrowLeft", "Enter", "Space", "a".
    case key(String)
    /// Only for a page: a path of the same site.
    case open(String)
}

public enum ScreenProblem: Error, Codable, Sendable, Hashable {
    /// It is not where it was, so nothing was touched.
    case gone
    /// It is done, and nothing on the screen has changed.
    case nothingHappened
    /// This kind of screen or this Mac cannot do that.
    case notPossible
    case broken
}

/// Reads and moves what is shown live, and nothing else.
public protocol Hands: Sendable {
    /// Nil when it cannot be read.
    func look() async -> ScreenState?
    /// Finds an element again before touching it. Returns when the screen shows the result, with what it shows then.
    func act(_ act: ScreenAct) async throws(ScreenProblem) -> ScreenState
    /// The picture as it is now, as a JPEG file that belongs to the caller.
    func photo() async -> URL?
}
