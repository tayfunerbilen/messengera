import EraCore
import Foundation
import Observation

/// New chats that are begun on this phone.
@MainActor @Observable
final class SessionStarts {
    enum Progress: Equatable {
        case sending, opening, waitsForMac
        case failed(String)
        var isRunning: Bool { if case .failed = self { false } else { true } }
    }
    typealias File = (id: String, data: Data)

    /// Nil while no Mac has told: an older one cannot start sessions.
    private(set) var settings: StartSettings? { didSet { defaults.set(settings?.isAutomatic, forKey: Self.settingsKey) } }
    private(set) var options: StartOptions?
    /// The first message of a chat that is on its way, or did not get through.
    private(set) var message: ChatMessage?
    private(set) var progress: Progress?
    /// The chat that has just been started and waits to be opened.
    var started: String?
    /// The chosen folder. Nil is a new project, and that is how every new chat begins.
    var project: String?
    var projectName = ""
    /// Kept for the next time.
    var app: String? { didSet { defaults.set(app, forKey: Self.appKey) } }

    /// Kept for the next time, and always on the screen before a chat begins. The user wants it to begin without questions unless chosen otherwise.
    var permissions: PermissionMode { didSet { defaults.set(permissions.rawValue, forKey: Self.permissionsKey) } }
    /// The Claude app has its own way for the chats that begin in it.
    var canChoosePermissions: Bool { currentApp?.needsMac != true }

    /// What was chosen for this chat alone. The strongest model comes first again each time, and with a new one that is the new one.
    var tuning = Tuning()
    var models: ModelOptions? { options?.models }
    /// How the chat will begin.
    var chosenTuning: Tuning? {
        guard let models else { return nil }
        let model = tuning.model ?? Tuning.best, levels = models.choice(model)?.efforts ?? []
        // One that was not chosen stays with Claude Code, which knows what the user has set there.
        return Tuning(model: model, effort: tuning.effort.flatMap { levels.contains($0) ? $0 : nil }, ultracode: models.hasUltracode && !levels.isEmpty ? tuning.ultracode ?? false : nil)
    }

    /// The effort with which it will begin, also when none was chosen. Nil: only Claude Code knows.
    var shownEffort: String? {
        guard let t = chosenTuning, let models, let choice = models.choice(t.model ?? Tuning.best), !choice.efforts.isEmpty else { return nil }
        return t.effort ?? (choice.model == models.best ? models.effort : nil)
    }

    /// The message as it was written, for another try.
    @ObservationIgnored private var original: (message: ChatMessage, files: [File])?
    @ObservationIgnored private var request: StartRequest?
    /// The Mac has never said a word about the request.
    @ObservationIgnored private var isUnheard = false
    @ObservationIgnored private var patience: Task<Void, Never>?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let send: (Message, TimeInterval) -> Void
    /// Brings the files to the relay and returns the message with their new names.
    @ObservationIgnored private let upload: (ChatMessage, [File]) async throws -> ChatMessage
    private static let settingsKey = "starts.automatic", appKey = "starts.app", permissionsKey = "starts.permissions.chosen"
    /// Older than this it would surprise: the user has long done something else.
    private static let life: TimeInterval = 60

    var isPossible: Bool { settings != nil }

    init(defaults: UserDefaults, upload: @escaping (ChatMessage, [File]) async throws -> ChatMessage = { m, _ in m }, send: @escaping (Message, TimeInterval) -> Void) {
        self.defaults = defaults
        self.upload = upload
        self.send = send
        permissions = defaults.string(forKey: Self.permissionsKey).flatMap(PermissionMode.init) ?? .bypass
        settings = (defaults.object(forKey: Self.settingsKey) as? Bool).map(StartSettings.init)
        app = defaults.string(forKey: Self.appKey)
    }

    // MARK: What there is

    func ask() { send(.startQuery, Self.life) }

    /// Nil: a new project.
    var chosenProject: StartProject? { options.flatMap { o in o.projects.first { $0.id == project } ?? (o.newPlace == nil ? o.projects.first : nil) } }
    /// Nil when there is nothing to choose.
    var chosenApp: ClaudeApp? { options.flatMap { o in o.apps.count < 2 ? nil : o.apps.first { $0.id == app } ?? o.apps.first } }
    private var currentApp: ClaudeApp? { chosenApp ?? options?.apps.first }

    /// The projects in which the chosen account has worked, the last one first, and all others.
    var projects: (used: [StartProject], others: [StartProject]) {
        let all = options?.projects ?? [], byId = Dictionary(all.map { ($0.id, $0) }) { a, _ in a }
        let used = (currentApp?.projects ?? []).compactMap { byId[$0] }, known = Set(used.map(\.id))
        return (used, all.filter { !known.contains($0.id) })
    }

    func setAutomatic(_ on: Bool) {
        settings = StartSettings(isAutomatic: on)
        send(.startSettings(StartSettings(isAutomatic: on)), 86_400)
    }

    // MARK: Starting

    /// `files` belong to the attachments of the message. Its id becomes the one of the session.
    func start(_ m: ChatMessage, files: [File] = []) {
        guard progress?.isRunning != true, options != nil else { return }
        original = (m, files)
        // On another try the pictures on the screen stay what they are.
        if message == nil { message = m }
        request = nil
        progress = .sending
        Task {
            guard let ready = try? await upload(m, files) else { return end(.failed(String(localized: "Message not sent. Check your connection."))) }
            guard original?.message.id == m.id else { return }
            message = ready
            ask(for: StartRequest(id: m.id, projectId: chosenProject?.id, projectName: name, appId: currentApp?.id, text: ready.text,
                                  attachments: ready.attachments.isEmpty ? nil : ready.attachments, voice: ready.voice,
                                  permissions: canChoosePermissions ? permissions : nil, tuning: chosenTuning))
        }
    }

    private var name: String? { chosenProject != nil || projectName.trimmed.isEmpty ? nil : projectName.trimmed }

    private func ask(for r: StartRequest) {
        request = r
        if let app = chosenApp { self.app = app.id }
        send(.start(r), Self.life)
        isUnheard = true
        progress = .opening
        wait(25)
    }

    /// After a failure, with what is chosen now.
    func tryAgain() {
        guard progress?.isRunning == false, let original else { return }
        // The Mac may have got the last one after all: with the same id it cannot become two chats.
        if let r = request, isUnheard, (r.projectId, r.projectName, r.appId) == (chosenProject?.id, name, currentApp?.id), r.permissions == (canChoosePermissions ? permissions : nil), r.tuning == chosenTuning { return ask(for: r) }
        // Refused for good, and its files may be gone from the relay.
        var m = original.message, names: [String: String] = [:]
        m.id = UUID().uuidString.lowercased()
        m.sessionId = m.id
        for f in original.files { names[f.id] = UUID().uuidString.lowercased() }
        for i in m.attachments.indices {
            m.attachments[i].id = names[m.attachments[i].id] ?? m.attachments[i].id
            m.attachments[i].poster = m.attachments[i].poster.map { names[$0] ?? $0 }
        }
        progress = nil
        start(m, files: original.files.map { (names[$0.id] ?? $0.id, $0.data) })
    }

    /// Returns the message that did not get through, so that it can be changed.
    func takeBack() -> ChatMessage? {
        guard progress?.isRunning == false else { return nil }
        defer { (original, message, request, progress, isUnheard) = (nil, nil, nil, nil, false) }
        return original?.message
    }

    /// The connection was gone meanwhile, and what the Mac said with it.
    func connected() {
        if let request, progress?.isRunning == true { send(.start(request), Self.life) }
    }

    func receive(_ s: Snapshot) {
        settings = s.starts
    }

    func receive(_ m: Message) {
        switch m {
        case .startOptions(let o): options = o
        case .startSettings(let s): settings = s
        case .startState(let s) where s.id == request?.id: follow(s)
        default: break
        }
    }

    private func follow(_ s: StartState) {
        isUnheard = false
        switch s.phase {
        case .opening:
            progress = .opening
            wait(150)
        case .waitsForMac:
            progress = .waitsForMac
            wait(180)
        case .started:
            end(nil)
            (original, message, project, projectName, tuning) = (nil, nil, nil, "", Tuning())
            started = s.id
        case .failed: end(.failed(Self.words(s.failure)))
        }
    }

    private func end(_ p: Progress?) {
        patience?.cancel()
        progress = p
        if !isUnheard { request = nil }
    }

    private func wait(_ seconds: Double) {
        patience?.cancel()
        patience = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(seconds))) != nil, let self else { return }
            end(.failed(isUnheard ? String(localized: "No answer from your Mac") : Self.words(.notOpened)))
        }
    }

    static func words(_ f: StartState.Failure?) -> String {
        switch f {
        case .folder: String(localized: "This folder no longer exists")
        case .folderAccess: String(localized: "Your Mac blocked access to this folder. Allow it in System Settings on your Mac.")
        case .appClosed: String(localized: "The Claude you picked was closed on your Mac")
        case .appAccess: String(localized: "Your Mac blocked access to this account. Allow it in System Settings on your Mac.")
        case .newFolder: String(localized: "Your Mac couldn't create a folder for the new project")
        case .noClaude: String(localized: "Claude Code wasn't found on your Mac")
        case .noPlugin: String(localized: "Claude on your Mac doesn't have the callme plugin")
        case .notOpened: String(localized: "Claude didn't open the chat. Make sure Claude is open on your Mac.")
        case .other, nil: String(localized: "Couldn't start the chat")
        }
    }

    func reset() {
        patience?.cancel()
        (settings, options, progress, started, project, app, request, isUnheard) = (nil, nil, nil, nil, nil, nil, nil, false)
        (original, message, projectName, tuning) = (nil, nil, "", Tuning())
    }

    #if DEBUG
    func demo(_ screen: String) {
        settings = StartSettings(isAutomatic: false)
        guard screen != "new-chat-loading" else { return }
        let names = [tx("acme-website", tr: "demir-tasarim-web"), tx("billing-api", tr: "fatura-api"), tx("weather-app", tr: "kargo-bot"), tx("form-helper", tr: "basvuru-otomasyonu"), tx("report-tool", tr: "rapor-araci"), tx("backups", tr: "yedek")]
        let personal = ClaudeApp(id: "a", name: tx("alex@example.com", tr: "ayse@ornek.com"), chats: [], projects: [tx("weather-app", tr: "kargo-bot"), tx("form-helper", tr: "basvuru-otomasyonu")])
        let work = ClaudeApp(id: "b", name: tx("work@example.com", tr: "ayse@demirtasarim.example"), chats: [], projects: [tx("acme-website", tr: "demir-tasarim-web"), tx("billing-api", tr: "fatura-api"), tx("report-tool", tr: "rapor-araci"), tx("backups", tr: "yedek")], needsMac: true)
        options = StartOptions(projects: names.map { StartProject(id: $0, name: $0, place: tx("~/Projects", tr: "~/Projeler")) }, apps: screen == "new-chat-one" ? [work] : [personal, work], newPlace: "~/Documents", models: Demo.models)
        app = "b"
        if screen == "new-chat-project" { (project, app, permissions, tuning) = (tx("weather-app", tr: "kargo-bot"), "a", .bypass, Tuning(effort: "high", ultracode: true)) }
        if screen == "new-chat-typed" { (project, app, tuning) = (tx("weather-app", tr: "kargo-bot"), "a", Tuning(effort: "high")) }
        guard ["new-chat-opening", "new-chat-mac", "new-chat-failed"].contains(screen) else { return }
        message = ChatMessage(sessionId: "demo", author: .user, text: tx("Build a simple site where customers can book appointments. The sketch is in the photo.", tr: "Müşterilerin randevu alabildiği basit bir site yap. Taslağı fotoğrafta."),
                              attachments: [Attachment(id: "00000000-0000-4000-8000-000000000001", number: 1, name: tx("sketch.png", tr: "taslak.png"), mime: "image/png", size: 240_000, width: 1200, height: 900)], delivery: .sending)
        original = (message!, [])
        progress = screen == "new-chat-mac" ? .waitsForMac : screen == "new-chat-failed" ? .failed(Self.words(.notOpened)) : .opening
    }
    #endif
}
