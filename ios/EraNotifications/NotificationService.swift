import UserNotifications

/// Replaces the neutral "Yeni mesaj" with what the Mac wrote, on the device.
final class NotificationService: UNNotificationServiceExtension {
    private var finish: ((UNNotificationContent) -> Void)?
    private var ready: UNNotificationContent?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler done: @escaping (UNNotificationContent) -> Void) {
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else { return done(request.content) }
        finish = done
        ready = content
        content.title = "Messengera"
        content.body = "Yeni mesaj"
        guard let alert = PushPayload.alert(content.userInfo, pairing: Pairing.load()) else { return deliver() }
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
