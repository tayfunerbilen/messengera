import EraCore
import SwiftUI
import Testing
import UIKit
@testable import EraMessenger

/// List and chat in one window. An iPhone Duo is played with a window that changes its size.
@MainActor @Suite(.serialized) struct FrameTests {
    private let model: AppModel
    private let window: UIWindow

    init() throws {
        var state = ChatState()
        state.macName = "Mac"
        for i in 0..<12 { state.add(ChatMessage(id: "m\(i)", sessionId: "s\(i)", author: .agent, text: "Yedek hazır, testler geçti.", createdAt: .now - Int64(i) * 60_000)) }
        model = AppModel(audio: ScriptedAudio(), useCallKit: false, demo: state)
        model.demo(pairing: Pairing(config: RelayConfig(relay: "http://127.0.0.1:1", room: "oda", token: "", rootKey: ""), macName: "Mac"), callRequest: nil)
        window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.rootViewController = UIHostingController(rootView: RootView().environment(model))
    }

    private func show(_ size: CGSize, _ width: UIUserInterfaceSizeClass) async throws {
        window.traitOverrides.horizontalSizeClass = width
        window.frame = CGRect(origin: .zero, size: size)
        window.isHidden = false
        try await Task.sleep(for: .seconds(1))
    }
    private func fold() async throws { try await show(CGSize(width: 402, height: 678), .compact) }
    private func unfold() async throws { try await show(CGSize(width: 951, height: 669), .regular) }

    @Test func foldingKeepsTheChat() async throws {
        defer { window.isHidden = true }
        try await unfold()
        model.chat = "s3"
        try await Task.sleep(for: .seconds(1))
        try await fold()
        #expect(model.chat == "s3")
        try await unfold()
        #expect(model.chat == "s3")
        try await fold()
        model.chat = nil
        try await Task.sleep(for: .seconds(1))
        try await unfold()
        #expect(model.chat == nil)
        try await fold()
        #expect(model.chat == nil)
        model.open(session: "s11")
        try await Task.sleep(for: .seconds(1))
        #expect(model.chat == "s11")
    }

    @Test func aFoundMessageOpensAChatThatTheSearchHides() async throws {
        defer { window.isHidden = true }
        try await fold()
        func field(_ v: UIView) -> UISearchTextField? { v as? UISearchTextField ?? v.subviews.lazy.compactMap(field).first }
        let search = try #require(field(window))
        window.makeKey()
        search.becomeFirstResponder()
        search.insertText("testler")
        try await Task.sleep(for: .seconds(1))
        model.open(session: "s5", at: "m5")
        try await Task.sleep(for: .seconds(1))
        #expect(model.chat == "s5")
        model.chat = nil
        try await Task.sleep(for: .seconds(1))
        #expect(search.text == "testler")
    }
}
