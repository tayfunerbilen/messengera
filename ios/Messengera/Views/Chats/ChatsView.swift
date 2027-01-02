import EraCore
import SwiftUI

struct ChatsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// In a wide window. The size class says it only outside of the columns.
    let isBesideChat: Bool
    @State private var search = ""
    /// Of the last search that has ended. Stays while the next one runs, so that nothing flickers between two keys.
    @State private var found: Found?
    @State private var problem: ConnectionProblem?
    /// Here and not in the row: with the keyboard open the row may be gone.
    @State private var renaming: ChatRow?
    @State private var chosen = ChatFilter.all
    @State private var isArchiveShown = false

    private struct Found { var query: String, chats: Set<String>, messages: [SearchHit] }
    private struct Query: Equatable { var text: String, chats: Int }

    var body: some View {
        // The archive goes over the list, in the same column.
        NavigationStack {
            list.navigationDestination(isPresented: $isArchiveShown) { ArchiveView(isBesideChat: isBesideChat, renaming: $renaming) }
        }
        .renameAlert($renaming) { model.rename($0.id, to: $1) }
        #if DEBUG
        .onAppear { if Demo.screen == "archive" { isArchiveShown = true } }
        #endif
    }

    @ViewBuilder private var list: some View {
        @Bindable var model = model
        let query = search.trimmed
        List(selection: $model.chat) {
            if query.isEmpty {
                if model.link.problem == .refused { RefusedRow() }
                if let line { ConnectionLine(problem: line).listRowSeparator(.hidden) }
                if hasChips {
                    FilterChips(filter: $chosen, unread: model.store.rows.listed.count(where: \.isUnread))
                        .rowInsets(vertical: Space.s).listRowSeparator(.hidden).selectionDisabled()
                }
                let archived = model.store.rows.archived
                if !archived.isEmpty, filter == .all {
                    Button { isArchiveShown = true } label: { ArchiveRow(chats: archived) }.selectionDisabled().listRowSeparator(.hidden, edges: .top)
                }
                chats(filter.rows(model.store.rows.listed, open: model.chat))
            } else if let found {
                // The rows themselves are today's: a chat that was read meanwhile has no number any more.
                let rows = model.store.rows.filter { found.chats.contains($0.id) }
                if !rows.isEmpty { Section("Chats") { chats(rows) } }
                if !found.messages.isEmpty {
                    Section("Messages") {
                        ForEach(found.messages) { hit in
                            Button { model.open(session: hit.chat, at: hit.id) } label: { SearchHitView(hit: hit, query: found.query) }
                                .selectionDisabled()
                                .rowInsets(vertical: 10)
                                .listRowSeparator(hit.id == found.messages.first?.id ? .hidden : .automatic, edges: .top)
                        }
                    }
                }
            }
        }
        // A chat with a new message moves up, a pinned one to the top.
        .animation(reduceMotion ? nil : .default, value: model.store.rows.map(\.place))
        .animation(reduceMotion ? nil : .default, value: filter)
        .listStyle(.plain)
        // Beside a chat the list is transparent, and in the dark that is a murky grey.
        .background { Color(.systemBackground).ignoresSafeArea() }
        .scrollDismissesKeyboard(.immediately)
        .overlay { empty(query) }
        .task(id: Query(text: query, chats: model.store.rows.count)) {
            guard !query.isEmpty else { return found = nil }
            let hits = await model.store.search(query)
            if !Task.isCancelled { found = Found(query: query, chats: Set(hits.chats.map(\.id)), messages: hits.messages) }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search")
        .scrollsToTop(.chats)
        .tabTitle("Chats")
        // Both columns always stay, so the button would do nothing.
        .toolbar(removing: .sidebarToggle)
        .toolbar {
            if model.starts.isPossible {
                ToolbarItem(placement: .primaryAction) { Button("New chat", systemImage: "plus") { model.open(session: AppModel.newChat) } }
            }
        }
        .task(id: model.link.problem) {
            // Otherwise every opening of the app would flash "Connecting…".
            if model.link.problem != nil { try? await Task.sleep(for: .seconds(1)) }
            if !Task.isCancelled { problem = model.link.problem }
        }
        #if DEBUG
        .onAppear { if let text = Demo.search { search = text } }
        #endif
    }

    private func chats(_ rows: [ChatRow]) -> some View {
        ForEach(rows, id: \.place) { ChatListRow(row: $0, isFirst: $0.id == rows.first?.id, isBesideChat: isBesideChat, renaming: $renaming).tag($0.id) }
    }

    private var hasChips: Bool { model.store.rows.listed.count >= ChatFilter.fewest }
    /// Without its chips nobody could leave a filter.
    private var filter: ChatFilter { hasChips ? chosen : .all }

    /// The Mac has not told yet which chats there are.
    private var isLoading: Bool { model.store.rows.isEmpty && model.store.macName.isEmpty }

    /// While the chats are loading the mascot says the same as "Connecting…".
    private var line: ConnectionProblem? { problem == .refused || isLoading && problem == .connecting ? nil : problem }

    @ViewBuilder private func empty(_ query: String) -> some View {
        if !query.isEmpty {
            if let found, found.query == query, found.chats.isEmpty, found.messages.isEmpty {
                // Not `.search`: that one adds advice.
                ContentUnavailableView { MascotTitle(title: Text("No results for “\(query)”")) }
            }
        } else if isLoading {
            if model.link.problem == nil || model.link.problem == .connecting { Mascot(mood: .thinking, size: MascotSize.small).accessibilityElement().accessibilityLabel("Connecting…") }
        } else if model.store.rows.isEmpty, model.link.problem != .refused {
            EmptyChats(canStart: model.starts.isPossible)
        } else if filter.rows(model.store.rows.listed, open: model.chat).isEmpty, !model.store.rows.isEmpty {
            Text(filter.nothing).font(.rowText).foregroundStyle(Color.meta)
        }
    }
}

struct ChatListRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let row: ChatRow
    let isFirst: Bool
    /// There the list leaves its rows without a background, and one that moves over the others would let them through.
    let isBesideChat: Bool
    @Binding var renaming: ChatRow?
    @State private var deleting: ChatRow?
    @State private var isMuting = false

    var body: some View {
        let isOpen = model.chat == row.id
        let textStart = (typeSize.isAccessibilitySize ? AvatarSize.call : AvatarSize.row) + Space.l
        ChatRowView(row: row)
            .rowInsets(vertical: 10)
            .listRowSeparator(isFirst ? .hidden : .automatic, edges: .top)
            .alignmentGuide(.listRowSeparatorLeading) { _ in textStart }
            // On an iPhone Duo it would go on to the bar at the side.
            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
            // The system's own would be the accent colour, on which half of the row cannot be read.
            .listRowBackground(isBesideChat || isOpen ? Color(.systemBackground).overlay(Color(isOpen ? .tertiarySystemFill : .clear)) : nil)
            .swipeActions(edge: .leading) {
                readButton(row.isUnread ? "Read" : "Unread").tint(.brand)
                if !row.isArchived { pinButton(row.isPinned ? "Unpin" : "Pin", action: pin).tint(.swipeOrange) }
            }
            .swipeActions(edge: .trailing) {
                // At the edge, where a long swipe ends: it can be taken back.
                archiveButton(row.isArchived ? "Unarchive" : "Archive").tint(.brand)
                // Not `role: .destructive`: the row would vanish before the user has confirmed.
                Button("Delete", systemImage: "trash") { deleting = row }.tint(.red)
                Button(row.isMuted ? "Unmute" : "Mute", systemImage: row.isMuted ? "bell" : "bell.slash") {
                    if row.isMuted { model.mute(row.id, until: nil) } else { isMuting = true }
                }
                .tint(.swipeIndigo)
            }
            .contextMenu {
                readButton(row.isUnread ? "Mark as read" : "Mark as unread")
                if !row.isArchived { pinButton(row.isPinned ? "Unpin chat" : "Pin chat", action: pin) }
                MuteMenu(isMuted: row.isMuted) { model.mute(row.id, until: $0) }
                callButton
                renameButton
                archiveButton(row.isArchived ? "Unarchive" : "Archive")
                Divider()
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = row }
            }
            // The others come from the swipes.
            .accessibilityActions {
                callButton
                renameButton
            }
            .deleteChatDialog($deleting) { model.delete(chat: $0.id) }
            .confirmationDialog("Mute notifications", isPresented: $isMuting, titleVisibility: .visible) {
                MuteChoices { model.mute(row.id, until: $0) }
                Button("Cancel", role: .cancel) {}
            }
    }

    private func readButton(_ title: LocalizedStringKey) -> some View {
        Button(title, systemImage: row.isUnread ? "envelope.open" : "envelope.badge") {
            model.store.update { row.isUnread ? $0.markRead(row.id) : $0.markUnread(row.id) }
        }
    }

    private func pinButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: row.isPinned ? "pin.slash" : "pin", action: action)
    }

    private func archiveButton(_ title: LocalizedStringKey) -> some View {
        Button(title, systemImage: row.isArchived ? "tray.and.arrow.up" : "archivebox") { model.setArchived(!row.isArchived, chat: row.id) }
    }

    private func pin() { model.setPinned(!row.isPinned, chat: row.id) }

    private var callButton: some View {
        Button("Call", systemImage: "phone") { model.call(row.id) }.disabled(!row.canCall && model.calls.call == nil)
    }

    private var renameButton: some View { Button("Rename…", systemImage: "pencil") { renaming = row } }
}

private struct RefusedRow: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Your Mac was disconnected")
            ReconnectButton()
        }
        .listRowSeparator(.hidden, edges: .top)
    }
}

private struct EmptyChats: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let canStart: Bool

    var body: some View {
        ContentUnavailableView {
            MascotTitle(title: Text("No chats yet"))
        } description: {
            // In large text the line would end after the stroke.
            if canStart {
                Text("Tap + above to start one")
            } else {
                Text(typeSize.isAccessibilitySize ? "Type\n**/callme on** in Claude" : "Type **/callme on** in Claude")
            }
        }
    }
}
