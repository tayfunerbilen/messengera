import EraCore
import Intents
import UserNotifications

/// The buttons below a notification.
enum AlertAction {
    static let reply = "answer", call = "call", read = "read", yes = "yes", no = "no"
}

/// Decides which buttons a notification has. `AppDelegate` registers them.
enum AlertCategory: String {
    case message, question
    case yes = "yesno", allow = "yesno.allow"
    /// It takes the app to decide: high risk, or not everything about it fits.
    case decide
    case missedCall = "call.missed"

    init(_ alert: AlertContent) {
        self = switch alert.kind {
        case .question: .question
        case .yesno where alert.isComplete == true && alert.requestId != nil && alert.actionHash != nil: ["Allow", "İzin ver"].contains(alert.yesTitle) ? .allow : .yes
        case .yesno, .decide: .decide
        case .missedCall: .missedCall
        case .message, nil: .message
        }
    }
}

extension UNMutableNotificationContent {
    func show(_ alert: AlertContent) {
        title = alert.title
        body = AgentText.plain(alert.body).replacing(/\n\s*\n/, with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        // The Mac may still write in the language that the phone had before.
        let missed = String(localized: "Missed voice call", table: "Shared", bundle: Language.current.texts)
        if alert.kind == .missedCall, ![missed, "Missed voice call", "Cevapsız sesli arama"].contains(where: body.hasPrefix) { body = body.isEmpty ? missed : "\(missed)\n\(body)" }
        threadIdentifier = alert.sessionId
        categoryIdentifier = AlertCategory(alert).rawValue
        userInfo["sessionId"] = alert.sessionId
        userInfo["requestId"] = alert.requestId
    }

    /// Looks like a message from a person: the picture of the chat in front, the icon of the app small on it.
    func fromChat(_ session: String) -> UNNotificationContent {
        let picture = AppGroup.avatar(of: session).flatMap { try? Data(contentsOf: $0) } ?? AvatarPicture.draw(session, name: title).pngData()
        let chat = INPerson(personHandle: INPersonHandle(value: session, type: .unknown), nameComponents: nil, displayName: title,
                            image: picture.map(INImage.init(imageData:)), contactIdentifier: nil, customIdentifier: session)
        let intent = INSendMessageIntent(recipients: nil, outgoingMessageType: .outgoingMessageText, content: body, speakableGroupName: nil,
                                         conversationIdentifier: session, serviceName: nil, sender: chat, attachments: nil)
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        interaction.groupIdentifier = session
        interaction.donate(completion: nil)
        return (try? updating(from: intent)) ?? self
    }
}
