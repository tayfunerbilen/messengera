import EraCore
import SwiftUI

/// The message that another one answers: in the bubble of the answer, and above the message field while it is written.
struct QuoteView: View {
    enum Place { case bubble(isOwn: Bool), composer }
    let quote: Quote
    /// Name of the chat.
    let agentName: String
    let place: Place
    var onClose: (() -> Void)?

    var body: some View {
        switch place {
        case .bubble(let isOwn):
            HStack(spacing: Space.m) {
                Rectangle().fill(Color.quoteAccent(isOwn: isOwn)).frame(width: 3)
                words(Color.quoteAccent(isOwn: isOwn), lines: 2).padding(.vertical, 6)
            }
            .padding(.trailing, Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .background(Color.quoteFill(isOwn: isOwn))
            .clipShape(.rect(cornerRadius: Radius.small, style: .continuous))
        case .composer:
            HStack(spacing: Space.m) {
                Capsule().fill(Color.quoteAccent(isOwn: false)).frame(width: 3)
                words(Color.quoteAccent(isOwn: false), lines: 1).frame(maxWidth: .infinity, alignment: .leading)
                if let onClose {
                    Button("Close", systemImage: "xmark", action: onClose)
                        .labelStyle(.iconOnly).font(.footnote.weight(.semibold)).foregroundStyle(Color.meta)
                        .frame(width: Hit.min, height: Hit.min).contentShape(.rect)
                        .padding(.vertical, -Space.s)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func words(_ color: Color, lines: Int) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: author).font(.quoteAuthor).foregroundStyle(color).lineLimit(1)
            Text(verbatim: quote.text.oneLine).font(.quoteText).foregroundStyle(Color.meta).lineLimit(lines)
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Reply to \(author): \(quote.text)"))
    }

    private var author: String { quote.author == .user ? String(localized: "You") : agentName }
}

/// Stacks a quote and the text below it. Both are as wide as the wider one, and no wider: the bubble stays as small as its words.
struct QuoteStack: Layout {
    var spacing: CGFloat = 6
    /// Below pictures: as wide as those.
    var isWide = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = width(proposal, subviews)
        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        return CGSize(width: width, height: heights.reduce(0, +) + spacing * CGFloat(max(0, subviews.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for s in subviews {
            let size = ProposedViewSize(width: bounds.width, height: nil)
            s.place(at: CGPoint(x: bounds.minX, y: y), proposal: size)
            y += s.sizeThatFits(size).height + spacing
        }
    }

    private func width(_ proposal: ProposedViewSize, _ subviews: Subviews) -> CGFloat {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        return isWide ? proposal.width ?? ideal : min(ideal, proposal.width ?? ideal)
    }
}
