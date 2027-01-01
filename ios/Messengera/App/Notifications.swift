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
        case .message: [Self.words(String(localized: "Reply"), "arrowshape.turn.up.left"), Self.call(String(localized: "Voice call")), Self.button(AlertAction.read, String(localized: "notification.read", defaultValue: "Mark as read"), "envelope.open", [])]
        case .question: [Self.words(String(localized: "Answer"), "arrowshape.turn.up.left"), Self.call(String(localized: "Voice call"))]
        case .yes: [Self.call(String(localized: "Voice call")), Self.button(AlertAction.yes, String(localized: "Yes"), "checkmark"), Self.button(AlertAction.no, String(localized: "No"), "xmark")]
        case .allow: [Self.call(String(localized: "Voice call")), Self.button(AlertAction.yes, String(localized: "Allow"), "checkmark"), Self.button(AlertAction.no, String(localized: "No"), "xmark")]
        case .decide: [Self.call(String(localized: "Voice call"))]
        case .missedCall: [Self.call(String(localized: "Call back")), Self.words(String(localized: "Write a message"), "message")]
        }
    }

    private static func call(_ title: String) -> UNNotificationAction { button(AlertAction.call, title, "phone", .foreground) }
    private static func button(_ id: String, _ title: String, _ symbol: String, _ options: UNNotificationActionOptions = .authenticationRequired) -> UNNotificationAction {
        UNNotificationAction(identifier: id, title: title, options: options, icon: UNNotificationActionIcon(systemImageName: symbol))
    }
    private static func words(_ title: String, _ symbol: String) -> UNNotificationAction {
        UNTextInputNotificationAction(identifier: AlertAction.reply, title: title, options: .authenticationRequired, icon: UNNotificationActionIcon(systemImageName: symbol),
                                      textInputButtonTitle: String(localized: "Send"), textInputPlaceholder: String(localized: "Message"))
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
                    if let text, !(await model.answerNotification(text, in: session, about: alert?.requestId)) { model.notify(String(localized: "Message not sent"), in: session) }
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
