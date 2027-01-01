import EraCore
import PushKit
import UIKit

/// Receives VoIP pushes. Created at launch, because a push may be the reason for the launch.
@MainActor
final class PushRegistration: NSObject {
    private let registry = PKPushRegistry(queue: .main)
    private let onToken: (String?) -> Void
    private let onPush: ([AnyHashable: Any], _ mustReport: Bool) -> Void

    init(isEnabled: Bool, onToken: @escaping (String?) -> Void, onPush: @escaping ([AnyHashable: Any], Bool) -> Void) {
        self.onToken = onToken
        self.onPush = onPush
        super.init()
        registry.delegate = self
        if isEnabled { setEnabled(true) }
    }

    /// Without a pairing no ring can be opened, and iOS would still turn every push into a call.
    func setEnabled(_ on: Bool) { registry.desiredPushTypes = on ? [.voIP] : [] }

    var token: String? { registry.pushToken(for: .voIP)?.hex }
}

extension PushRegistration: @preconcurrency PKPushRegistryDelegate {
    func pushRegistry(_ registry: PKPushRegistry, didUpdate credentials: PKPushCredentials, for type: PKPushType) { onToken(credentials.token.hex) }
    func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) { onToken(nil) }

    func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload, for type: PKPushType, completion: @escaping () -> Void) {
        onPush(payload.dictionaryPayload, true)
        completion()
    }

    @available(iOS 26.4, *)
    func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingVoIPPushWith payload: PKPushPayload, metadata: PKVoIPPushMetadata, withCompletionHandler completion: @escaping () -> Void) {
        onPush(payload.dictionaryPayload, metadata.mustReport)
        completion()
    }
}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
