import EraVoice
import Foundation

/// Tells the "Sil" of Ayşe from that of Mehmet, also after the list has moved on by itself.
enum ScreenIdentity {
    /// Milliseconds. Somebody who was asked needs longer to say yes. What was read just now may show a clock that runs, and is still the same.
    static let fresh: UInt64 = 3_000, freshRow: UInt64 = 1_000

    /// The words around each element, given all of them in the order of the page. For one of several with the same name: what stands between the one before and the one after it. For any other: its nearest neighbours that have words.
    static func surroundings(_ all: [ScreenElement]) -> [[String]] {
        struct Name: Hashable { var kind: ScreenElement.Kind, label: String }
        let names = all.map { Name(kind: $0.kind, label: $0.label) }, places = Dictionary(grouping: all.indices) { names[$0] }
        // "3 dk önce" goes on by itself.
        func said(_ i: Int) -> String { all[i].kind == .field ? all[i].steadyWords : { var e = all[i]; e.value = nil; return e.steadyWords }() }
        func hasWords(_ i: Int) -> Bool { said(i).contains(where: \.isLetter) }
        return all.indices.map { i in
            guard all[i].isTouched else { return [] }
            let alike = places[names[i]]!
            guard alike.count > 1 else { return ["<" + (all.indices[..<i].last(where: hasWords).map(said) ?? ""), ">" + (all.indices[(i + 1)...].first(where: hasWords).map(said) ?? "")] }
            let n = alike.firstIndex(of: i)!, from = n > 0 ? alike[n - 1] + 1 : 0, to = n + 1 < alike.count ? alike[n + 1] : all.count
            return (max(from, i - 8)..<i).map { "<" + said($0) } + ((i + 1)..<max(i + 1, min(to, i + 9))).map { ">" + said($0) }
        }
    }

    /// An element has no number, and two rows may take the same place one after the other. So a millionth of a point in its frame says which one it is.
    static func mark(_ e: ScreenElement, _ parts: [AnyHashable]) -> ScreenElement {
        guard e.isTouched else { return e }
        var h = Hasher(), e = e
        h.combine(parts)
        e.frame.x = whole(e.frame.x) + Double(UInt(bitPattern: h.finalize()) % 1_000_000) / 1_000_000_000
        return e
    }
    private static func whole(_ x: Double) -> Double { (x * 100).rounded() / 100 }

    /// It looks the same, whatever is behind it.
    static func looksSame(_ a: ScreenState, _ b: ScreenState) -> Bool {
        func plain(_ s: ScreenState) -> ScreenState { var s = s; for i in s.elements.indices { s.elements[i].frame.x = whole(s.elements[i].frame.x) }; return s }
        return plain(a) == plain(b)
    }
}

private extension ScreenElement {
    /// Text and pictures say themselves what they are.
    var isTouched: Bool { kind != .text && kind != .image }
}
