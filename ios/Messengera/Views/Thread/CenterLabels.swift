import SwiftUI

/// What stands in the middle of the chat: days, the line above new messages, and what the Mac has to say.
struct CenterLabel: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let text: String
    var color = Color.meta
    /// Over the messages.
    var isFloating = false

    var body: some View {
        // A capsule while it is one line.
        let shape = RoundedRectangle(cornerRadius: Radius.photo, style: .continuous)
        Text(verbatim: text)
            .font(.dayLabel).foregroundStyle(color).multilineTextAlignment(.center)
            .padding(.horizontal, Space.l).padding(.vertical, 5)
            .background { shape.fill(Color.card).shadow(color: .black.opacity(isFloating ? 0.12 : 0), radius: 5, y: 1) }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, typeSize.isAccessibilitySize ? 0 : Space.xxl)
    }
}

struct DayLabel: View {
    @Environment(AppModel.self) private var model
    let day: Date
    var isFloating = false

    var body: some View { CenterLabel(text: When.day(day, now: model.today), isFloating: isFloating).accessibilityAddTraits(.isHeader) }
}

/// Everything below arrived since the user was here last.
struct UnreadDivider: View {
    let count: Int

    var body: some View { CenterLabel(text: String(localized: "\(count) unread messages"), color: .accentText).accessibilityAddTraits(.isHeader) }
}
