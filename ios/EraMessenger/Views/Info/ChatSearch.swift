import SwiftUI

/// Finds a message in one chat. A tap leads to it.
struct ChatSearchView: View {
    @Environment(AppModel.self) private var model
    let session: String
    let onOpen: (String) -> Void
    @State private var text = ""
    @State private var isTyping = true
    /// Of the last search that has ended, with its words.
    @State private var found: (query: String, hits: [SearchHit])?

    var body: some View {
        let query = text.trimmed
        List {
            if !query.isEmpty, let found {
                ForEach(found.hits) { hit in
                    Button { onOpen(hit.id) } label: { SearchHitView(hit: hit, query: found.query) }
                        .rowInsets(vertical: 10)
                        .listRowSeparator(hit.id == found.hits.first?.id ? .hidden : .automatic, edges: .top)
                }
            }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.immediately)
        .overlay {
            if !query.isEmpty, let found, found.query == query, found.hits.isEmpty {
                ContentUnavailableView("No results for “\(query)”", systemImage: "magnifyingglass")
            }
        }
        .searchable(text: $text, isPresented: $isTyping, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search messages")
        .task(id: query) {
            guard !query.isEmpty else { return found = nil }
            let hits = await model.store.search(query, in: session)
            if !Task.isCancelled { found = (query, hits) }
        }
        .navigationTitle("Find")
        .navigationBarTitleDisplayMode(.inline)
    }
}
