import SwiftUI

/// The green strip above the app while the call goes on behind it. It ends below the status bar, which keeps the colours of the screen.
struct ReturnToCallBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let scene = CallScene(model, lastPictures: []), let call = scene.call, call.phase != .ringing, !model.isCallShown {
            Button { model.isCallShown = true } label: {
                HStack(spacing: Space.m) {
                    Image(systemName: "phone.fill").accessibilityHidden(true)
                    Text("Aramaya dön")
                    Spacer(minLength: Space.m)
                    CallStatus(scene: scene, showsTurn: false)
                }
                .font(.subheadline.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(.white)
                .padding(.horizontal, Space.xl)
                .frame(maxWidth: .infinity, minHeight: Hit.min)
                .background { Color.callGreen }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .background { screen.ignoresSafeArea() }
        }
    }

    /// Goes on behind the status bar.
    private var screen: Color {
        switch model.tab {
        case .chats: model.chat == nil ? Color(.systemBackground) : .canvas
        case .calls: Color(.systemBackground)
        case .settings: Color(.systemGroupedBackground)
        }
    }
}
