import AppIntents

/// A chat in Siri, Spotlight and the Shortcuts app.
struct ChatEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Chat")
    static let defaultQuery = ChatQuery()
    /// Of the session.
    let id: String
    let name: String
    let project: String
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: project.isEmpty ? nil : "\(project)", image: AppGroup.avatar(of: id).map { DisplayRepresentation.Image(url: $0) })
    }
}

struct ChatQuery: EntityStringQuery {
    @MainActor private func chats(_ isWanted: (ChatRow) -> Bool) -> [ChatEntity] {
        AppDelegate.model.store.rows.filter(isWanted).map { ChatEntity(id: $0.id, name: $0.name, project: $0.project) }
    }
    @MainActor func entities(for ids: [String]) async throws -> [ChatEntity] { chats { ids.contains($0.id) } }
    @MainActor func entities(matching text: String) async throws -> [ChatEntity] { chats { $0.name.matches(text) || $0.project.matches(text) } }
    @MainActor func suggestedEntities() async throws -> [ChatEntity] { chats { _ in true } }
}

struct CallChat: AppIntent {
    static let title: LocalizedStringResource = "Call a chat"
    static let openAppWhenRun = true
    static var parameterSummary: some ParameterSummary { Summary("Call \(\.$chat)") }
    @Parameter(title: "Chat", requestValueDialog: "Which chat do you want to call?") var chat: ChatEntity

    @MainActor func perform() async throws -> some IntentResult {
        AppDelegate.model.call(chat.id)
        return .result()
    }
}

/// Claude acts on what it is told, so the phone must be unlocked.
struct SendChatMessage: AppIntent {
    static let title: LocalizedStringResource = "Send a message"
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresAuthentication
    static var parameterSummary: some ParameterSummary { Summary("Send \(\.$text) to \(\.$chat)") }
    @Parameter(title: "Chat", requestValueDialog: "To which chat?") var chat: ChatEntity
    @Parameter(title: "Message", requestValueDialog: "What do you want to say?") var text: String

    @MainActor func perform() async throws -> some IntentResult {
        guard await AppDelegate.model.answerNotification(text, in: chat.id) else { throw NotSent() }
        return .result()
    }

    struct NotSent: Error, CustomLocalizedStringResourceConvertible {
        var localizedStringResource: LocalizedStringResource { "Message not sent" }
    }
}

struct MessengeraShortcuts: AppShortcutsProvider {
    static let shortcutTileColor = ShortcutTileColor.blue
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CallChat(), phrases: ["Call \(\.$chat) with \(.applicationName)", "Call with \(.applicationName)", "Call a \(.applicationName) chat"],
                    shortTitle: "Call a chat", systemImageName: "phone.fill")
        AppShortcut(intent: SendChatMessage(), phrases: ["Send a message to \(\.$chat) with \(.applicationName)", "Send a message with \(.applicationName)"],
                    shortTitle: "Send a message", systemImageName: "message.fill")
    }
}
