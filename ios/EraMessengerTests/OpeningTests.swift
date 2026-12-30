import EraCore
import SwiftUI
import Testing
import UIKit
@testable import EraMessenger

/// A tapped notification, or "Mesaj" during a call, leads to the chat whatever lies over it.
@MainActor @Suite(.serialized) struct OpeningTests {
    @Observable final class Shown { var isOn = true }

    /// Opens the chat that is open already, and tells whether the page over it is still there.
    private func staysOpen<V: View>(_ m: AppModel, @ViewBuilder _ view: (Binding<Bool>) -> V) async throws -> Bool {
        let shown = Shown(), window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.rootViewController = UIHostingController(rootView: view(Binding { shown.isOn } set: { shown.isOn = $0 }).environment(m))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(1))
        #expect(shown.isOn)
        m.show("s")
        try await Task.sleep(for: .milliseconds(300))
        return shown.isOn
    }

    private func model() -> AppModel {
        var state = ChatState()
        state.add(ChatMessage(id: "m", sessionId: "s", author: .agent, text: "Tamam.", createdAt: .now))
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, demo: state)
        m.chat = "s"
        return m
    }

    @Test func theInfoOfTheSameChatCloses() async throws {
        let m = model()
        #expect(try await !staysOpen(m) { shown in NavigationStack { ThreadView(thread: m.store.thread("s"), isInfoShown: shown) } })
    }

    @Test func theSheetForANewCallCloses() async throws {
        #expect(try await !staysOpen(model()) { shown in Color.clear.modifier(NewCallSheet(isPresented: shown)) })
    }
}
