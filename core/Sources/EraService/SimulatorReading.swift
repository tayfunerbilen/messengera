import CoreGraphics
import EraCore
import EraVoice
import Foundation

/// Something that the screen reader found, with what is in it.
struct SimulatorNode {
    var role = "", subrole = "", label = "", value = "", placeholder = "", id = ""
    var frame: CGRect
    /// Where the app wants it to be touched.
    var point: CGPoint
    var isEnabled = true, isFocused = false, canScroll = false
    var children: [SimulatorNode] = []

    init(role: String, subrole: String = "", label: String = "", value: String = "", placeholder: String = "", id: String = "", frame: CGRect, point: CGPoint? = nil,
         isEnabled: Bool = true, isFocused: Bool = false, canScroll: Bool = false, children: [SimulatorNode] = []) {
        self.role = role; self.subrole = subrole; self.label = label; self.value = value; self.placeholder = placeholder; self.id = id
        self.frame = frame; self.point = point ?? CGPoint(x: frame.midX, y: frame.midY)
        self.isEnabled = isEnabled; self.isFocused = isFocused; self.canScroll = canScroll; self.children = children
    }
}

/// One look at a simulator: what counts of all that the screen reader finds, and where a finger has to go.
struct SimulatorReading {
    struct Item {
        var element: ScreenElement
        /// A finger there hits this and nothing that lies over it.
        var point: CGPoint
        var isFocused = false
        /// The button that leads back.
        var isBack = false
        /// The words around it.
        var row: [String] = []
    }

    /// What UIKit calls the area around a sheet or a menu.
    private static let darkArea = "PopoverDismissRegion"

    var items: [Item] = []
    var alert: String?
    var size: CGSize
    /// The top edge of a sheet that can be pulled down.
    var sheetTop: CGFloat?
    /// Beside a menu that opened over the page. A touch there closes it.
    var outside: CGPoint?
    /// The top edge of the keyboard on the screen.
    var keyboardTop: CGFloat?
    /// What can be scrolled, from the outside to the inside.
    var scrollers: [CGRect] = []

    var elements: [ScreenElement] { items.map(\.element) }

    /// `hit`: what a finger would touch at a point. Nil when nothing says so.
    init(_ root: SimulatorNode, size: CGSize, hit: (CGPoint) -> SimulatorNode?) {
        self.size = size
        var isModal = false
        let screen = CGRect(origin: .zero, size: size)

        let roof = Self.roof(root, size)
        keyboardTop = Self.keyboard(root, size)

        func add(_ n: SimulatorNode, parents: [CGRect], isScrolled: Bool = false) {
            // The dark area around a sheet or a menu. A finger there closes it.
            if n.id == Self.darkArea { isModal = true; return }
            // A voice does not spell. For the one key that matters there is `.key`.
            if isKey(n) { return }
            let visible = n.frame.intersection(screen)
            if n.canScroll, !visible.isNull { scrollers.append(visible) }
            if let e = Self.element(n), !visible.isNull, visible.width >= 4, visible.height >= 4, visible.width * visible.height * 3 >= n.frame.width * n.frame.height,
               !items.contains(where: { $0.element.kind == e.kind && $0.element.label == e.label && $0.element.frame == e.frame }),
               let p = Self.open(n, isScrolled ? visible.intersection(CGRect(x: 0, y: roof, width: size.width, height: size.height)) : visible, parents: parents, hit: hit) {
                items.append(Item(element: e, point: p, isFocused: n.isFocused, isBack: Self.isBack(n)))
            }
            for c in n.children { add(c, parents: parents + [n.frame], isScrolled: isScrolled || n.canScroll) }
        }
        for c in root.children { add(c, parents: [root.frame]) }
        var order = SecretField.Order()
        for i in items.indices where order.isSecret(items[i].element.kind, items[i].element.label) { items[i].element.isSecret = true; items[i].element.value = nil }

        for (i, row) in ScreenIdentity.surroundings(elements).enumerated() { items[i].row = row }
        defer { for i in items.indices { items[i].element = ScreenIdentity.mark(items[i].element, [items[i].row, items[i].element.isInAlert ? alert : nil]) } }

        let corners = [CGPoint(x: 6, y: (keyboardTop ?? size.height) / 2)] + (keyboardTop == nil ? [CGPoint(x: size.width - 6, y: size.height - 30)] : []), isSmall = !items.isEmpty && items.count <= 14
        // A menu does not tell of the dark area by itself.
        if !isModal, isSmall, let p = corners.first(where: { hit($0)?.id == Self.darkArea }) { outside = p; isModal = true }
        let isAlone = isSmall && !isModal && corners.allSatisfy { hit($0) == nil }
        guard isSmall, Self.asks(elements, size: size, isModal: isModal, isAlone: isAlone) else {
            if isModal, outside == nil { sheetTop = items.filter { $0.element.frame.y > 0 }.map { CGFloat($0.element.frame.y) }.min() }
            return
        }
        for i in items.indices { items[i].element.isInAlert = true }
        let labels: [String] = elements.filter { $0.kind == .text }.map(\.label)
        var combined = ""
        for next in labels {
            if combined.isEmpty {
                combined = next
            } else if let last = combined.last, ".?!:".contains(where: { $0 == last }) {
                combined += " " + next
            } else {
                combined += ". " + next
            }
        alert = combined
    }

    func isKey(_ n: SimulatorNode) -> Bool { keyboardTop.map { n.frame.midY > $0 && n.frame.minY >= $0 - 2 } ?? false }

    static func element(_ n: SimulatorNode) -> ScreenElement? {
        let kind: ScreenElement.Kind
        switch n.role {
        case "AXButton", "AXPopUpButton", "AXMenuButton", "AXMenuItem", "AXDisclosureTriangle": kind = .button
        case "AXLink": kind = .link
        case "AXRadioButton": kind = n.subrole == "AXTabButton" ? .tab : .button
        case "AXCheckBox", "AXSwitch": kind = .toggle
        case "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox": kind = .field
        case "AXCell", "AXRow": kind = .cell
        case "AXSlider", "AXIncrementor", "AXStepper": kind = .slider
        case "AXStaticText", "AXHeading": kind = .text
        case "AXImage": kind = .image
        // What holds others is told by them.
        default: kind = .other
        }
        let label = [n.label, kind == .field ? n.placeholder : ""].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? ""
        if [.other, .text, .image, .cell].contains(kind), label.isEmpty { return nil }
        if kind == .other, !n.children.isEmpty { return nil }
        // With the eye beside it switched on, a password stands in a field like any other.
        let isSecret = n.subrole == "AXSecureTextField" || kind == .field && ([n.label, n.placeholder, n.id].contains(where: SecretField.isNamed) || SecretField.isCard(n.value))
        // An empty field answers with its placeholder.
        let value = isSecret || n.value.isEmpty || kind == .field && n.value == n.placeholder ? nil : n.value
        let f = n.frame
        return ScreenElement(kind, label, value: value, frame: .init(x: f.minX, y: f.minY, width: f.width, height: f.height), isEnabled: n.isEnabled, isSecret: isSecret)
    }

    /// The keys stand beside everything else, around one large nameless thing at the bottom.
    private static func keyboard(_ root: SimulatorNode, _ size: CGSize) -> CGFloat? {
        root.children.filter { $0.role != "AXGroup" && $0.label.isEmpty && $0.children.isEmpty && $0.frame.width > size.width * 0.9 && $0.frame.maxY > size.height - 2 && $0.frame.height > 120 && $0.frame.height < size.height * 0.75 }
            .first { area in root.children.count { $0.role == "AXButton" && area.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) } >= 10 }?.frame.minY
    }

    /// Where the bars at the top end. What is scrolled under them can still be seen and read, but a finger there hits the bar.
    private static func roof(_ root: SimulatorNode, _ size: CGSize) -> CGFloat {
        // The title and the buttons of the bar stand beside what is scrolled, not in it. A large title lies lower and moves away.
        let bar = root.children.filter { !$0.canScroll && !$0.label.isEmpty && $0.frame.height < 60 && $0.frame.minY > 0 && $0.frame.midY < 110 }.map(\.frame.maxY).max()
        return max(bar.map { $0 + 6 } ?? 0, size.width > size.height ? 0 : size.width < 500 && size.height > 800 ? 54 : 24)
    }

    private static let controls: Set<String> = ["AXButton", "AXPopUpButton", "AXMenuButton", "AXMenuItem", "AXDisclosureTriangle", "AXLink", "AXRadioButton", "AXCheckBox", "AXSwitch",
                                                "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSlider", "AXIncrementor", "AXStepper"]

    /// Where it can be touched. Nil when something lies over all of it.
    private static func open(_ n: SimulatorNode, _ visible: CGRect, parents: [CGRect], hit: (CGPoint) -> SimulatorNode?) -> CGPoint? {
        guard !visible.isNull, visible.width >= 4, visible.height >= 8 else { return nil }
        let middle = visible.contains(n.point) ? n.point : CGPoint(x: visible.midX, y: visible.midY)
        // A row whose middle is covered shows its edges at best. For a small thing that is no more than the same point.
        let points = [middle] + (visible.height < 30 ? [] : [0.2, 0.8].map { CGPoint(x: middle.x, y: visible.minY + visible.height * $0) })
            + (visible.width < 120 ? [] : [0.1, 0.9].map { CGPoint(x: visible.minX + visible.width * $0, y: middle.y) })
        for p in points {
            // Pictures and games answer nothing, which does not mean that something is in the way.
            guard let h = hit(p) else { return p }
            let isSame = near(h.frame, n.frame) && h.label == n.label
            // "Sil" in the middle of the row "Ahmet" is a button of its own.
            let isPart = !controls.contains(h.role) && (sounds(n) || !sounds(h)) && (n.frame.insetBy(dx: -2, dy: -2).contains(h.frame) || n.children.contains { near($0.frame, h.frame) })
            let isAround = h.role == "AXGroup" && h.id != darkArea && parents.contains { near($0, h.frame) }
            if isSame || isPart || isAround { return p }
        }
        return nil
    }

    private static func sounds(_ n: SimulatorNode) -> Bool { ScreenElement(.button, n.label, frame: .init(x: 0, y: 0, width: 0, height: 0)).soundsRisky }

    private static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2 && abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2
    }

    private static func isBack(_ n: SimulatorNode) -> Bool {
        n.id == "BackButton" || n.role == "AXButton" && n.frame.minY < 130 && n.frame.minX < 60 && ["geri", "back"].contains(n.label.lowercased(with: Language.current.locale))
    }

    /// Whether all that can be read is a question: a few words and a few buttons in the middle, and nothing else on the whole screen answers. Apps do not say it themselves.
    private static func asks(_ all: [ScreenElement], size: CGSize, isModal: Bool, isAlone: Bool) -> Bool {
        guard all.contains(where: { $0.kind == .button }), all.contains(where: { $0.kind == .text }), !all.contains(where: { $0.kind == .tab || $0.kind == .slider }) else { return false }
        if isModal { return !all.contains { $0.kind == .field } }
        let box = all.map { CGRect(x: $0.frame.x, y: $0.frame.y, width: $0.frame.width, height: $0.frame.height) }.reduce(CGRect.null) { $0.union($1) }
        return isAlone && box.width < size.width * 0.9 && box.height < size.height * 0.8 && abs(box.midX - size.width / 2) < size.width * 0.1 && box.minY > 20
    }

    /// The one that was meant, on the screen as it is now. Nil: it is gone, or cannot be told from another one.
    /// `row`: the words around it when it was read. `age`: how long ago that was, in milliseconds.
    func find(_ e: ScreenElement, row: [String], age: UInt64 = 0) -> Item? {
        var same = items.filter { $0.element.kind == e.kind && $0.element.label == e.label && $0.element.isInAlert == e.isInAlert && $0.element.isSecret == e.isSecret }
            .map { (item: $0, way: Self.way($0.element.frame, e.frame)) }.sorted { $0.way < $1.way }
        // The same words around it say more than the place, which another row may have taken. Only right after it was read may they have changed, like a clock.
        let isFresh = age < (same.count > 1 ? ScreenIdentity.freshRow : ScreenIdentity.fresh), beside = same.filter { $0.item.row == row }
        if !beside.isEmpty || !isFresh { same = beside }
        guard let first = same.first else { return nil }
        // Without a name only the place tells what it is.
        if e.label.isEmpty { return first.way < 14 && abs(first.item.element.frame.width - e.frame.width) < 8 && abs(first.item.element.frame.height - e.frame.height) < 8 ? first.item : nil }
        if same.count > 1 { return first.way < 40 && same[1].way > 2 * first.way ? first.item : nil }
        return first.way < (isFresh ? max(size.width, size.height) / 3 : 120) ? first.item : nil
    }

    private static func way(_ a: ScreenElement.Frame, _ b: ScreenElement.Frame) -> CGFloat {
        hypot(a.x + a.width / 2 - b.x - b.width / 2, a.y + a.height / 2 - b.y - b.height / 2)
    }
}
