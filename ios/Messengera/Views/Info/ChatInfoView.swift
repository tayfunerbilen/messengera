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
    @State private var isSearching = false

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
                        ChatInfoButtons(thread: thread, onMessage: showsMessage ? { open() } : nil) { isSearching = true }
                    }
                    .infoHeader()
                }
                if let git = thread.git { GitSection(git: git, session: session) }
                Section { NavigationLink { ProjectFilesView(session: session) } label: { InfoLabel(title: "Project files", symbol: "folder") } }
                TuningSection(thread: thread)
                KeptSection(thread: thread, onOpen: open)
                SoundSection(thread: thread)
                if thread.isInBackground { MacSection(session: session, permissions: thread.permissions) }
                Section {
                    // From the rows: `state` is not observed, and the switch would jump back.
                    let row = model.store.rows.first { $0.id == session }
                    if row?.isArchived != true { PinRow(isPinned: row?.isPinned == true) { model.setPinned($0, chat: session) } }
                    if let row {
                        Button { model.setArchived(!row.isArchived, chat: session) } label: {
                            InfoLabel(title: row.isArchived ? "Unarchive chat" : "Archive chat", symbol: row.isArchived ? "tray.and.arrow.up" : "archivebox")
                        }
                        .foregroundStyle(Color(.label))
                    }
                    Button { deleting = model.store.rows.first { $0.id == session } } label: { InfoLabel(title: "Delete chat", symbol: "trash") }
                        .foregroundStyle(Color.danger)
                        .deleteChatDialog($deleting) { row in
                            if showsMessage { dismiss() }
                            model.delete(chat: row.id)
                        }
                }
            }
        }
        .listSectionSpacing(Space.xxl)
        .onCanvas()
        .followsGit(of: thread)
        .navigationTitle("Info")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(edit != nil)
        .interactiveDismissDisabled(edit != nil)
        .toolbar { buttons(thread) }
        .navigationDestination(isPresented: $isSearching) { ChatSearchView(session: session, onOpen: open) }
        #if DEBUG
        .onAppear { if ["info-edit", "info-emoji", "info-crop"].contains(Demo.screen) { edit = ChatEdit(name: thread.name) } }
        #endif
    }

    @ToolbarContentBuilder private func buttons(_ thread: ThreadModel) -> some ToolbarContent {
        if edit != nil {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { change { edit = nil } } }
            ToolbarItem(placement: .confirmationAction) { Button("Done", action: save) }
        } else {
            if isSheet { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
            ToolbarItem(placement: .primaryAction) { Button("Edit") { problem = nil; change { edit = ChatEdit(name: thread.name) } } }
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
    @State private var hasFailed = false

    var body: some View {
        VStack(spacing: Space.s) {
            AvatarEditor(session: thread.id, name: thread.name, picture: picture, hasCaption: false).padding(.bottom, Space.m)
            VStack(spacing: Space.s) {
                Text(verbatim: thread.name).font(.infoName).lineLimit(3)
                if !line.isEmpty { Text(verbatim: line).font(.rowText).foregroundStyle(Color.meta) }
            }
            .accessibilityElement(children: .combine)
            if hasFailed { Text(verbatim: AppModel.noRoom).font(.quoteText).foregroundStyle(Color.danger) }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    private var line: String { [thread.project, thread.status.header].filter { !$0.isEmpty }.joined(separator: " · ") }

    /// Kept at once: here nothing else is being edited.
    private var picture: Binding<ChatEdit.Picture> {
        Binding { .kept } set: { hasFailed = !model.keep(ChatEdit(name: thread.name, picture: $0), of: thread.id) }
    }
}

private struct ChatInfoButtons: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let thread: ThreadModel
    let onMessage: (() -> Void)?
    let onSearch: () -> Void

    var body: some View {
        let isLarge = typeSize.isAccessibilitySize
        let layout = isLarge ? AnyLayout(VStackLayout(spacing: Space.m)) : AnyLayout(HStackLayout(spacing: Space.xxl))
        FloatingGroup {
            layout {
                if let onMessage { Button("Message", systemImage: "message", action: onMessage) }
                Button("Call", systemImage: "phone") { model.call(thread.id) }.disabled(!thread.canCall && model.calls.call == nil)
                Button("Find", systemImage: "magnifyingglass", action: onSearch)
            }
        }
        .buttonStyle(InfoButtonStyle(isWide: isLarge))
    }
}

/// A floating symbol above its word; both in one capsule when the letters are large.
private struct InfoButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    let isWide: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(InfoButtonLabel(isWide: isWide))
            .opacity(configuration.isPressed ? 0.6 : isEnabled ? 1 : 0.4)
            .contentShape(.rect)
    }
}

private struct InfoButtonLabel: LabelStyle {
    let isWide: Bool

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if isWide {
            HStack(spacing: Space.l) {
                configuration.icon.foregroundStyle(Color.accentColor)
                configuration.title
            }
            .font(.body)
            .padding(.vertical, Space.m)
            .frame(maxWidth: .infinity, minHeight: Hit.button)
            .floating(in: .capsule)
        } else {
            VStack(spacing: 6) {
                configuration.icon.font(.title3).foregroundStyle(Color.accentColor).frame(width: 76, height: Hit.button).floating(in: .capsule)
                configuration.title.font(.footnote.weight(.medium))
            }
        }
    }
}

/// What was kept from the chat: its pictures and files, and what the user pinned.
private struct KeptSection: View {
    let thread: ThreadModel
    let onOpen: (String) -> Void

    var body: some View {
        let files = thread.kept.count
        if files > 0 || !thread.pinned.isEmpty {
            Section {
                if files > 0 {
                    NavigationLink { ChatMediaView(thread: thread) } label: { InfoRow(title: "Media and files", symbol: "photo", value: "\(files)") }
                }
                if !thread.pinned.isEmpty {
                    NavigationLink { AllPinsView(thread: thread, onOpen: onOpen) } label: { InfoRow(title: "Pinned messages", symbol: "pin", value: "\(thread.pinned.count)") }
                }
            }
        }
    }
}

/// Whether the chat sounds, and the calls with it.
private struct SoundSection: View {
    @Environment(AppModel.self) private var model
    let thread: ThreadModel

    var body: some View {
        let calls = model.store.calls.filter { $0.call.sessionId == thread.id }
        Section {
            Menu {
                if thread.isMuted { Button("Unmute", systemImage: "bell") { model.mute(thread.id, until: nil) } } else { MuteChoices { model.mute(thread.id, until: $0) } }
            } label: {
                InfoRow(title: "Notifications", symbol: thread.isMuted ? "bell.slash" : "bell", value: thread.isMuted ? String(localized: "Muted") : String(localized: "On"), hasMenu: true)
            }
            .foregroundStyle(Color(.label))
            if !calls.isEmpty {
                NavigationLink { ChatCallsView(session: thread.id) } label: {
                    InfoRow(title: "Calls", symbol: "phone.arrow.up.right", value: "\(calls.reduce(0) { $0 + $1.count })")
                }
            }
        }
    }
}

/// Begun on the phone: the Claude app on the Mac does not have it yet.
private struct MacSection: View {
    @Environment(AppModel.self) private var model
    let session: String
    let permissions: PermissionMode
    @State private var isAsking = false

    var body: some View {
        Section {
            PermissionMenu(mode: permissions) { model.setPermissions($0, of: session) } row: {
                InfoRow(title: "Permissions", symbol: permissions.symbol, value: permissions.title, hasMenu: true)
            }
            .foregroundStyle(Color(.label))
            .disabled(!model.link.isMacReachable)
        } footer: {
            Text(verbatim: permissions.meaning).foregroundStyle(Color.meta)
        }
        Section {
            Button { isAsking = true } label: { InfoLabel(title: "Open in Claude on your Mac", symbol: "macbook") }
                .foregroundStyle(Color(.label))
                .disabled(!model.link.isMacReachable)
                .confirmationDialog("Open in Claude on your Mac?", isPresented: $isAsking, titleVisibility: .visible) {
                    Button("Open on Mac") { model.openOnMac(session) }
                } message: {
                    Text("The chat picks up there where it left off. Before you can write from here again, you need to type something in it on your Mac.")
                }
        } footer: {
            Text("This chat is running in the background on your Mac.").foregroundStyle(Color.meta)
        }
    }
}

private struct PinRow: View {
    let isPinned: Bool
    let set: (Bool) -> Void

    var body: some View {
        Toggle(isOn: Binding { isPinned } set: { set($0) }) { InfoLabel(title: "Pin to top", symbol: "pin") }
    }
}

struct InfoRow: View {
    let title: LocalizedStringKey
    let symbol: String
    let value: String
    var hasMenu = false

    var body: some View {
        LabeledContent {
            HStack(spacing: Space.s) {
                Text(verbatim: value)
                if hasMenu { Image(systemName: "chevron.up.chevron.down").imageScale(.small).accessibilityHidden(true) }
            }
            .foregroundStyle(Color.meta)
        } label: {
            InfoLabel(title: title, symbol: symbol)
        }
        .contentShape(.rect)
    }
}

/// Its symbol has the colour of the words. Large letters need its room.
struct InfoLabel: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: LocalizedStringKey
    let symbol: String
    var color: Color?

    var body: some View {
        if typeSize.isAccessibilitySize { Text(title) } else { Label { Text(title) } icon: { Image(systemName: symbol).foregroundStyle(color.map(AnyShapeStyle.init) ?? AnyShapeStyle(.foreground)) } }
    }
}

extension View {
    /// Not in the style of a section title. The same place with and without editing, so that the picture stands still.
    func infoHeader() -> some View {
        textCase(nil).foregroundStyle(Color(.label)).padding(.top, Space.l).listRowInsets(EdgeInsets())
    }
}
