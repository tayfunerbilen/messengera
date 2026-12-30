import SwiftUI

/// The pinned messages of a chat, the newest first.
struct AllPinsView: View {
    @Environment(\.dismiss) private var dismiss
    let thread: ThreadModel
    let onOpen: (String) -> Void

    var body: some View {
        List(thread.pinned.reversed()) { PinnedRow(message: $0, session: thread.id, onOpen: onOpen) }
            .onCanvas()
            .navigationTitle("Sabitlenen mesajlar")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: thread.pinned.isEmpty) { if thread.pinned.isEmpty { dismiss() } }
    }
}

private struct PinnedRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let message: PinnedMessage
    let session: String
    let onOpen: (String) -> Void

    var body: some View {
        let isLarge = typeSize.isAccessibilitySize
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Space.l))
        Button { onOpen(message.id) } label: {
            layout {
                Text(verbatim: message.text).font(.rowText).foregroundStyle(Color(.label)).lineLimit(isLarge ? 4 : 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: When.short(message.at, now: model.today)).font(.footnote).foregroundStyle(Color.meta)
            }
            .contentShape(.rect)
        }
        .swipeActions { Button("Kaldır", systemImage: "pin.slash", action: unpin).tint(.swipeOrange) }
        .contextMenu { Button("Sabitlemeyi kaldır", systemImage: "pin.slash", action: unpin) }
    }

    private func unpin() { model.setPinned(false, message: message.id, in: session) }
}
