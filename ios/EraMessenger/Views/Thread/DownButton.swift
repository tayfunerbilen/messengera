import SwiftUI

/// Back to the end of the chat, with the number of messages that arrived there meanwhile.
struct DownButton: View {
    let unread: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.down")
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.meta)
                .frame(width: Hit.min, height: Hit.min)
                .floating(in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: unread > 0 ? "En alta git, \(unread) yeni mesaj" : "En alta git"))
        .accessibilityShowsLargeContentViewer { Label("En alta git", systemImage: "chevron.down") }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .overlay(alignment: .top) {
            if unread > 0 { UnreadBadge(count: unread).visualEffect { badge, box in badge.offset(y: -box.size.height / 2) }.allowsHitTesting(false).accessibilityHidden(true) }
        }
    }
}
