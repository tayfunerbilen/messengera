import EraCore
import SwiftUI

enum SettingsPage: Hashable { case mac, usage, voice, betterVoice, manner }

/// One column, or the list with the chosen page beside it when the window is wide.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var width
    @State private var path: [SettingsPage] = []

    var body: some View {
        Group {
            if width == .regular {
                NavigationSplitView(columnVisibility: .constant(.all)) {
                    SettingsList(selection: chosen).toolbar(removing: .sidebarToggle).navigationSplitViewColumnWidth(min: 300, ideal: 340, max: 420)
                } detail: {
                    NavigationStack(path: rest) {
                        if let first = path.first { page(first).navigationDestination(for: SettingsPage.self, destination: page) } else { Color.canvas.ignoresSafeArea() }
                    }
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                NavigationStack(path: $path) { SettingsList(selection: nil).navigationDestination(for: SettingsPage.self, destination: page) }
            }
        }
        .onChange(of: model.tabTaps) { if model.tab == .settings { path = [] } }
        .onChange(of: model.settingsPage, initial: true) {
            guard let page = model.settingsPage else { return }
            model.settingsPage = nil
            path = [page]
        }
        #if DEBUG
        .onAppear {
            switch Demo.screen {
            case "mac", "mac-remove", "mac-away": path = [.mac]
            case "voice", "voice-phone": path = [.voice]
            case "usage", "usage-high": path = [.usage]
            case "manner": path = [.manner]
            case "better-voice": path = [.voice, .betterVoice]
            default: break
            }
        }
        #endif
    }

    @ViewBuilder private func page(_ p: SettingsPage) -> some View {
        switch p {
        case .mac: MacView()
        case .usage: UsageView()
        case .voice: VoiceView()
        case .betterVoice: BetterVoiceView()
        case .manner: MannerView()
        }
    }

    private var chosen: Binding<SettingsPage?> { Binding { path.first } set: { path = $0.map { [$0] } ?? [] } }
    /// What was opened from the chosen page.
    private var rest: Binding<[SettingsPage]> { Binding { Array(path.dropFirst()) } set: { path = path.prefix(1) + $0 } }
}

private struct SettingsList: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Voices.voiceKey) private var voiceId = ""
    @AppStorage(Voices.macVoicesKey) private var macData: Data?
    @AppStorage(Manner.styleKey) private var style = Manner.Style.warm
    /// Nil where a page covers the list, and nothing stays chosen.
    let selection: Binding<SettingsPage?>?

    var body: some View {
        List(selection: selection) {
            Section {
                NavigationLink(value: SettingsPage.mac) { SettingsRow(title: model.macName, symbol: "laptopcomputer", value: model.link.macState) }.listRowBackground(card(.mac))
                NavigationLink(value: SettingsPage.usage) { SettingsRow(title: String(localized: "Usage"), symbol: "gauge.with.dots.needle.33percent", value: usage) }.listRowBackground(card(.usage))
                if model.link.problem == .refused { ReconnectButton().listRowBackground(card(nil)) }
            }
            Section {
                NavigationLink(value: SettingsPage.voice) { SettingsRow(title: String(localized: "Voice"), symbol: "waveform", value: VoiceList(macData).chosen(voiceId)?.name ?? "") }.listRowBackground(card(.voice))
                NavigationLink(value: SettingsPage.manner) { SettingsRow(title: String(localized: "Conversation"), symbol: "bubble.left.and.bubble.right", value: style.title) }.listRowBackground(card(.manner))
                AppearanceRow().listRowBackground(card(nil))
                LanguageRow().listRowBackground(card(nil))
            }
            if let settings = model.starts.settings {
                Section {
                    Toggle(isOn: Binding { settings.isAutomatic } set: { model.starts.setAutomatic($0) }) { SettingsLabel(title: String(localized: "Add new chats automatically"), symbol: "sparkles") }
                } footer: {
                    Text("Every new chat you open on your Mac shows up here, without typing /callme on.")
                }
                .listRowBackground(card(nil))
            }
            if model.permissions.isRead { MissingPermissions(permissions: model.permissions).listRowBackground(card(nil)) }
        }
        .listStyle(.insetGrouped)
        .onCanvas()
        .scrollsToTop(.settings)
        .tabTitle("Settings")
        .task { if Demo.isOff { await model.permissions.refresh() } }
    }

    /// The account that is nearest to its limit.
    private var usage: String {
        let now = Millis.now
        return (model.usage?.accounts ?? []).flatMap(\.limits).filter { $0.model == nil }.map { $0.percent(at: now) }.max().map(UsageLimit.words) ?? ""
    }

    /// Beside a page the system makes them grey, all but the chosen one. Nil: as the system has them.
    private func card(_ page: SettingsPage?) -> Color? {
        guard let selection else { return nil }
        return page != nil && selection.wrappedValue == page ? .hairline : .card
    }
}

private struct AppearanceRow: View {
    @AppStorage(Appearance.key) private var appearance = Appearance.system

    var body: some View {
        Picker(selection: $appearance) {
            ForEach(Appearance.allCases, id: \.self) { Text(verbatim: $0.title) }
        } label: {
            SettingsLabel(title: String(localized: "Appearance"), symbol: "circle.lefthalf.filled")
        }
        .tint(Color.meta)
    }
}

/// iOS gives an app its language when it starts, so a change closes the app.
private struct LanguageRow: View {
    @Environment(AppModel.self) private var model
    @State private var wanted: Language?

    var body: some View {
        Picker(selection: Binding { Language.current } set: { if $0 != .current { wanted = $0 } }) {
            ForEach(Language.allCases, id: \.self) { Text(verbatim: $0.ownName) }
        } label: {
            SettingsLabel(title: String(localized: "Language"), symbol: "globe")
        }
        .tint(Color.meta)
        .disabled(model.calls.call != nil)
        .alert("Change the language?", isPresented: Binding { wanted != nil } set: { if !$0 { wanted = nil } }, presenting: wanted) { language in
            Button("Close Messengera") {
                language.choose()
                // Keeps what was not written to the disk yet.
                model.enteredBackground()
                exit(0)
            }
            Button("Cancel", role: .cancel) {}
        } message: { language in
            Text("Messengera closes. When you open it again, it is in \(language.ownName).")
        }
    }
}

private struct SettingsRow: View {
    let title: String
    let symbol: String
    let value: String

    var body: some View {
        LabeledContent {
            Text(verbatim: value).foregroundStyle(Color.meta)
        } label: {
            SettingsLabel(title: title, symbol: symbol)
        }
    }
}

private struct SettingsLabel: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    let symbol: String

    var body: some View {
        // Large text needs the room of the symbol.
        if typeSize.isAccessibilitySize {
            Text(verbatim: title)
        } else {
            Label { Text(verbatim: title) } icon: { Image(systemName: symbol).foregroundStyle(Color.accentColor) }
        }
    }
}

/// Only what the app needs and may not do. What is allowed is found in the settings of iOS.
private struct MissingPermissions: View {
    let permissions: Permissions

    var body: some View {
        if permissions.notifications != .granted || permissions.microphone != .granted {
            Section {
                if permissions.notifications != .granted {
                    PermissionRow(title: String(localized: "Notifications are off"), symbol: "bell.slash", state: permissions.notifications, settings: UIApplication.openNotificationSettingsURLString) {
                        await permissions.askNotifications()
                    }
                }
                if permissions.microphone != .granted {
                    PermissionRow(title: String(localized: "Microphone is off"), symbol: "mic.slash", state: permissions.microphone, settings: UIApplication.openSettingsURLString) {
                        _ = await permissions.askMicrophone()
                    }
                }
            }
        }
    }
}

private struct PermissionRow: View {
    @Environment(\.openURL) private var openURL
    let title: String
    let symbol: String
    let state: Permissions.State
    /// Its page in the settings of iOS, which has a switch only for what was asked before.
    let settings: String
    let ask: () async -> Void

    var body: some View {
        Button {
            if state == .unknown { Task { await ask() } } else if let url = URL(string: settings) { openURL(url) }
        } label: {
            LabeledContent {
                Text("Turn on").foregroundStyle(Color.accentColor)
            } label: {
                SettingsLabel(title: title, symbol: symbol).foregroundStyle(Color(.label))
            }
            .contentShape(.rect)
        }
        .accessibilityElement(children: .combine)
    }
}
