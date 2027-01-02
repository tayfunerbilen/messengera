import SwiftUI

/// Above the first chat: the way to those that were put away.
struct ArchiveRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let chats: [ChatRow]

    var body: some View {
        let asking = chats.count { $0.preview.kind == .question }, unread = chats.count(where: \.isUnread)
        HStack(spacing: Space.l) {
            if !typeSize.isAccessibilitySize {
                Image(systemName: "archivebox").font(.title3).foregroundStyle(Color.meta).frame(width: AvatarSize.row)
            }
            Text("Archived").font(.rowTitle).foregroundStyle(Color(.label)).frame(maxWidth: .infinity, alignment: .leading)
            // Orange is what waits for the user, here as everywhere.
            Text(verbatim: "\(asking > 0 ? asking : unread > 0 ? unread : chats.count)")
                .font(.rowText).monospacedDigit().foregroundStyle(asking > 0 ? Color.asked : unread > 0 ? .accentText : .meta)
            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(Color.meta)
        }
        .frame(minHeight: 30)
        .rowInsets(vertical: 10)
        .alignmentGuide(.listRowSeparatorLeading) { _ in typeSize.isAccessibilitySize ? 0 : AvatarSize.row + Space.l }
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(asking > 0 ? Text("Archived, \(asking) waiting for you") : unread > 0 ? Text("Archived, \(unread) unread") : Text("Archived, \(chats.count) chats"))
    }
}

struct ArchiveView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let isBesideChat: Bool
    @Binding var renaming: ChatRow?

    var body: some View {
        @Bindable var model = model
        let rows = model.store.rows.archived
        List(selection: $model.chat) {
            ForEach(rows, id: \.place) { ChatListRow(row: $0, isFirst: $0.id == rows.first?.id, isBesideChat: isBesideChat, renaming: $renaming).tag($0.id) }
        }
        .animation(.default, value: rows.map(\.place))
        .listStyle(.plain)
        .background { Color(.systemBackground).ignoresSafeArea() }
        .navigationTitle("Archived")
        .navigationBarTitleDisplayMode(.inline)
        // The last one was taken out.
        .onChange(of: rows.isEmpty) { if rows.isEmpty { dismiss() } }
    }
}
