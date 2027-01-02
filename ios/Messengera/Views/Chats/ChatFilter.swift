import SwiftUI

/// What the list shows. Only what a chat can really be.
enum ChatFilter: String, CaseIterable {
    case all, unread, online

    /// With fewer chats everything is in sight anyway.
    static let fewest = 8

    var title: LocalizedStringResource {
        switch self {
        case .all: "All"
        case .unread: LocalizedStringResource("filter.unread", defaultValue: "Unread")
        case .online: "Online"
        }
    }

    var nothing: LocalizedStringKey {
        switch self {
        case .all: "All chats are archived"
        case .unread: "No unread chats"
        case .online: "No chats online"
        }
    }

    /// The open chat stays: beside it in a wide window it would vanish from the list as soon as it is read.
    func rows(_ rows: [ChatRow], open: String?) -> [ChatRow] {
        switch self {
        case .all: rows
        case .unread: rows.filter { $0.isUnread || $0.id == open }
        case .online: rows.filter { $0.isOnline || $0.id == open }
        }
    }
}

/// Above the first chat; scrolls with the list.
struct FilterChips: View {
    @Binding var filter: ChatFilter
    let unread: Int

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Space.m) {
                ForEach(ChatFilter.allCases, id: \.self) { f in
                    Button { filter = f } label: {
                        HStack(spacing: 5) {
                            Text(f.title)
                            if f == .unread, unread > 0 { Text(verbatim: "\(unread)").monospacedDigit() }
                        }
                    }
                    .buttonStyle(ChipStyle(isOn: f == filter))
                    .accessibilityAddTraits(f == filter ? .isSelected : [])
                }
            }
            // The line around a chip is not cut off.
            .padding(1)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }
}

private struct ChipStyle: ButtonStyle {
    let isOn: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.chip)
            .foregroundStyle(isOn ? Color.accentText : .meta)
            .padding(.horizontal, 14)
            .frame(minHeight: 34)
            .background(isOn ? Color.accentColor.opacity(0.14) : .clear, in: .capsule)
            .overlay { if !isOn { Capsule().strokeBorder(Color.hairline) } }
            .opacity(configuration.isPressed ? 0.6 : 1)
            // As high as a finger.
            .contentShape(.rect.inset(by: -5))
    }
}
