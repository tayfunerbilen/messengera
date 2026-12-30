import SwiftUI

/// Below the header. The newest pin comes first; every tap leads to the shown message and brings up the next older one.
struct PinnedBar: View {
    @Environment(\.displayScale) private var scale
    /// The newest pin is the last one.
    let messages: [PinnedMessage]
    /// Nil: the newest.
    @Binding var shown: String?
    let onJump: (String) -> Void
    let onUnpin: (String) -> Void

    private var current: Int? { messages.firstIndex { $0.id == shown } ?? messages.indices.last }

    var body: some View {
        if let current {
            let message = messages[current]
            Button { jump(from: current) } label: {
                HStack(spacing: Space.m) {
                    PinMarks(count: messages.count, current: current)
                    Image(systemName: "pin.fill").font(.caption2).foregroundStyle(Color.meta).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    Text(verbatim: message.text.oneLine).font(.quoteText).foregroundStyle(Color(.label)).lineLimit(1)
                        .contentTransition(.opacity)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, Space.m)
                .padding(.horizontal, Space.xl)
                .frame(minHeight: Hit.button)
                .fixedSize(horizontal: false, vertical: true)
                .background(Color.canvas)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .contextMenu { Button("Sabitlemeyi kaldır", systemImage: "pin.slash") { onUnpin(message.id) } }
            .overlay(alignment: .bottom) { Color.hairline.frame(height: 1 / scale) }
            .animation(.fade, value: message.id)
            .accessibilityLabel(Text(verbatim: "Sabitlenen mesaj \(messages.count - current) / \(messages.count): \(message.text)"))
        }
    }

    private func jump(from current: Int) {
        onJump(messages[current].id)
        shown = messages[current == 0 ? messages.count - 1 : current - 1].id
    }
}

/// One part of the line for each pin, the newest at the bottom. More than four parts could not be told apart.
private struct PinMarks: View {
    let count: Int
    let current: Int
    private static let most = 4

    var body: some View {
        let first = min(max(0, current - 1), max(0, count - Self.most))
        VStack(spacing: Space.xs) {
            ForEach(first..<min(count, first + Self.most), id: \.self) { i in
                Capsule().fill(Color.accentColor).opacity(i == current ? 1 : 0.3)
            }
        }
        .frame(width: 3, height: 32)
        .accessibilityHidden(true)
    }
}
