import EraCore
import SwiftUI

/// "Yeni sohbet": begins a session on the Mac and opens its chat.
struct NewChatSheet: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented) { NewChat() }
            .onChange(of: model.chatRequests) { isPresented = false }
            .onChange(of: model.starts.started) { _, chat in
                guard let chat else { return }
                model.starts.started = nil
                // With the sheet closed the user is busy elsewhere, and the chat stands at the top of the list.
                if isPresented { model.open(session: chat) }
            }
    }
}

private struct NewChat: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var isWriting: Bool

    var body: some View {
        let starts = model.starts, isRunning = starts.progress?.isRunning == true
        NavigationStack {
            Form {
                if let project = starts.chosenProject {
                    Section {
                        NavigationLink { ProjectList() } label: { LabeledContent("Proje") { Text(verbatim: project.name) } }
                    }
                    if let app = starts.chosenApp, let apps = starts.options?.apps {
                        Section("Hesap") { ForEach(apps) { AccountRow(app: $0, isChosen: $0 == app) } }
                    }
                    Section {
                        TextField("İlk mesaj", text: $text, axis: .vertical).lineLimit(4...12).focused($isWriting)
                    } footer: {
                        StartFooter(progress: starts.progress)
                    }
                }
            }
            .disabled(isRunning)
            .overlay { if starts.chosenProject == nil { nothing } }
            .navigationTitle("Yeni sohbet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Kapat", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if isRunning { ProgressView() } else {
                        Button("Başlat") { isWriting = false; starts.start(text) }.disabled(starts.chosenProject == nil || !model.link.isMacReachable)
                    }
                }
            }
        }
        // Also when the Mac comes back: other copies of Claude may be open by now.
        .task(id: model.link.isMacReachable) { if model.link.isMacReachable { starts.ask() } }
        .onChange(of: text) { starts.forgetFailure() }
        .onDisappear { starts.forgetFailure() }
    }

    @ViewBuilder private var nothing: some View {
        if !model.link.isMacReachable {
            ContentUnavailableView("Mac'ine ulaşılamıyor", systemImage: "laptopcomputer.slash")
        } else if model.starts.options == nil {
            ProgressView()
        } else {
            ContentUnavailableView("Proje yok", systemImage: "folder", description: Text("Mac'inde Claude ile açtığın klasörler burada görünür."))
        }
    }
}

private struct StartFooter: View {
    let progress: SessionStarts.Progress?

    var body: some View {
        switch progress {
        case .opening: Text("Mac'inde açılıyor…")
        case .waitsForMac: Text("Mac'inde bir izin penceresi açıldı. Devam etmesi için orada izin ver.")
        case .failed(let why): Text(verbatim: why).foregroundStyle(.red)
        case nil: EmptyView()
        }
    }
}

private struct AccountRow: View {
    @Environment(AppModel.self) private var model
    let app: ClaudeApp
    let isChosen: Bool

    var body: some View {
        Button { model.starts.app = app.id } label: {
            HStack(spacing: Space.l) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(verbatim: app.name).foregroundStyle(Color(.label))
                    // Tells two accounts apart whose names say little.
                    if !app.chats.isEmpty { Text(verbatim: app.chats.formatted(.list(type: .and, width: .narrow))).font(.rowText).foregroundStyle(Color.meta).lineLimit(1) }
                }
                Spacer(minLength: 0)
                Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Color.accentColor).opacity(isChosen ? 1 : 0)
            }
            .contentShape(.rect)
        }
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

private struct ProjectList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        let all = model.starts.options?.projects ?? [], query = search.trimmed
        let found = query.isEmpty ? all : all.filter { $0.name.matches(query) }
        List(found) { project in
            Button {
                model.starts.project = project.id
                dismiss()
            } label: {
                HStack(spacing: Space.l) {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text(verbatim: project.name).foregroundStyle(Color(.label))
                        Text(verbatim: project.place).font(.rowText).foregroundStyle(Color.meta)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Color.accentColor).opacity(project == model.starts.chosenProject ? 1 : 0)
                }
                .contentShape(.rect)
            }
            .accessibilityAddTraits(project == model.starts.chosenProject ? .isSelected : [])
        }
        .overlay { if found.isEmpty { ContentUnavailableView.search(text: search) } }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Ara")
        .navigationTitle("Proje")
        .navigationBarTitleDisplayMode(.inline)
    }
}
