import EraCore
import SwiftUI

/// Like a poll, inside the bubble. The button that sends it stands below.
struct QuestionForm: View {
    @Binding var draft: QuestionDraft

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            ForEach(draft.questions) { q in
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: q.id).fontWeight(.semibold)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(q.choices) { c in
                        ChoiceRow(choice: c, isOneOfSeveral: q.allowsMultiple, isPicked: draft.isPicked(c.label, in: q)) { draft.toggle(c.label, in: q) }
                    }
                }
            }
        }
    }
}

private struct ChoiceRow: View {
    let choice: Choice
    /// A square instead of a circle.
    let isOneOfSeveral: Bool
    let isPicked: Bool
    let tap: () -> Void

    var body: some View {
        Button(action: tap) {
            HStack(spacing: Space.l) {
                Image(systemName: isOneOfSeveral ? isPicked ? "checkmark.square.fill" : "square" : isPicked ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isPicked ? Color.accentColor : .meta)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: choice.label)
                    if let d = choice.detail, !d.isEmpty { Text(verbatim: d).font(.quoteText).foregroundStyle(Color.meta) }
                }
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, 4)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}
