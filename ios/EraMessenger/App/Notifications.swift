import EraCore
import UserNotifications

extension AlertCategory: CaseIterable {
    static let allCases: [AlertCategory] = [.message, .question, .yes, .allow, .decide, .missedCall]

    static var all: Set<UNNotificationCategory> {
        Set(allCases.map { UNNotificationCategory(identifier: $0.rawValue, actions: $0.actions, intentIdentifiers: ["INSendMessageIntent"]) })
    }

    var takesYesNo: Bool { self == .yes || self == .allow }

    private var actions: [UNNotificationAction] {
        switch self {
        case .message: [Self.words("Yanıtla", "arrowshape.turn.up.left"), Self.call("Sesli arama"), Self.button(AlertAction.read, "Okundu", "envelope.open", [])]
        case .question: [Self.words("Cevapla", "arrowshape.turn.up.left"), Self.call("Sesli arama")]
        case .yes: [Self.call("Sesli arama"), Self.button(AlertAction.yes, "Evet", "checkmark"), Self.button(AlertAction.no, "Hayır", "xmark")]
        case .allow: [Self.call("Sesli arama"), Self.button(AlertAction.yes, "İzin ver", "checkmark"), Self.button(AlertAction.no, "Hayır", "xmark")]
        case .decide: [Self.call("Sesli arama")]
        case .missedCall: [Self.call("Geri ara"), Self.words("Mesaj yaz", "message")]
        }
    }

    private static func call(_ title: String) -> UNNotificationAction { button(AlertAction.call, title, "phone", .foreground) }
    private static func button(_ id: String, _ title: String, _ symbol: String, _ options: UNNotificationActionOptions = .authenticationRequired) -> UNNotificationAction {
        UNNotificationAction(identifier: id, title: title, options: options, icon: UNNotificationActionIcon(systemImageName: symbol))
    }
    private static func words(_ title: String, _ symbol: String) -> UNNotificationAction {
        UNTextInputNotificationAction(identifier: AlertAction.reply, title: title, options: .authenticationRequired, icon: UNNotificationActionIcon(systemImageName: symbol),
                                      textInputButtonTitle: "Gönder", textInputPlaceholder: "Mesaj")
    }
}

/// UIKit wants its completion handlers called on the main thread. The async variants of these methods call them on a background one.
extension AppDelegate: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent n: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        let content = n.request.content, session = content.userInfo["sessionId"] as? String, isQuiet = content.interruptionLevel == .passive
        nonisolated(unsafe) let done = done
        onMain { [self] in done(model.presentation(of: session, isQuiet: isQuiet)) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive r: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        // The extension adds the id; without it (it ran out of time) the push itself still holds the encrypted text.
        let info = r.notification.request.content.userInfo, alert = PushPayload.alert(info, pairing: Pairing.load())
        let action = r.actionIdentifier, text = (r as? UNTextInputNotificationResponse)?.userText, at = r.notification.date
        nonisolated(unsafe) let done = done
        guard let session = info["sessionId"] as? String ?? alert?.sessionId else { return onMain { done() } }
        onMain { [self] in
            Task {
                switch action {
                case AlertAction.call: await model.callBack(session, about: alert?.requestId)
                case AlertAction.read: model.markRead(session, upTo: at)
                case AlertAction.reply:
                    if let text, !(await model.answerNotification(text, in: session, about: alert?.requestId)) { model.notify("Mesaj gönderilemedi", in: session) }
                case AlertAction.yes, AlertAction.no:
                    if let alert, let problem = await model.answerNotification(action == AlertAction.yes, to: alert) { model.notify(problem, in: session, name: alert.title) }
                case UNNotificationDefaultActionIdentifier: model.show(session)
                default: break
                }
                done()
            }
        }
    }
}

enum DeliveredAlerts {
    /// Those that `isOver` names, by the chat and the question they are about.
    static func remove(_ isOver: @escaping @Sendable (_ session: String?, _ request: String?) -> Bool) {
        UNUserNotificationCenter.current().getDeliveredNotifications { all in
            let ids = all.map(\.request).filter { isOver($0.content.userInfo["sessionId"] as? String, $0.content.userInfo["requestId"] as? String) }.map(\.identifier)
            if !ids.isEmpty { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids) }
        }
    }
}
