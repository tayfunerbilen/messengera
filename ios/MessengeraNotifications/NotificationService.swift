import EraCore
import UserNotifications

/// Replaces the neutral "New message" with what the Mac wrote, on the device.
final class NotificationService: UNNotificationServiceExtension {
    private var finish: ((UNNotificationContent) -> Void)?
    private var ready: UNNotificationContent?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler done: @escaping (UNNotificationContent) -> Void) {
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else { return done(request.content) }
        Language.process = AppGroup.language ?? .ofApp
        finish = done
        ready = content
        content.title = "Messengera"
        content.body = String(localized: "New message", table: "Shared", bundle: Language.current.texts)
        let pairing = Pairing.load()
        if let glance = PushPayload.glance(content.userInfo, pairing: pairing) { AppGroup.keep(glance) }
        guard let alert = PushPayload.alert(content.userInfo, pairing: pairing) else { return deliver() }
        content.show(alert)
        AppGroup.unreadChats.insert(alert.sessionId)
        content.badge = AppGroup.unreadChats.count as NSNumber
        ready = content.fromChat(alert.sessionId)
        deliver()
    }

    override func serviceExtensionTimeWillExpire() { deliver() }

    private func deliver() {
        if let ready { finish?(ready) }
        finish = nil
    }
}
