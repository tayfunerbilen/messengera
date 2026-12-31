import UIKit

/// Few and always the same. Never while a call listens: the microphone would hear it.
enum Haptic {
    case light, medium, rigid, success, warning, error

    /// Kept, because making one takes a moment.
    @MainActor private static let impacts: [Haptic: UIImpactFeedbackGenerator] = [.light: .init(style: .light), .medium: .init(style: .medium), .rigid: .init(style: .rigid)]

    /// For one that comes in a moment.
    @MainActor func prepare() { Self.impacts[self]?.prepare() }

    @MainActor func play() {
        switch self {
        case .light, .medium, .rigid: Self.impacts[self]?.impactOccurred()
        case .success: UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .warning: UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .error: UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }
}
