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

    @Test func codeBlockCopiesOnlyTheCodeOfThatBlock() {
        let parts = AgentText.styledParts("Run this:\n\n```bash\nnpm run dev\ncurl localhost:3000\n\n```\n\nAnd:\n\n```json\n{\"ok\": true}\n   \n```").filter(\.isCode)
        #expect(parts.count == 2)
        #expect(CopyCodeButton.plain(parts[0].text) == "npm run dev\ncurl localhost:3000")
        #expect(CopyCodeButton.plain(parts[1].text) == "{\"ok\": true}")
    }
}
