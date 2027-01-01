import EraCore
import Foundation

/// An entry of the chat and its place among its neighbours: what one side writes within five minutes stands close together, and only the last
/// bubble has a tail.
struct ThreadLine: Identifiable, Equatable {
    var id: String { item.id }
    var item: ThreadItem
    /// To the entry above.
    var gap: Double
    var endsGroup = true

    static func lines(_ items: some Collection<ThreadItem>) -> [ThreadLine] {
        var out: [ThreadLine] = []
        // An older Mac sends a note when a call ends without a decision. The call itself stands there already.
        for item in items where !item.isNeedless {
            var gap = item.side == nil ? 16.0 : 12
            if case .steps = item.kind { gap = 8 } else if case .steps = out.last?.item.kind, item.side != nil { gap = 8 }
            if let last = out.last?.item, let side = item.side, last.side == side {
                let isClose = item.at - last.at < 5 * 60_000 && !last.hasSomethingBelow
                gap = isClose ? 2 : 8
                if isClose { out[out.count - 1].endsGroup = false }
            }
            out.append(ThreadLine(item: item, gap: gap))
        }
        return out
    }
}

extension ThreadItem {
    enum Side { case mine, theirs }

    /// Nil for what stands in the middle.
    var side: Side? {
        switch kind {
        case .day, .unread, .steps: nil
        case .message(let m, _): m.author == .system ? nil : m.author == .user ? .mine : .theirs
        case .card: .theirs
        case .answer: .mine
        case .call(let c): c.isOutgoing ? .mine : .theirs
        }
    }

    var card: RequestCardModel? {
        switch kind {
        case .message(_, let card): card
        case .card(let card): card
        default: nil
        }
    }

    fileprivate var at: Millis {
        switch kind {
        case .day, .unread: 0
        case .steps(let g): g.since
        case .message(let m, _): m.createdAt
        case .card(let c): c.request.createdAt
        case .answer(let a): a.at
        case .call(let c): c.at
        }
    }

    /// Buttons, or a line about how it ended.
    fileprivate var hasSomethingBelow: Bool { card.map { $0.phase.isActionable && $0.request.hasButtons || $0.note != nil } ?? false }

    fileprivate var isNeedless: Bool { if case .message(let m, _) = kind { m.author == .system && m.text == "Arama karar verilmeden bitti." } else { false } }
}
