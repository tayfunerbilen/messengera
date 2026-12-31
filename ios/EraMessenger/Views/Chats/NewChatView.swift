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
                ContentUnavailableView("Can't reach your Mac", systemImage: "laptopcomputer.slash")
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
        .navigationTitle("New chat")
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
    @State private var showsTuning = false

    var body: some View {
        @Bindable var starts = model.starts
        let chosen = starts.chosenProject, place = starts.options?.newPlace
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xxl) {
                ChoiceCard {
                    if let app = starts.chosenApp, let apps = starts.options?.apps {
                        AppMenu(apps: apps, app: app) { starts.app = $0.id }
                    }
                    if let options = starts.models, let tuning = starts.chosenTuning {
                        Button { showsTuning = true } label: { TuningLine(options: options, tuning: tuning, effort: starts.shownEffort) }
                            .buttonStyle(.plain)
                            .overlay(alignment: .top) { if starts.chosenApp != nil { ChoiceLine() } }
                    }
                    if starts.canChoosePermissions {
                        PermissionMenu(mode: starts.permissions) { starts.permissions = $0 } row: {
                            ChoiceMenuRow(symbol: starts.permissions.symbol, title: starts.permissions.title)
                        }
                        .buttonStyle(.plain)
                        .overlay(alignment: .top) { if starts.chosenApp != nil || starts.models != nil { ChoiceLine() } }
                    } else {
                        // It cannot be chosen here: the Claude app begins this chat in its own way.
                        ChoiceMenuRow(symbol: "hand.raised", title: String(localized: "Permissions set on your Mac"), isFixed: true)
                            .overlay(alignment: .top) { if starts.chosenApp != nil || starts.models != nil { ChoiceLine() } }
                    }
                }
                if !starts.canChoosePermissions {
                    ChoiceNote(text: String(localized: "With this account, Claude only starts answering once you've typed something in the chat on your Mac."))
                } else if starts.permissions != .ask {
                    ChoiceNote(text: starts.permissions.meaning)
                }
                ChoiceCard(title: "Project") {
                    if let chosen { ChoiceRow(symbol: "folder", title: chosen.name, isChosen: true, isFirst: true) { showsAll = true } }
                    if let place {
                        ChoiceRow(symbol: "folder.badge.plus", title: String(localized: "New project"), isChosen: chosen == nil, isFirst: chosen == nil) { starts.project = nil }
                        if chosen == nil { NewProjectName(name: $starts.projectName, place: place) }
                    }
                    if starts.options?.projects.isEmpty == false {
                        ChoiceRow(symbol: "magnifyingglass", title: String(localized: "Browse projects"), opensMore: true) { showsAll = true }
                    }
                }
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, Space.xl).padding(.vertical, Space.l)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $showsAll) { ProjectList() }
        .sheet(isPresented: $showsTuning) { TuningSheet() }
        .onChange(of: model.chatRequests) { (showsAll, showsTuning) = (false, false) }
        #if DEBUG
        .onAppear { (showsAll, showsTuning) = (Demo.screen == "new-chat-projects", Demo.screen == "new-chat-model") }
        #endif
    }
}

private struct AppMenu: View {
    let apps: [ClaudeApp]
    let app: ClaudeApp
    let choose: (ClaudeApp) -> Void

    var body: some View {
        Menu {
            ForEach(apps) { a in
                Toggle(isOn: Binding { a == app } set: { _ in if a != app { choose(a) } }) { Text(verbatim: a.name) }
            }
        } label: {
            ChoiceMenuRow(symbol: "person.crop.circle", title: app.name)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Account: \(app.name)")
    }
}

/// "Opus 5.6 · Medium", and Ultracode when it is on.
private struct TuningLine: View {
    let options: ModelOptions
    let tuning: Tuning
    let effort: String?

    var body: some View {
        let name = tuning.model ?? Tuning.best
        let title = [Tuning.title(ofModel: name == Tuning.best ? options.best : name, in: options), effort.map(Tuning.title(ofEffort:))].compactMap(\.self).joined(separator: " · ")
        let isUltracode = tuning.ultracode == true
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.l) {
                icon
                Text(verbatim: title).foregroundStyle(Color(.label)).fixedSize()
                Spacer(minLength: Space.s)
                if isUltracode { ultracode.fixedSize() }
                chevron
            }
            HStack(spacing: Space.l) {
                icon
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(verbatim: title).foregroundStyle(Color(.label))
                    if isUltracode { ultracode }
                }
                .padding(.vertical, Space.m)
                Spacer(minLength: 0)
                chevron
            }
        }
        .padding(.horizontal, Space.xl)
        .frame(minHeight: Hit.button)
        .contentShape(.rect)
    }

    private var ultracode: some View { Text(verbatim: "Ultracode").font(.rowText.weight(.semibold)).foregroundStyle(Color.ultracode) }
    private var icon: some View { Image(systemName: "cpu").foregroundStyle(Color.accentColor).frame(width: ChoiceLine.icon) }
    private var chevron: some View { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.meta) }
}

private struct TuningSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let starts = model.starts
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xxl) {
                    if let options = starts.models, let tuning = starts.chosenTuning { TuningCard(options: options, tuning: tuning, effort: starts.shownEffort) { starts.tuning = starts.tuning.with($0) } }
                }
                .padding(.horizontal, Space.xl).padding(.vertical, Space.l)
            }
            .background(Color.canvas)
            .navigationTitle("Model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.height(340), .large])
    }
}

private struct ChoiceCard<Rows: View>: View {
    var title: LocalizedStringKey?
    @ViewBuilder let rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            if let title { Text(title).font(.dayLabel).foregroundStyle(Color.meta).padding(.leading, Space.xl).accessibilityAddTraits(.isHeader) }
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

/// Opens a menu. `value`: what is chosen, when the title does not say it.
private struct ChoiceMenuRow: View {
    let symbol: String
    let title: String
    var value: String?
    var isFixed = false

    var body: some View {
        HStack(spacing: Space.l) {
            Image(systemName: symbol).foregroundStyle(isFixed ? Color.meta : .accentColor).frame(width: ChoiceLine.icon)
            Text(verbatim: title).foregroundStyle(isFixed ? Color.meta : Color(.label)).lineLimit(isFixed ? nil : 1).truncationMode(.middle)
                .padding(.vertical, isFixed ? Space.xs : 0)
            Spacer(minLength: 0)
            if let value { Text(verbatim: value).foregroundStyle(Color.meta) }
            if !isFixed { Image(systemName: "chevron.up.chevron.down").font(.footnote).foregroundStyle(Color.meta) }
        }
        .padding(.horizontal, Space.xl)
        .frame(minHeight: Hit.button)
        .contentShape(.rect)
    }
}

/// With which model the chat begins. All of it can be changed later in the chat.
private struct TuningCard: View {
    let options: ModelOptions
    let tuning: Tuning
    let effort: String?
    let choose: (Tuning) -> Void

    var body: some View {
        let name = tuning.model ?? Tuning.best, levels = options.choice(name)?.efforts ?? [], isUltracode = tuning.ultracode == true
        ChoiceCard {
            ModelMenu(options: options, model: name) { choose(Tuning(model: $0.id)) } row: {
                ChoiceMenuRow(symbol: "cpu", title: Tuning.title(ofModel: name == Tuning.best ? options.best : name, in: options))
            }
            .buttonStyle(.plain)
            if !levels.isEmpty {
                EffortMenu(levels: levels, effort: effort) { choose(Tuning(effort: $0)) } row: {
                    ChoiceMenuRow(symbol: "gauge.with.dots.needle.67percent", title: String(localized: "Effort"), value: effort.map(Tuning.title(ofEffort:)) ?? String(localized: "Default"))
                }
                .buttonStyle(.plain)
                .overlay(alignment: .top) { ChoiceLine() }
            }
            if tuning.ultracode != nil {
                Toggle(isOn: Binding { isUltracode } set: { choose(Tuning(ultracode: $0)) }) {
                    HStack(spacing: Space.l) {
                        Image(systemName: "sparkles").foregroundStyle(isUltracode ? Color.ultracode : .accentColor).frame(width: ChoiceLine.icon)
                        Text("Ultracode")
                    }
                }
                .tint(Color.ultracode)
                .padding(.horizontal, Space.xl)
                .frame(minHeight: Hit.button)
                .overlay(alignment: .top) { ChoiceLine() }
            }
        }
        if isUltracode { ChoiceNote(text: Tuning.ultracodeMeaning) }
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
            TextField("Project name", text: $name).submitLabel(.done).frame(minHeight: 30)
            Text("Leave it empty to name it after your first message. Its folder goes in \(folder).")
                .font(.quoteText).foregroundStyle(Color.meta).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, Space.xl + ChoiceLine.icon + Space.l).padding(.trailing, Space.xl)
        .padding(.bottom, Space.l)
    }

    private var folder: String { place == "~/Documents" ? String(localized: "Documents") : place }
}

private struct ProjectList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        let all = model.starts.projects, used = found(all.used), others = found(all.others)
        NavigationStack {
            List {
                if !used.isEmpty { Section("Used with this account") { rows(used) } }
                if !others.isEmpty { Section(all.used.isEmpty ? "Projects" : "Other projects") { rows(others) } }
            }
            .overlay { if used.isEmpty, others.isEmpty { ContentUnavailableView.search(text: search) } }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search")
            .navigationTitle("Projects")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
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
        let project = starts.chosenProject?.name ?? (name.isEmpty ? String(localized: "New project") : name)
        return [project, starts.chosenApp?.name].compactMap(\.self).joined(separator: "\n")
    }

    @ViewBuilder private var state: some View {
        switch progress {
        case .sending: running("Sending…")
        case .opening: running("Opening on your Mac…")
        case .waitsForMac: CenterLabel(text: String(localized: "A permission window has opened on your Mac. Allow it there to go on."))
        case .failed(let why):
            CenterLabel(text: why, color: .danger)
            HStack(spacing: Space.l) {
                Button(message.voice == nil ? "Edit" : "Delete") { model.editNewChat() }.buttonStyle(.bordered)
                Button("Try again") { model.starts.tryAgain() }.buttonStyle(.borderedProminent).disabled(!model.link.isMacReachable)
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
