import EraCore
import SwiftUI

/// Who this chat is: name, picture, and what was kept from it. Needs a navigation stack around it.
struct ChatInfoView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let session: String
    /// From the call list, where the chat is not one step back.
    var showsMessage = false
    /// Over the chat in a wide window, where there is no way back.
    var isSheet = false
    /// What was changed and not kept yet. Nil: nothing is being edited.
    @State private var edit: ChatEdit?
    @State private var problem: String?
    @State private var deleting: ChatRow?

    var body: some View {
        let thread = model.store.thread(session)
        List {
            if edit != nil {
                ChatInfoEditor(session: session, edit: Binding { edit ?? ChatEdit() } set: { edit = $0 }, problem: problem, onSubmit: save)
            } else {
                // A header, because a row cuts the corners of the tiles.
                Section {} header: {
                    VStack(spacing: Space.xxl) {
                        ChatInfoHead(thread: thread)
                        ChatInfoTiles(thread: thread, onMessage: showsMessage ? { open() } : nil)
                    }
                    .infoHeader()
                }
                PinnedSection(thread: thread, onOpen: open)
                PhotoSection(thread: thread)
                FileSection(thread: thread)
                Section {
                    Button("Sohbeti sil", role: .destructive) { deleting = model.store.rows.first { $0.id == session } }
                        .foregroundStyle(Color.danger)
                        .deleteChatDialog($deleting) { row in
                            if showsMessage { dismiss() }
                            model.delete(chat: row.id)
                        }
                }
            }
        }
        .listSectionSpacing(Space.xxl)
        .navigationTitle("Bilgi")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(edit != nil)
        .interactiveDismissDisabled(edit != nil)
        .toolbar { buttons(thread) }
        #if DEBUG
        .onAppear { if ["info-edit", "info-emoji", "info-crop"].contains(Demo.screen) { edit = ChatEdit(name: thread.name) } }
        #endif
    }

    @ToolbarContentBuilder private func buttons(_ thread: ThreadModel) -> some ToolbarContent {
        if edit != nil {
            ToolbarItem(placement: .cancellationAction) { Button("Vazgeç") { change { edit = nil } } }
            ToolbarItem(placement: .confirmationAction) { Button("Bitti", action: save) }
        } else {
            if isSheet { ToolbarItem(placement: .cancellationAction) { Button("Kapat", systemImage: "xmark") { dismiss() } } }
            ToolbarItem(placement: .primaryAction) { Button("Düzenle") { problem = nil; change { edit = ChatEdit(name: thread.name) } } }
        }
    }

    private func change(_ body: () -> Void) { withAnimation(Motion.settle(reduceMotion), body) }

    private func save() {
        guard let edit else { return }
        guard model.keep(edit, of: session) else { return problem = AppModel.noRoom }
        change { self.edit = nil }
    }

    /// Back to the chat, at this message. The chat closes its info by itself; closing it twice would close the chat.
    private func open(_ message: String? = nil) {
        if showsMessage { dismiss() }
        model.open(session: session, at: message)
    }
}

private struct ChatInfoHead: View {
    @Environment(AppModel.self) private var model
    let thread: ThreadModel

    var body: some View {
        VStack(spacing: Space.s) {
            Avatar(id: thread.id, name: thread.name, size: AvatarSize.info).padding(.bottom, Space.m)
            Text(verbatim: thread.name).font(.title2.weight(.semibold)).lineLimit(2)
            Text(verbatim: [thread.project, model.status(of: thread)].filter { !$0.isEmpty }.joined(separator: " · ")).font(.rowText).foregroundStyle(Color.meta)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

private struct ChatInfoTiles: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let thread: ThreadModel
    let onMessage: (() -> Void)?

    var body: some View {
        let isLarge = typeSize.isAccessibilitySize
        let layout = isLarge ? AnyLayout(VStackLayout(spacing: Space.m)) : AnyLayout(HStackLayout(spacing: Space.m))
        layout {
            if let onMessage { Button("Mesaj", systemImage: "message", action: onMessage) }
            Button("Ara", systemImage: "phone") { model.call(thread.id) }.disabled(!thread.canCall && model.calls.call == nil)
            MuteMenu(isMuted: thread.isMuted) { model.mute(thread.id, until: $0) }
        }
        .menuStyle(.button)
        .buttonStyle(TileButtonStyle(isWide: isLarge))
    }
}

/// Symbol above its word; beside it when the letters are large.
private struct TileButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    let isWide: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(TileLabelStyle(isWide: isWide))
            .foregroundStyle(Color.accentColor)
            .padding(.vertical, Space.m)
            .frame(maxWidth: .infinity, minHeight: 60)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: Radius.bubble, style: .continuous))
            .opacity(configuration.isPressed ? 0.6 : isEnabled ? 1 : 0.4)
            .contentShape(.rect)
    }
}

private struct TileLabelStyle: LabelStyle {
    @ScaledMetric(relativeTo: .title3) private var symbol = 24.0
    let isWide: Bool

    func makeBody(configuration: Configuration) -> some View {
        let layout = isWide ? AnyLayout(HStackLayout(spacing: Space.l)) : AnyLayout(VStackLayout(spacing: Space.s))
        layout {
            configuration.icon.symbolVariant(.fill).font(.title3).frame(height: symbol)
            configuration.title.font(.footnote.weight(.medium))
        }
    }
}

extension View {
    /// Not in the style of a section title. The same place with and without editing, so that the picture stands still.
    func infoHeader() -> some View {
        textCase(nil).foregroundStyle(Color(.label)).padding(.top, Space.l).listRowInsets(EdgeInsets())
    }
}
