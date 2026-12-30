import SwiftUI

/// What stands in the middle of the chat: days, the line above new messages, and what the Mac has to say.
struct CenterLabel: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let text: String
    var color = Color.meta

    var body: some View {
        Text(verbatim: text)
            .font(.dayLabel).foregroundStyle(color).multilineTextAlignment(.center)
            .padding(.horizontal, Space.l).padding(.vertical, 5)
            // A capsule while it is one line.
            .background(Color.card, in: .rect(cornerRadius: Radius.photo, style: .continuous))
            .frame(maxWidth: .infinity)
            .padding(.horizontal, typeSize.isAccessibilitySize ? 0 : Space.xxl)
    }
}

struct DayLabel: View {
    @Environment(AppModel.self) private var model
    let day: Date

    var body: some View { CenterLabel(text: When.day(day, now: model.today)).accessibilityAddTraits(.isHeader) }
}

/// Everything below arrived since the user was here last.
struct UnreadDivider: View {
    let count: Int

    var body: some View { CenterLabel(text: "\(count) okunmamış mesaj", color: .accentColor).accessibilityAddTraits(.isHeader) }
}
