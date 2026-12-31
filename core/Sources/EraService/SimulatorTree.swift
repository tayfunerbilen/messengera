import CoreGraphics
import EraVoice
import Foundation

/// The whole page as text for Claude: one line for each thing, what is in it further to the right.
/// The value of a field for a password is not in it, by the same rules as in a call.
struct SimulatorTree {
    struct Entry {
        var node: SimulatorNode
        /// Nil for what only holds others.
        var element: ScreenElement?
        var isSecret = false
        var depth = 0
    }
    /// Longer than any page that can be used. Claude would pay for every line.
    private static let mostText = 40_000

    private(set) var entries: [Entry] = []

    init(_ root: SimulatorNode, _ reading: SimulatorReading) {
        let secrets = reading.items.filter(\.element.isSecret).map(\.element.frame)
        var order = SecretField.Order(), all: [Entry] = []
        func add(_ n: SimulatorNode, _ depth: Int) {
            if reading.isKey(n) { return }
            let e = SimulatorReading.element(n)
            var isSecret = false
            if let e {
                isSecret = order.isSecret(e.kind, e.label) || e.isSecret || e.kind == .field && secrets.contains(e.frame)
            }
            let isTold = e != nil || !n.label.isEmpty
            if isTold { all.append(Entry(node: n, element: e, isSecret: isSecret, depth: depth)) }
            // What stands in a field may be there a second time, as a text of its own.
            if e?.kind == .field { return }
            for c in n.children { add(c, depth + (isTold ? 1 : 0)) }
        }
        for c in root.children { add(c, 0) }
        entries = all
    }

    var text: String { Self.text(entries[...]) }

    /// The first whose label has these words, with what is in it.
    func text(of marker: String) -> String? {
        (entries.firstIndex { $0.label.contains(marker) } ?? entries.firstIndex { Self.plain($0.label).contains(Self.plain(marker)) }).map { Self.text(branch($0)) }
    }

    /// What a finger would hit, with what is in it.
    func text(of hit: SimulatorNode) -> String {
        guard let i = entries.lastIndex(where: { $0.node.frame == hit.frame && $0.node.role == hit.role && $0.node.label == hit.label }) else {
            return Self.text([Entry(node: hit, element: nil)])
        }
        return Self.text(branch(i))
    }

    private func branch(_ i: Int) -> ArraySlice<Entry> { entries[i..<(entries[(i + 1)...].firstIndex { $0.depth <= entries[i].depth } ?? entries.endIndex)] }

    /// Upper and lower case and the kind of space do not count.
    static func plain(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ").folding(options: .caseInsensitive, locale: nil) }

    /// What a finger can touch of all that is called so. A heading often has the name of the button below it.
    static func named(_ label: String, in items: [SimulatorReading.Item]) -> [SimulatorReading.Item] {
        var same = items.filter { $0.element.label == label }
        if same.isEmpty { same = items.filter { plain($0.element.label) == plain(label) } }
        let touchable = same.filter { ![.text, .image, .other].contains($0.element.kind) }
        return touchable.isEmpty ? same : touchable
    }

    static func place(_ r: CGRect) -> String { [r.minX, r.minY, r.width, r.height].map { String(Int($0.rounded())) }.joined(separator: ",") }

    private static func text(_ entries: ArraySlice<Entry>) -> String {
        let first = entries.first?.depth ?? 0
        var all = ""
        for e in entries {
            let line = String(repeating: "  ", count: min(e.depth - first, 12)) + e.line
            if all.utf8.count + line.utf8.count > mostText { return all + "\n(The rest was left out, it is too long. Name a marker to read a part of it.)" }
            all += (all.isEmpty ? "" : "\n") + line
        }
        return all
    }
}

private extension SimulatorTree.Entry {
    var label: String { element?.label ?? node.label }

    var line: String {
        let kind = node.subrole == "AXTabButton" || node.subrole == "AXSearchField" ? node.subrole : node.role
        var words = [kind.hasPrefix("AX") ? String(kind.dropFirst(2)) : kind.isEmpty ? "-" : kind, SimulatorTree.place(node.frame)]
        if !node.isEnabled { words.append("disabled") }
        if node.isFocused { words.append("focused") }
        if node.canScroll { words.append("scrolls") }
        if isSecret { words.append("secret") }
        words.append("\"\(Self.short(label))\"")
        if !isSecret, let v = element?.value { words.append("=\"\(Self.short(v))\"") }
        return words.joined(separator: " ")
    }

    private static func short(_ s: String) -> String {
        let one = s.split(whereSeparator: \.isNewline).joined(separator: " ⏎ ")
        return one.count > 400 ? one.prefix(400) + "…" : one
    }
}
