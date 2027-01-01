import EraCore
import Intents
import SwiftUI
import UserNotifications

@main
struct EraApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase

    /// Before anything else, because the texts that the app shares with the Mac follow it.
    init() {
        Language.process = .ofApp
        AppGroup.language = .ofApp
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(delegate.model)
                .environment(\.locale, Language.formats)
                .onOpenURL { url in
                    if let code = try? PairingCode(url: url) { delegate.model.offeredPairing = code } else if let link = WidgetLink(url) { delegate.model.open(link) }
                }
                .onContinueUserActivity("INStartCallIntent", perform: call)
                // The video button on the system's screen of a call still sends the older one.
                .onContinueUserActivity("INStartVideoCallIntent", perform: call)
                .onContinueUserActivity("INSendMessageIntent") { activity in
                    // iOS suggests chats that wrote before.
                    let intent = activity.interaction?.intent as? INSendMessageIntent
                    if let session = intent?.conversationIdentifier { delegate.model.show(session) }
                }
        }
        .onChange(of: delegate.model.canTurn) { AppDelegate.orientationsChanged() }
        .onChange(of: phase, initial: true) { _, p in
            switch p {
            case .active: delegate.model.becameActive()
            case .background: delegate.model.enteredBackground()
            default: break
            }
        }
    }

    private func call(_ activity: NSUserActivity) {
        let intent = activity.interaction?.intent
        // The handle is the session id. By name, because the class of the older intent is deprecated.
        let session = (intent?.value(forKey: "contacts") as? [INPerson])?.first?.personHandle?.value
        delegate.model.call(tapped: session, isVideo: activity.activityType == "INStartVideoCallIntent" || (intent as? INStartCallIntent)?.callCapability == .videoCall)
    }
}

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Created before anything can arrive: a VoIP push may launch the app without a window.
    /// Static, because `UIApplication.shared.delegate` is a wrapper of SwiftUI.
    static let model: AppModel = {
        #if DEBUG
        if let m = Demo.modelFromLaunchArguments() { return m }
        if CommandLine.arguments.contains("-silent-audio") {
            let m = AppModel(audio: ScriptedAudio(), useCallKit: !CommandLine.arguments.contains("-no-callkit"))
            if CommandLine.arguments.contains("-auto-answer") { m.calls.autoAnswer() }
            if let s = ProcessInfo.processInfo.environment["ERA_PAIR"], let code = PairingCode(pasted: s) {
                Task { _ = await m.pair(code) }
            }
            return m
        }
        #endif
        return AppModel()
    }()
    var model: AppModel { Self.model }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().setNotificationCategories(AlertCategory.all)
        // On every launch: a push may start the app without a window, and the Mac needs the token then too.
        model.registerForAlerts()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        model.received(alertToken: token)
    }

    /// A silent push: only the widgets want to know.
    func application(_ application: UIApplication, didReceiveRemoteNotification info: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        guard let glance = PushPayload.glance(info, pairing: Pairing.load()) else { return .noData }
        return AppGroup.keep(glance) ? .newData : .noData
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let c = UISceneConfiguration(name: nil, sessionRole: session.role)
        c.delegateClass = SceneDelegate.self
        return c
    }

    /// Only a window that is wide and high turns, the open iPhone Duo, and photos and videos on every phone.
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        let t = window?.windowScene?.traitCollection
        return model.canTurn || t?.horizontalSizeClass == .regular && t?.verticalSizeClass == .regular ? [.portrait, .landscape] : .portrait
    }

    /// Asks the system to look at the answer above again.
    static func orientationsChanged(in scene: UIWindowScene? = nil) {
        for s in scene.map({ [$0] }) ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for w in s.windows { w.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations() }
        }
    }
}

/// SwiftUI keeps the window; this one only gets what SwiftUI does not pass on.
@MainActor
final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        if let item = options.shortcutItem { QuickActions.run(item, AppDelegate.model) }
        // An iPhone Duo was opened or folded, so other orientations are allowed now.
        (scene as? UIWindowScene)?.registerForTraitChanges([UITraitHorizontalSizeClass.self, UITraitVerticalSizeClass.self]) { (scene: UIWindowScene, _: UITraitCollection) in
            AppDelegate.orientationsChanged(in: scene)
        }
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor item: UIApplicationShortcutItem, completionHandler done: @escaping (Bool) -> Void) {
        QuickActions.run(item, AppDelegate.model)
        done(true)
    }
}

/// A long press on the icon calls one of the first chats.
@MainActor
enum QuickActions {
    static func items(_ rows: [ChatRow]) -> [UIApplicationShortcutItem] {
        rows.filter(\.canCall).prefix(3).map {
            UIApplicationShortcutItem(type: "call", localizedTitle: $0.name, localizedSubtitle: String(localized: "Voice call"), icon: UIApplicationShortcutIcon(systemImageName: "phone"),
                                      userInfo: ["session": $0.id as NSString])
        }
    }

    static func run(_ item: UIApplicationShortcutItem, _ model: AppModel) {
        if let session = item.userInfo?["session"] as? String { model.call(session) }
    }
}
