import SwiftUI

/// "Yeni arama": whom to call.
struct NewCallSheet: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var isPresented: Bool
    @State private var chosen: String?

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented) {
            // Only now: iOS may have to ask for the microphone, and nothing can be shown above a sheet that is leaving.
            if let chosen { model.call(chosen) }
            chosen = nil
        } content: {
            CallableChats { chosen = $0; isPresented = false }
        }
        .onChange(of: model.chatRequests) { isPresented = false }
    }
}

private struct CallableChats: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    let onPick: (String) -> Void
    @State private var search = ""

    var body: some View {
        let all = model.store.rows.callable, found = search.trimmed.isEmpty ? all : all.filter { $0.name.matches(search.trimmed) || $0.project.matches(search.trimmed) }
        NavigationStack {
            List(found) { row in
                Button { onPick(row.id) } label: {
                    HStack(alignment: typeSize.isAccessibilitySize ? .top : .center, spacing: Space.l) {
                        Avatar(id: row.id, name: row.name, size: AvatarSize.call, presence: row.isOnline ? .online : .offline)
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text(verbatim: row.name).font(.rowTitle).foregroundStyle(Color(.label))
                            if !row.project.isEmpty { Text(verbatim: row.project).font(.rowText).foregroundStyle(Color.meta) }
                        }
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .rowInsets(vertical: 9)
                .accessibilityValue(row.isOnline ? "çevrimiçi" : "çevrimdışı")
                .alignmentGuide(.listRowSeparatorLeading) { _ in AvatarSize.call + Space.l }
                .listRowSeparator(row.id == found.first?.id ? .hidden : .automatic, edges: .top)
            }
            .listStyle(.plain)
            .overlay {
                if all.isEmpty {
                    ContentUnavailableView { Text("Henüz sohbet yok").font(.title3.bold()) } description: { Text("Claude'a **/callme on** yaz") }
                } else if found.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Ara")
            .navigationTitle("Yeni arama")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Vazgeç", systemImage: "xmark") { dismiss() } } }
        }
    }
}

extension [ChatRow] {
    /// Pinned chats first, then those that are there, each in the order of the chat list.
    var callable: [ChatRow] {
        let all = filter(\.canCall)
        return all.filter(\.isPinned) + all.filter { !$0.isPinned && $0.isOnline } + all.filter { !$0.isPinned && !$0.isOnline }
    }
}
