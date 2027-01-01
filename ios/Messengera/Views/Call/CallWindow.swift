import EraCore
import SwiftUI

/// Shows the call in a window of its own. A cover on the main screen could not open while a sheet, an alert or an image is up there.
struct CallWindow: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var presenter = Presenter()

    func body(content: Content) -> some View {
        content
            .background { SceneReader { presenter.scene = $0 } }
            // Without a call there is nothing to show, and nobody could leave an empty screen.
            .onChange(of: model.isCallShown && model.callStage != nil, initial: true) { _, shown in presenter.model = shown ? model : nil }
    }

    @MainActor
    final class Presenter {
        /// The one of the app's main screen. It can come after the call.
        weak var scene: UIWindowScene? { didSet { if scene !== oldValue { update() } } }
        /// Nil: no call is shown.
        var model: AppModel? { didSet { update() } }
        private var window: UIWindow?

        private func update() {
            if window != nil, model == nil || scene == nil || window?.windowScene !== scene { hide() }
            if let model, let scene, window == nil { show(model, in: scene) }
        }

        private func show(_ model: AppModel, in scene: UIWindowScene) {
            scene.windows.forEach { $0.endEditing(true) }
            let w = UIWindow(windowScene: scene)
            // Below alerts of the system, above everything of the app.
            w.windowLevel = .normal + 1
            w.overrideUserInterfaceStyle = .dark
            w.accessibilityViewIsModal = true
            w.rootViewController = UIHostingController(
                rootView: CallView().environment(model).environment(\.locale, Language.formats))
            w.alpha = 0
            w.makeKeyAndVisible()
            window = w
            UIView.animate(withDuration: 0.25) { w.alpha = 1 }
        }

        private func hide() {
            guard let w = window else { return }
            window = nil
            UIApplication.shared.isIdleTimerDisabled = false
            w.isUserInteractionEnabled = false
            // The call is gone already; without its last picture the screen would turn black before it fades.
            w.snapshotView(afterScreenUpdates: false).map(w.addSubview)
            UIView.animate(withDuration: 0.25) { w.alpha = 0 } completion: { _ in
                w.isHidden = true
                w.rootViewController = nil
            }
        }
    }
}

/// Tells in which scene a view stands.
private struct SceneReader: UIViewRepresentable {
    let found: (UIWindowScene?) -> Void

    func makeUIView(context: Context) -> Probe { Probe(found: found) }
    func updateUIView(_ view: Probe, context: Context) {}

    final class Probe: UIView {
        private let found: (UIWindowScene?) -> Void
        init(found: @escaping (UIWindowScene?) -> Void) {
            self.found = found
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let scene = window?.windowScene { found(scene) }
        }
    }
}
