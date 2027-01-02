import EraCore
import SwiftUI
import Testing
import UIKit
@testable import Messengera

@MainActor @Suite(.serialized) struct SharedPartsTests {
    @Test(arguments: [("🦊", true), ("❤️", true), ("🇹🇷", true), ("👩🏽‍💻", true), ("1️⃣", true), ("a", false), ("1", false), ("#", false), ("ş", false), ("™", false)])
    func onlyEmojiBecomeAPicture(text: String, isEmoji: Bool) { #expect(text.count == 1 && text.first?.isEmoji == isEmoji) }

    @Test func thePictureKeepsTheLastEmoji() async throws {
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.rootViewController = UIHostingController(rootView: EmojiSheet(look: .constant(ChatAvatar(emoji: "🐙", color: 2))))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(500))
        func field(in view: UIView) -> UITextField? { view as? UITextField ?? view.subviews.lazy.compactMap { field(in: $0) }.first }
        let f = try #require(window.rootViewController.flatMap { field(in: $0.view) })
        #expect(f.accessibilityValue == "🐙")
        for typed in ["a", "🦊", "b"] {
            #expect(f.delegate?.textField?(f, shouldChangeCharactersIn: NSRange(location: 0, length: 0), replacementString: typed) == false)
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(f.accessibilityValue == "🦊" && f.text == "")
    }

    @Test func aChosenColourWinsOverTheOneOfTheChat() {
        #expect(AvatarColor.names.count == AvatarColor.all.count)
        #expect(AvatarColor.of("s", look: ChatAvatar(emoji: "🦊", color: 3)) == AvatarColor.all[3])
        #expect(AvatarColor.of("s", look: nil) == AvatarColor.all[AvatarColor.index(of: "s")])
    }

    @Test func appearanceDefaultsToSystemAndAppliesToWindow() async throws {
        let suite = "appearance-\(UUID())", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(Appearance.chosen(defaults) == .system)
        defaults.set("unknown", forKey: Appearance.key)
        #expect(Appearance.chosen(defaults) == .system)
        defaults.set(Appearance.dark.rawValue, forKey: Appearance.key)
        #expect(Appearance.chosen(defaults) == .dark && Appearance.dark.interfaceStyle == .dark && Appearance.dark.colorScheme == .dark)
        defaults.set(Appearance.light.rawValue, forKey: Appearance.key)
        #expect(Appearance.chosen(defaults) == .light && Appearance.light.interfaceStyle == .light && Appearance.light.colorScheme == .light)
        #expect(Appearance.system.interfaceStyle == .unspecified && Appearance.system.colorScheme == nil)

        let previous = UserDefaults.standard.object(forKey: Appearance.key)
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: Appearance.key) } else { UserDefaults.standard.removeObject(forKey: Appearance.key) }
        }
        UserDefaults.standard.removeObject(forKey: Appearance.key)
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, demo: ChatState())
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.rootViewController = UIHostingController(rootView: RootView().environment(m))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(300))
        #expect(window.overrideUserInterfaceStyle == .unspecified)

        UserDefaults.standard.set(Appearance.dark.rawValue, forKey: Appearance.key)
        try await Task.sleep(for: .milliseconds(300))
        #expect(window.overrideUserInterfaceStyle == .dark)

        UserDefaults.standard.set(Appearance.light.rawValue, forKey: Appearance.key)
        try await Task.sleep(for: .milliseconds(300))
        #expect(window.overrideUserInterfaceStyle == .light)

        UserDefaults.standard.set(Appearance.system.rawValue, forKey: Appearance.key)
        try await Task.sleep(for: .milliseconds(300))
        #expect(window.overrideUserInterfaceStyle == .unspecified)
    }
}
