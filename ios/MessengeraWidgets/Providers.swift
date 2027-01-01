import AppIntents
import EraCore
import WidgetKit

extension LimitChoice: AppEnum {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Limit"
    static let caseDisplayRepresentations: [LimitChoice: DisplayRepresentation] = [.session: "5 hours", .weekly: "Weekly"]
}

struct AccountChoice: AppEntity {
    struct Query: EntityQuery {
        func entities(for ids: [String]) async throws -> [AccountChoice] { ids.map(AccountChoice.init) }
        func defaultResult() async -> AccountChoice? { try? await suggestedEntities().first }
        func suggestedEntities() async throws -> [AccountChoice] { (AppGroup.glance?.accounts ?? []).map { AccountChoice(id: $0.id) } }
    }
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Claude account"
    static let defaultQuery = Query()
    /// Its address.
    let id: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: LocalizedStringResource(stringLiteral: id)) }
}

struct LimitIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Limit"
    /// Nil: the one that the Mac uses.
    @Parameter(title: "Claude account") var account: AccountChoice?
    @Parameter(title: "Limit", default: .session) var limit: LimitChoice
}

struct LimitProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> Entry { speak(); return .sample }
    func snapshot(for i: LimitIntent, in context: Context) async -> Entry {
        speak()
        return context.isPreview ? .sample : Entry(date: .now, glance: AppGroup.glance, account: i.account?.id, choice: i.limit)
    }
    func timeline(for i: LimitIntent, in context: Context) async -> Timeline<Entry> {
        speak()
        // The app and the notifications ask for a new one.
        return Timeline(entries: Entry.all(AppGroup.glance, account: i.account?.id, choice: i.limit), policy: .never)
    }
}

struct ChatsProvider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { speak(); return .sample }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { speak(); completion(context.isPreview ? .sample : Entry(date: .now, glance: AppGroup.glance)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) { speak(); completion(Timeline(entries: Entry.all(AppGroup.glance), policy: .never)) }
}

/// iOS does not tell the widgets which language was chosen for the app.
private func speak() { Language.process = AppGroup.language ?? .ofApp }
