import SwiftUI

/// How many are new, or only a dot when the user marked the chat by hand.
struct UnreadBadge: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Text(verbatim: count > 99 ? "99+" : "\(count)")
                .font(.badge)
                .foregroundStyle(Color.onAccent)
                .padding(.horizontal, 7)
                .frame(minWidth: 22, minHeight: 22)
                .background(Color.accentColor, in: .capsule)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .fixedSize()
                .accessibilityLabel(Text("\(count) okunmamış mesaj"))
        } else {
            Circle().fill(Color.accentColor).frame(width: 12, height: 12)
                .accessibilityElement()
                .accessibilityLabel("Okunmadı")
        }
    }
}
