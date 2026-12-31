import EraCore
import SwiftUI

extension Tuning {
    /// "Yüksek". A level that Claude Code brings along later keeps its own word.
    static func title(ofEffort level: String) -> String {
        switch level {
        case "low": String(localized: "Düşük")
        case "medium": String(localized: "Orta")
        case "high": String(localized: "Yüksek")
        case "xhigh": String(localized: "Çok yüksek")
        case "max": String(localized: "En yüksek")
        default: level.prefix(1).uppercased() + level.dropFirst()
        }
    }

    /// `claude-opus-5-6[1m]` is "Opus 5.6", also when the Mac has not told what there is.
    static func title(ofModel name: String, in options: ModelOptions?) -> String {
        if let known = options?.choice(name) { return known.name }
        var parts = plain(name).split(separator: "-").map(String.init)
        if parts.count > 1, parts.first == "claude" { parts.removeFirst() }
        // The day it was made.
        if let last = parts.last, last.count == 8, Int(last) != nil { parts.removeLast() }
        let words = parts.filter { Int($0) == nil }.map { $0.prefix(1).uppercased() + $0.dropFirst() }, numbers = parts.filter { Int($0) != nil }
        return (words + (numbers.isEmpty ? [] : [numbers.joined(separator: ".")])).joined(separator: " ")
    }

    static let ultracodeMeaning = String(localized: "Claude büyük işleri aynı anda birçok yardımcıya böler. Daha titiz çalışır, kullanım limitini de daha hızlı tüketir.")
}

/// Every model that Claude Code has, as a menu behind any row. Those with a newer one of their kind stand apart.
struct ModelMenu<Row: View>: View {
    let options: ModelOptions
    /// As it was chosen or reported.
    let model: String?
    let choose: (ModelChoice) -> Void
    @ViewBuilder let row: Row

    var body: some View {
        let older = options.models.filter { $0.isOlder == true }
        Menu {
            choices(options.models.filter { $0.isOlder != true })
            if !older.isEmpty { Menu("Önceki modeller") { choices(older) } }
        } label: { row }
    }

    private func choices(_ models: [ModelChoice]) -> some View {
        let chosen = model.flatMap(options.choice), best = options.choice(Tuning.best)
        return ForEach(models) { m in
            Toggle(isOn: Binding { m == chosen } set: { _ in if m != chosen { choose(m) } }) {
                Text(verbatim: m.name)
                if m == best { Text("En güçlü") }
            }
        }
    }
}

struct EffortMenu<Row: View>: View {
    let levels: [String]
    let effort: String?
    let choose: (String) -> Void
    @ViewBuilder let row: Row

    var body: some View {
        Menu {
            // The highest one stands on top, like in the menu of the volume.
            ForEach(levels.reversed(), id: \.self) { level in
                Toggle(isOn: Binding { level == effort } set: { _ in if level != effort { choose(level) } }) { Text(verbatim: Tuning.title(ofEffort: level)) }
            }
        } label: { row }
            .menuOrder(.fixed)
    }
}
