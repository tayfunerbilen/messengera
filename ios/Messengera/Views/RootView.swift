import EraCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Appearance.key) private var appearance = Appearance.system

    var body: some View {
        Group {
            #if DEBUG
            if PartsDemo.section != nil { PartsDemo() } else if InfoDemo.isOn { InfoDemo() } else { app }
            #else
            app
            #endif
        }
        .background { WindowAppearance(style: appearance.interfaceStyle) }
    }

    private var app: some View {
        Group {
            if model.isPaired {
                MainView()
            } else {
                PairingView(offered: model.offeredPairing)
            }
        }
        .modifier(CallWindow())
    }
}

/// Applies the chosen appearance to the window, so sheets, menus and returning to System all follow it.
private struct WindowAppearance: UIViewRepresentable {
    let style: UIUserInterfaceStyle

    func makeUIView(context: Context) -> Probe { Probe(style: style) }
    func updateUIView(_ view: Probe, context: Context) { view.style = style }

    final class Probe: UIView {
        var style: UIUserInterfaceStyle { didSet { apply() } }
        init(style: UIUserInterfaceStyle) {
            self.style = style
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }

        private func apply() {
            if let window, window.overrideUserInterfaceStyle != style { window.overrideUserInterfaceStyle = style }
        }
    }
}

private struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            // Above the tabs, not an inset: the navigation bars would stay under it.
            ReturnToCallBar().transition(.move(edge: .top).combined(with: .opacity))
            tabs
        }
        // Never without an animation: the open chat would keep the space of the status bar above its first line (iOS 27.2).
        .animation(Motion.settle(reduceMotion), value: model.calls.call != nil && !model.isCallShown)
        .modifier(MicrophoneAlert())
        .modifier(NewPairingAlert())
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in model.today = .now }
    }

    private var tabs: some View {
        TabView(selection: Binding { model.tab } set: { model.select($0) }) {
            ChatsTab()
                .tabItem { Label("Chats", systemImage: "message").environment(\.symbolVariants, .none) }
                .badge(model.store.unreadChats.count)
                .tag(Tab.chats)
            CallsView()
                .tabItem { Label("Calls", systemImage: "phone").environment(\.symbolVariants, .none) }
                .tag(Tab.calls)
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape").environment(\.symbolVariants, .none) }
                .tag(Tab.settings)
        }
    }
}

/// The list, and beside it the chat when the window is wide. The same view for both, so that nothing is lost when an iPhone Duo is folded.
private struct ChatsTab: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var width
    @State private var isInfoShown = false

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all), preferredCompactColumn: column) {
            ChatsView(isBesideChat: width != .compact)
                // Narrower ones cut the names.
                .navigationSplitViewColumnWidth(min: 300, ideal: 340, max: 420)
                // Gone before the chat slides in: the message field would stand above the tabs and then drop.
                .toolbar(tabBar, for: .tabBar)
        } detail: {
            NavigationStack {
                if model.chat == AppModel.newChat {
                    NewChatView(thread: model.store.thread(AppModel.newChat)).toolbar(tabBar, for: .tabBar)
                } else if let chat = model.chat {
                    ThreadView(thread: model.store.thread(chat), isInfoShown: $isInfoShown)
                        .id(chat)
                        .toolbar(tabBar, for: .tabBar)
                } else {
                    Color.canvas.ignoresSafeArea().overlay { if width != .compact { Mascot(size: MascotSize.welcome) } }
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: model.chat) { isInfoShown = false }
    }

    private var tabBar: Visibility { width == .compact && model.chat != nil ? .hidden : .automatic }

    /// The selection alone does not open a chat that is not in the list, as during a search.
    /// Going back from the chat info also reports the list, although the chat is what comes next.
    private var column: Binding<NavigationSplitViewColumn> {
        Binding { model.chat == nil ? .sidebar : .detail } set: { if $0 == .sidebar, width == .compact, !isInfoShown { model.chat = nil } }
    }
}

private struct MicrophoneAlert: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        @Bindable var model = model
        content.alert("Microphone is off", isPresented: $model.needsMicrophone) {
            Button("Open Settings") { if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Allow microphone access so you can talk.")
        }
    }
}

/// A pairing link was opened while a Mac is connected already.
private struct NewPairingAlert: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var failure = ""
    @State private var hasFailed = false

    func body(content: Content) -> some View {
        content
            .alert("Switch to this Mac?", isPresented: isOffered, presenting: model.offeredPairing) { code in
                Button("Switch", role: .destructive) { Task { await replace(code) } }
                Button("Cancel", role: .cancel) {}
            } message: { code in
                Text("This connects “\(code.macName)” and removes your current Mac and its chats. If you didn't create this code, cancel.")
            }
            .alert(Text(verbatim: failure), isPresented: $hasFailed) { Button("OK") {} }
    }

    private var isOffered: Binding<Bool> { Binding { model.offeredPairing != nil } set: { if !$0 { model.offeredPairing = nil } } }

    private func replace(_ code: PairingCode) async {
        if let text = await model.pair(code) { failure = text; hasFailed = true }
    }
}
