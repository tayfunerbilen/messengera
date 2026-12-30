import EraCore
import SwiftUI

/// A chat that has no session yet: who and where stand in the place of the messages, and the first message is written like any other.
struct NewChatView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let thread: ThreadModel
    @State private var hold = HoldToRecord()

    var body: some View {
        let starts = model.starts
        ZStack {
            Color.canvas.ignoresSafeArea()
            if let message = starts.message {
                FirstMessage(message: message, progress: starts.progress).transition(.opacity)
            } else if !model.link.isMacReachable {
                ContentUnavailableView("Mac'ine ulaşılamıyor", systemImage: "laptopcomputer.slash")
            } else if starts.options == nil {
                ProgressView()
            } else {
                Choices().transition(.opacity)
            }
        }
        .animation(Motion.settle(reduceMotion), value: starts.message?.id)
        .modifier(ComposerBar {
            Composer(thread: thread, draft: model.store.draft(thread.id), hold: $hold)
                // It takes its text only once, and a message may come back into it.
                .id(starts.message == nil)
                .disabled(!canWrite)
                .opacity(canWrite ? 1 : 0.5)
        })
        .overlay(alignment: .bottomTrailing) {
            ZStack { if let drag = hold.drag { HeldMic(drag: drag) } }
                .padding(.horizontal, Space.l).padding(.vertical, Space.m)
                .animation(Motion.quick(reduceMotion), value: hold.drag == nil)
        }
        .navigationTitle("Yeni sohbet")
        .navigationBarTitleDisplayMode(.inline)
        // Also when the Mac comes back: other copies of Claude may be open by now.
        .task(id: model.link.isMacReachable) { if model.link.isMacReachable { starts.ask() } }
    }

    private var canWrite: Bool { model.starts.message == nil && model.starts.options != nil && model.link.isMacReachable }
}

// MARK: Before the first message

private struct Choices: View {
    @Environment(AppModel.self) private var model
    @State private var showsAll = false

    var body: some View {
        @Bindable var starts = model.starts
        let near = starts.nearProjects, chosen = starts.chosenProject, count = starts.options?.projects.count ?? 0
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xxl) {
                if let app = starts.chosenApp, let apps = starts.options?.apps {
                    ChoiceCard(title: "Hesap") {
                        ForEach(apps) { a in
                            ChoiceRow(symbol: "person.crop.circle", title: a.name, isChosen: a == app, isFirst: a == apps.first) { starts.app = a.id }
                        }
                    }
                    if app.needsMac == true {
                        ChoiceNote(text: String(localized: "Bu hesapta Claude, ancak Mac'inde sohbete bir kez yazınca cevap vermeye başlar."))
                    }
                }
                ChoiceCard(title: "Proje") {
                    if let place = starts.options?.newPlace {
                        ChoiceRow(symbol: "folder.badge.plus", title: String(localized: "Yeni proje"), isChosen: chosen == nil, isFirst: true) { starts.project = nil }
                        if chosen == nil { NewProjectName(name: $starts.projectName, place: place) }
                    }
                    ForEach(near) { p in
                        ChoiceRow(symbol: "folder", title: p.name, isChosen: p == chosen, isFirst: p == near.first && starts.options?.newPlace == nil) { starts.project = p.id }
                    }
                    if count > near.count {
                        ChoiceRow(symbol: "magnifyingglass", title: String(localized: "Tüm projeler"), opensMore: true) { showsAll = true }
                    }
                }
                if starts.canChoosePermissions {
                    ChoiceCard(title: "İzinler") {
                        PermissionMenu(mode: starts.permissions) { starts.permissions = $0 } row: {
                            HStack(spacing: Space.l) {
                                Image(systemName: starts.permissions.symbol).foregroundStyle(Color.accentColor).frame(width: ChoiceLine.icon)
                                Text(verbatim: starts.permissions.title).foregroundStyle(Color(.label))
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.up.chevron.down").font(.footnote).foregroundStyle(Color.meta)
                            }
                            .padding(.horizontal, Space.xl)
                            .frame(minHeight: Hit.button)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                    ChoiceNote(text: starts.permissions.meaning)
                }
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, Space.xl).padding(.vertical, Space.l)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $showsAll) { ProjectList() }
        .onChange(of: model.chatRequests) { showsAll = false }
        #if DEBUG
        .onAppear { if Demo.screen == "new-chat-projects" { showsAll = true } }
        #endif
    }
}

private struct ChoiceCard<Rows: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text(title).font(.dayLabel).foregroundStyle(Color.meta).padding(.leading, Space.xl).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) { rows }
                .background(Color.card)
                .clipShape(.rect(cornerRadius: Radius.card, style: .continuous))
        }
    }
}

/// Below a card.
private struct ChoiceNote: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.quoteText).foregroundStyle(Color.meta).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Space.xl).padding(.top, -Space.l)
    }
}

private struct ChoiceRow: View {
    let symbol: String
    let title: String
    var isChosen = false
    var isFirst = false
    /// It leads to more instead of being chosen.
    var opensMore = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.l) {
                Image(systemName: symbol).foregroundStyle(isChosen || opensMore ? Color.accentColor : .meta).frame(width: ChoiceLine.icon)
                Text(verbatim: title).foregroundStyle(opensMore ? Color.accentColor : Color(.label)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if isChosen { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Color.accentColor) }
            }
            .padding(.horizontal, Space.xl)
            .frame(minHeight: Hit.button)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { if !isFirst { ChoiceLine() } }
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

private struct ChoiceLine: View {
    @Environment(\.displayScale) private var scale
    static let icon: CGFloat = 26

    var body: some View { Color.hairline.frame(height: 1 / scale).padding(.leading, Space.xl + Self.icon + Space.l) }
}

private struct NewProjectName: View {
    @Binding var name: String
    let place: String

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            TextField("Proje adı", text: $name).submitLabel(.done).frame(minHeight: 30)
            Text("Boş bırakırsan adını ilk mesajından alır. Klasörü \(folder) içinde açılır.")
                .font(.quoteText).foregroundStyle(Color.meta).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, Space.xl + ChoiceLine.icon + Space.l).padding(.trailing, Space.xl)
        .padding(.bottom, Space.l)
    }

    private var folder: String { place == "~/Documents" ? String(localized: "Belgeler") : place }
}

private struct ProjectList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        let all = model.starts.projects, used = found(all.used), others = found(all.others)
        NavigationStack {
            List {
                if !used.isEmpty { Section("Bu hesapta kullandıkların") { rows(used) } }
                if !others.isEmpty { Section(all.used.isEmpty ? "Projeler" : "Diğer projeler") { rows(others) } }
            }
            .overlay { if used.isEmpty, others.isEmpty { ContentUnavailableView.search(text: search) } }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Ara")
            .navigationTitle("Projeler")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Kapat", systemImage: "xmark") { dismiss() } } }
        }
    }

    private func found(_ projects: [StartProject]) -> [StartProject] { search.trimmed.isEmpty ? projects : projects.filter { $0.name.matches(search.trimmed) } }

    private func rows(_ projects: [StartProject]) -> some View {
        ForEach(projects) { project in
            let isChosen = project == model.starts.chosenProject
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
                    if isChosen { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Color.accentColor) }
                }
                .contentShape(.rect)
            }
            .accessibilityAddTraits(isChosen ? .isSelected : [])
        }
    }
}

// MARK: The first message is on its way

private struct FirstMessage: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let progress: SessionStarts.Progress?

    var body: some View {
        ScrollView {
            VStack(spacing: Space.l) {
                CenterLabel(text: place)
                // Nothing can be done with it yet.
                MessageBubble(message: message, tick: nil, hasTail: true).allowsHitTesting(false)
                state
            }
            .padding(.horizontal, Space.l).padding(.vertical, Space.l)
        }
        .defaultScrollAnchor(.bottom)
    }

    private var place: String {
        let starts = model.starts, name = starts.projectName.trimmed
        let project = starts.chosenProject?.name ?? (name.isEmpty ? String(localized: "Yeni proje") : name)
        return [project, starts.chosenApp?.name].compactMap(\.self).joined(separator: "\n")
    }

    @ViewBuilder private var state: some View {
        switch progress {
        case .sending: running("Gönderiliyor…")
        case .opening: running("Mac'inde açılıyor…")
        case .waitsForMac: CenterLabel(text: String(localized: "Mac'inde bir izin penceresi açıldı. Devam etmesi için orada izin ver."))
        case .failed(let why):
            CenterLabel(text: why, color: .danger)
            HStack(spacing: Space.l) {
                Button(message.voice == nil ? "Düzenle" : "Sil") { model.editNewChat() }.buttonStyle(.bordered)
                Button("Yeniden dene") { model.starts.tryAgain() }.buttonStyle(.borderedProminent).disabled(!model.link.isMacReachable)
            }
            .font(.action).controlSize(.large).buttonBorderShape(.capsule)
        case nil: EmptyView()
        }
    }

    private func running(_ text: LocalizedStringKey) -> some View {
        HStack(spacing: Space.m) {
            ProgressView().controlSize(.small)
            Text(text).font(.dayLabel).foregroundStyle(Color.meta)
        }
        .accessibilityElement(children: .combine)
    }
}
