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
    @State private var marker = UIView()

    private struct Found { var query: String, chats: Set<String>, messages: [SearchHit] }
    private struct Query: Equatable { var text: String, chats: Int }

    var body: some View {
        @Bindable var model = model
        let query = search.trimmed
        List(selection: $model.chat) {
            if query.isEmpty {
                if model.link.problem == .refused { RefusedRow() }
                if let line { ConnectionLine(problem: line).listRowSeparator(.hidden) }
                if hasChips {
                    FilterChips(filter: $chosen, unread: model.store.unreadChats.count)
                        .rowInsets(vertical: Space.s).listRowSeparator(.hidden).selectionDisabled()
                }
                chats(filter.rows(model.store.rows, open: model.chat))
            } else if let found {
                // The rows themselves are today's: a chat that was read meanwhile has no number any more.
                let rows = model.store.rows.filter { found.chats.contains($0.id) }
                if !rows.isEmpty { Section("Sohbetler") { chats(rows) } }
                if !found.messages.isEmpty {
                    Section("Mesajlar") {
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
        .animation(reduceMotion ? nil : .default, value: model.store.rows.map(\.id))
        .animation(reduceMotion ? nil : .default, value: filter)
        .listStyle(.plain)
        // Beside a chat the list is transparent, and in the dark that is a murky grey.
        .background { Color(.systemBackground).ignoresSafeArea() }
        .background { Marker(view: marker).accessibilityHidden(true) }
        .scrollDismissesKeyboard(.immediately)
        .overlay { empty(query) }
        .task(id: Query(text: query, chats: model.store.rows.count)) {
            guard !query.isEmpty else { return found = nil }
            let hits = await model.store.search(query)
            if !Task.isCancelled { found = Found(query: query, chats: Set(hits.chats.map(\.id)), messages: hits.messages) }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Ara")
        .renameAlert($renaming) { model.rename($0.id, to: $1) }
        .scrollsToTop(.chats)
        .tabTitle("Sohbetler")
        // Both columns always stay, so the button would do nothing.
        .toolbar(removing: .sidebarToggle)
        .task(id: model.link.problem) {
            // Otherwise every opening of the app would flash "Bağlanıyor…".
            if model.link.problem != nil { try? await Task.sleep(for: .seconds(1)) }
            if !Task.isCancelled { problem = model.link.problem }
        }
        #if DEBUG
        .onAppear { if let text = Demo.search { search = text } }
        #endif
    }

    private func chats(_ rows: [ChatRow]) -> some View {
        ForEach(rows) { ChatListRow(row: $0, isFirst: $0.id == rows.first?.id, isBesideChat: isBesideChat, marker: marker, renaming: $renaming) }
    }

    private var hasChips: Bool { model.store.rows.count >= ChatFilter.fewest }
    /// Without its chips nobody could leave a filter.
    private var filter: ChatFilter { hasChips ? chosen : .all }

    /// The Mac has not told yet which chats there are.
    private var isLoading: Bool { model.store.rows.isEmpty && model.store.macName.isEmpty }

    /// While the chats are loading a spinner says the same as "Bağlanıyor…".
    private var line: ConnectionProblem? { problem == .refused || isLoading && problem == .connecting ? nil : problem }

    @ViewBuilder private func empty(_ query: String) -> some View {
        if !query.isEmpty {
            if let found, found.query == query, found.chats.isEmpty, found.messages.isEmpty {
                // Not `.search`: that one adds advice.
                ContentUnavailableView("“\(query)” için sonuç yok", systemImage: "magnifyingglass")
            }
        } else if isLoading {
            if model.link.problem == nil || model.link.problem == .connecting { ProgressView() }
        } else if model.store.rows.isEmpty, model.link.problem != .refused {
            EmptyChats()
        } else if filter.rows(model.store.rows, open: model.chat).isEmpty {
            Text(filter.nothing).font(.rowText).foregroundStyle(Color.meta)
        }
    }
}

private struct ChatListRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let row: ChatRow
    let isFirst: Bool
    /// There the list leaves its rows without a background, and one that moves over the others would let them through.
    let isBesideChat: Bool
    /// Leads to the list.
    let marker: UIView
    @Binding var renaming: ChatRow?
    @State private var deleting: ChatRow?
    @State private var isMuting = false
    /// How far to the side the row still is, after a swipe that moves it.
    @State private var aside = 0.0

    var body: some View {
        let isOpen = model.chat == row.id
        let textStart = (typeSize.isAccessibilitySize ? AvatarSize.call : AvatarSize.row) + Space.l
        ChatRowView(row: row)
            // One piece: the preview, which the pin makes narrower, would go its own way.
            .geometryGroup()
            .offset(x: aside)
            .rowInsets(vertical: 10)
            .listRowSeparator(isFirst ? .hidden : .automatic, edges: .top)
            .alignmentGuide(.listRowSeparatorLeading) { _ in textStart }
            // On an iPhone Duo it would go on to the bar at the side.
            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
            // The system's own would be the accent colour, on which half of the row cannot be read.
            .listRowBackground(isBesideChat || isOpen ? Color(.systemBackground).overlay(Color(isOpen ? .tertiarySystemFill : .clear)) : nil)
            .swipeActions(edge: .leading) {
                readButton(row.isUnread ? "Okundu" : "Okunmadı").tint(.brand)
                pinButton(row.isPinned ? "Kaldır" : "Sabitle", action: pinSwiped).tint(.swipeOrange)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                // Not `role: .destructive`: the row would vanish before the user has confirmed.
                Button("Sil", systemImage: "trash") { deleting = row }.tint(.red)
                Button(row.isMuted ? "Sesi aç" : "Sessiz", systemImage: row.isMuted ? "bell" : "bell.slash") {
                    if row.isMuted { model.mute(row.id, until: nil) } else { isMuting = true }
                }
                .tint(.swipeIndigo)
            }
            .contextMenu {
                readButton(row.isUnread ? "Okundu işaretle" : "Okunmadı işaretle")
                pinButton(row.isPinned ? "Sabitlemeyi kaldır" : "Sabitle", action: pin)
                MuteMenu(isMuted: row.isMuted) { model.mute(row.id, until: $0) }
                callButton
                renameButton
                Divider()
                Button("Sil", systemImage: "trash", role: .destructive) { deleting = row }
            }
            // The others come from the swipes.
            .accessibilityActions {
                callButton
                renameButton
            }
            .deleteChatDialog($deleting) { model.delete(chat: $0.id) }
            .confirmationDialog("Sessize al", isPresented: $isMuting, titleVisibility: .visible) {
                MuteChoices { model.mute(row.id, until: $0) }
                Button("Vazgeç", role: .cancel) {}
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

    private func pin() { model.setPinned(!row.isPinned, chat: row.id) }

    /// A swipe takes 0.8 s to close, and until then the list cannot move its row: the new place would stay empty.
    /// So the swipe closes at once, and the row slides back while it moves.
    private func pinSwiped() {
        aside = reduceMotion ? 0 : marker.nearestList?.swipedAside ?? 0
        UIView.setAnimationsEnabled(false)
        DispatchQueue.main.async {
            UIView.setAnimationsEnabled(true)
            withAnimation(reduceMotion ? nil : .default) {
                aside = 0
                pin()
            }
        }
    }

    private var callButton: some View {
        Button("Ara", systemImage: "phone") { model.call(row.id) }.disabled(!row.canCall && model.calls.call == nil)
    }

    private var renameButton: some View { Button("Adı değiştir…", systemImage: "pencil") { renaming = row } }
}

private struct RefusedRow: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Mac'inle bağlantı kesildi")
            ReconnectButton()
        }
        .listRowSeparator(.hidden, edges: .top)
    }
}

private struct EmptyChats: View {
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ContentUnavailableView {
            Text("Henüz sohbet yok").font(.title3.bold())
        } description: {
            // In large text the line would end after the stroke.
            Text(typeSize.isAccessibilitySize ? "Claude'a\n**/callme on** yaz" : "Claude'a **/callme on** yaz")
        }
    }
}
