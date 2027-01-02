import SwiftUI

/// The blocks of a Markdown file below each other. A long one is only laid out as far as it is seen.
struct MarkdownText: View {
    let blocks: [MarkdownBlock]
    var isLazy = false
    @State private var width: CGFloat = 320

    var body: some View {
        Group {
            if isLazy { LazyVStack(alignment: .leading, spacing: 0) { rows } } else { VStack(alignment: .leading, spacing: 0) { rows } }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .textSelection(.enabled)
    }

    private var rows: some View {
        ForEach(blocks) { block in
            MarkdownRow(block: block, before: block.id > 0 ? blocks[block.id - 1] : nil, width: width)
        }
    }
}

private struct MarkdownRow: View {
    @ScaledMetric(relativeTo: .body) private var indent = 24.0
    private static let bar: CGFloat = 3
    let block: MarkdownBlock
    let before: MarkdownBlock?
    let width: CGFloat

    var body: some View {
        HStack(alignment: .top, spacing: Space.l) {
            ForEach(0..<block.quotes, id: \.self) { i in
                Capsule().fill(Color.meta.opacity(0.4)).frame(width: Self.bar)
                    // One line beside all that belongs to the quote.
                    .padding(.top, i < (before?.quotes ?? 0) ? 0 : above)
            }
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                if block.depth > 0 {
                    marker.frame(minWidth: indent, alignment: .leading).padding(.leading, indent * CGFloat(block.depth - 1))
                }
                content
            }
            .padding(.top, above)
        }
        .foregroundStyle(block.quotes > 0 ? Color.meta : Color(.label))
    }

    private var above: CGFloat {
        guard let before else { return 0 }
        if case .heading(let n) = block.kind { return n == 1 ? 32 : n == 2 ? 28 : 20 }
        if case .heading = before.kind { return Space.m }
        if block.kind == .rule || before.kind == .rule { return 20 }
        return block.marker != nil && before.depth > 0 ? 6 : Space.l
    }

    @ViewBuilder private var marker: some View {
        switch block.marker {
        case .bullet: Text(verbatim: block.depth == 1 ? "•" : "◦").foregroundStyle(Color.meta)
        case .number(let n): Text(verbatim: "\(n).").monospacedDigit().foregroundStyle(Color.meta).padding(.trailing, Space.s)
        case .box(let isDone):
            Image(systemName: isDone ? "checkmark.square.fill" : "square").font(.subheadline).foregroundStyle(isDone ? Color.accentColor : .meta)
                .accessibilityLabel(isDone ? Text("Done") : Text("Not done"))
        // So that it stands below the words of its item.
        case nil: Text(verbatim: " ").accessibilityHidden(true)
        }
    }

    @ViewBuilder private var content: some View {
        switch block.kind {
        case .heading(let level):
            Text(block.text).font(level == 1 ? .title.bold() : level == 2 ? .title2.bold() : level == 3 ? .title3.weight(.semibold) : .headline)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        case .paragraph:
            Text(block.text).font(.body).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        case .code:
            // Trees and drawings fall apart when their lines are broken; the copy icon stays pinned above the scroll.
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Spacer(minLength: 0)
                    CopyCodeButton(text: block.text)
                }
                .padding(.horizontal, Space.l).padding(.top, Space.m)
                ScrollView(.horizontal) {
                    Text(block.text).font(.command).foregroundStyle(Color(.label)).fixedSize()
                        .padding(.horizontal, Space.l).padding(.top, Space.s).padding(.bottom, Space.l)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.card, in: .rect(cornerRadius: 14, style: .continuous))
        case .rule:
            Rectangle().fill(Color.hairline).frame(height: 1).frame(maxWidth: .infinity)
        case .table(let table):
            MarkdownTable(table: table, width: width - indent * CGFloat(block.depth) - (Self.bar + Space.l) * CGFloat(block.quotes))
        }
    }
}

private struct MarkdownTable: View {
    let table: MarkdownBlock.Table
    let width: CGFloat

    var body: some View {
        let rows = table.shown
        ScrollView(.horizontal) {
            MarkdownTableLayout(columns: table.columns.count, width: width) {
                ForEach(0..<rows.count * table.columns.count, id: \.self) { i in
                    let row = i / table.columns.count, column = i % table.columns.count
                    cell(rows[row].cells[column], table.columns[column], isHead: rows[row].isHead)
                        .overlay(alignment: .top) { if row > 0 { Rectangle().fill(Color.hairline).frame(height: 1) } }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .foregroundStyle(Color(.label))
        .background(Color.card, in: .rect(cornerRadius: 14, style: .continuous))
        .clipShape(.rect(cornerRadius: 14, style: .continuous))
    }

    private func cell(_ text: AttributedString, _ side: MarkdownBlock.Table.Side, isHead: Bool) -> some View {
        Text(text).font(isHead ? .subheadline.weight(.semibold) : .subheadline)
            .multilineTextAlignment(side == .leading ? .leading : side == .center ? .center : .trailing)
            .padding(.horizontal, Space.l).padding(.vertical, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: side == .leading ? .topLeading : side == .center ? .top : .topTrailing)
    }
}

/// Columns as wide as their words. They become narrower to fit beside each other, and only what is too much even then is scrolled.
struct MarkdownTableLayout: Layout {
    let columns: Int
    let width: CGFloat
    private static let widest: CGFloat = 280, narrowest: CGFloat = 104

    struct Cache { var widths: [CGFloat] = [], heights: [CGFloat] = [] }

    func makeCache(subviews: Subviews) -> Cache {
        var ideal = [CGFloat](repeating: 0, count: columns)
        for (i, v) in subviews.enumerated() { ideal[i % columns] = max(ideal[i % columns], v.sizeThatFits(.unspecified).width) }
        let widths = Self.widths(ideal, in: width)
        var heights = [CGFloat](repeating: 0, count: subviews.count / columns)
        for (i, v) in subviews.enumerated() { heights[i / columns] = max(heights[i / columns], v.sizeThatFits(.init(width: widths[i % columns], height: nil)).height) }
        return Cache(widths: widths, heights: heights)
    }

    static func widths(_ ideal: [CGFloat], in width: CGFloat) -> [CGFloat] {
        let whole = ideal.reduce(0, +)
        // What is left over goes to all of them, so that the table is as wide as the text.
        if whole <= width { return ideal.map { $0 + (width - whole) / CGFloat(max(ideal.count, 1)) } }
        let least = ideal.map { min($0, narrowest) }, room = width - least.reduce(0, +)
        guard room >= 0 else { return ideal.map { min($0, widest) } }
        let wish = whole - least.reduce(0, +)
        return zip(ideal, least).map { $1 + ($0 - $1) / wish * room }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        CGSize(width: cache.widths.reduce(0, +), height: cache.heights.reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        var y = bounds.minY
        for row in cache.heights.indices {
            var x = bounds.minX
            for column in 0..<columns {
                subviews[row * columns + column].place(at: CGPoint(x: x, y: y), proposal: .init(width: cache.widths[column], height: cache.heights[row]))
                x += cache.widths[column]
            }
            y += cache.heights[row]
        }
    }
}
