import EraVoice
import Foundation

/// What Chrome's accessibility tree says about a page, brought down to what a person could name or touch.
enum BrowserTree {
    struct Item: Sendable, Equatable {
        var node: Int
        var kind: ScreenElement.Kind
        var label: String
        var value: String?
        var isEnabled = true
        /// In which of the dialogs of this tree.
        var dialog: Int?
        /// Its text stands in the label of a field or a switch.
        var isLabel = false
    }
    struct Page: Sendable, Equatable {
        var title = ""
        var items: [Item] = []
        /// The names of the dialogs, in order.
        var dialogs: [String] = []
    }

    private static let longest = 160
    private static let kinds: [String: ScreenElement.Kind] = [
        "button": .button, "menuitem": .button, "DisclosureTriangle": .button, "DisclosureTriangleGrouped": .button, "link": .link, "tab": .tab,
        "checkbox": .toggle, "switch": .toggle, "radio": .toggle, "menuitemcheckbox": .toggle, "menuitemradio": .toggle,
        "textbox": .field, "searchbox": .field, "combobox": .field, "spinbutton": .field, "Date": .field, "DateTime": .field, "InputTime": .field, "ColorWell": .field,
        "slider": .slider, "option": .cell, "treeitem": .cell,
        "image": .image, "img": .image, "Canvas": .other, "Video": .other,
    ]
    /// One piece of text, however many words in it are bold.
    private static let blocks: Set<String> = ["paragraph", "heading", "LabelText", "caption", "cell", "gridcell", "columnheader", "rowheader", "term", "definition", "blockquote", "status", "listitem", "DescriptionListDetail", "DescriptionListTerm"]
    private static let texts: Set<String> = ["StaticText"]

    static func clean(_ s: String) -> String {
        let t = s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return t.count > longest ? t.prefix(longest - 1) + "…" : t
    }

    private struct Node {
        var role: String, name: String, value: String?, dom: Int?, children: [String], isIgnored: Bool, said: [String: Any]
    }

    static func read(_ given: [ChromeReply]) -> Page {
        var nodes: [String: Node] = [:], isChild: Set<String> = [], order: [String] = []
        for g in given {
            guard let id = g.text("nodeId") else { continue }
            let children = g.fields["childIds"] as? [String] ?? [], value = g["value"].fields["value"]
            isChild.formUnion(children)
            order.append(id)
            nodes[id] = Node(role: g["role"].text("value") ?? "", name: clean(g["name"].text("value") ?? ""), value: (value as? String) ?? (value as? NSNumber)?.stringValue,
                             dom: g.int("backendDOMNodeId"), children: children, isIgnored: g.bool("ignored"),
                             said: g.list("properties").reduce(into: [:]) { r, p in if let n = p.text("name") { r[n] = p["value"].fields["value"] } })
        }
        var page = Page()

        func kind(_ n: Node) -> ScreenElement.Kind? {
            if n.isIgnored { return nil }
            if n.role == "button", n.said["pressed"] != nil { return .toggle }
            // Something like a text editor, which has no role of its own.
            if n.said["editable"] as? String == "richtext", n.said["focusable"] as? Bool == true { return .field }
            return kinds[n.role]
        }
        func words(_ id: String) -> String {
            guard let n = nodes[id] else { return "" }
            return n.role == "StaticText" ? n.name : n.children.map(words).filter { !$0.isEmpty }.joined(separator: " ")
        }
        func holdsMore(_ id: String) -> Bool { nodes[id].map { n in n.children.contains { c in nodes[c].map { kind($0) != nil || holdsMore(c) } ?? false } } ?? false }

        func walk(_ id: String, _ dialog: Int?, isInside: Bool, isLabel: Bool, depth: Int) {
            guard let n = nodes[id], depth < 400 else { return }
            var dialog = dialog, isInside = isInside
            let isLabel = isLabel || n.role == "LabelText"
            if !n.isIgnored, ["dialog", "alertdialog"].contains(n.role) { dialog = page.dialogs.count; page.dialogs.append(n.name) }
            if let k = kind(n), let dom = n.dom {
                var item = Item(node: dom, kind: k, label: n.name, dialog: dialog)
                item.isEnabled = n.said["disabled"] as? Bool != true
                switch k {
                case .toggle: item.value = [n.said["checked"], n.said["pressed"]].contains { $0 as? String == "true" || $0 as? String == "mixed" } ? "1" : "0"
                case .tab, .cell: if n.said["selected"] as? Bool == true { item.value = "1" }
                case .field, .slider: item.value = n.value.map(clean)
                default: break
                }
                // A picture without a name says nothing, and one on a button only names what the button does. A canvas may be a whole game.
                if k != .image || !n.name.isEmpty && !isInside { page.items.append(item) }
                isInside = true
                if k == .field { return }
            } else if !n.isIgnored, blocks.contains(n.role), let dom = n.dom, !isInside, !holdsMore(id) {
                let text = clean(words(id))
                if !text.isEmpty { page.items.append(Item(node: dom, kind: .text, label: text, dialog: dialog, isLabel: isLabel)) }
                return
            } else if texts.contains(n.role), !n.isIgnored, !isInside, let dom = n.dom, !n.name.isEmpty {
                page.items.append(Item(node: dom, kind: .text, label: n.name, dialog: dialog, isLabel: isLabel))
                return
            }
            for c in n.children { walk(c, dialog, isInside: isInside, isLabel: isLabel, depth: depth + 1) }
        }
        for id in order where !isChild.contains(id) {
            if page.title.isEmpty, nodes[id]?.role == "RootWebArea" { page.title = nodes[id]?.name ?? "" }
            walk(id, nil, isInside: false, isLabel: false, depth: 0)
        }
        let named = Set(page.items.filter { [.toggle, .field, .slider].contains($0.kind) }.map(\.label))
        page.items.removeAll { $0.isLabel && named.contains($0.label) }
        return page
    }

    /// A field for a password or a card, also while the page shows it in plain text.
    static func isSecret(_ attributes: [String: String], label: String) -> Bool {
        if attributes["type"]?.lowercased() == "password" { return true }
        if let a = attributes["autocomplete"]?.lowercased(), a.contains("password") || a.split(separator: " ").contains(where: { $0 == "one-time-code" || $0.hasPrefix("cc-") }) { return true }
        return [label, attributes["name"], attributes["id"], attributes["placeholder"]].contains { $0.map(SecretField.isNamed) == true }
    }
}
