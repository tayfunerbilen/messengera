import EraCore
import Foundation
import Observation

/// New chats that are begun on this phone.
@MainActor @Observable
final class SessionStarts {
    enum Progress: Equatable {
        case opening, waitsForMac
        case failed(String)
        var isRunning: Bool { if case .failed = self { false } else { true } }
    }

    /// Nil while no Mac has told: an older one cannot start sessions.
    private(set) var settings: StartSettings? { didSet { defaults.set(settings?.isAutomatic, forKey: Self.settingsKey) } }
    private(set) var options: StartOptions?
    private(set) var progress: Progress?
    /// The chat that has just been started and waits to be opened.
    var started: String?
    /// What the user chose, kept for the next time.
    var project: String? { didSet { defaults.set(project, forKey: Self.projectKey) } }
    var app: String? { didSet { defaults.set(app, forKey: Self.appKey) } }

    @ObservationIgnored private var request: StartRequest?
    /// The Mac has never said a word about the request.
    @ObservationIgnored private var isUnheard = false
    @ObservationIgnored private var patience: Task<Void, Never>?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let send: (Message, TimeInterval) -> Void
    private static let settingsKey = "starts.automatic", projectKey = "starts.project", appKey = "starts.app"
    /// Older than this it would surprise: the user has long done something else.
    private static let life: TimeInterval = 60

    var isPossible: Bool { settings != nil }

    init(defaults: UserDefaults, send: @escaping (Message, TimeInterval) -> Void) {
        self.defaults = defaults
        self.send = send
        settings = (defaults.object(forKey: Self.settingsKey) as? Bool).map(StartSettings.init)
        project = defaults.string(forKey: Self.projectKey)
        app = defaults.string(forKey: Self.appKey)
    }

    // MARK: What there is

    func ask() { send(.startQuery, Self.life) }

    var chosenProject: StartProject? { options.flatMap { o in o.projects.first { $0.id == project } ?? o.projects.first } }
    /// Nil when there is nothing to choose.
    var chosenApp: ClaudeApp? { options.flatMap { o in o.apps.count < 2 ? nil : o.apps.first { $0.id == app } ?? o.apps.first } }

    func setAutomatic(_ on: Bool) {
        settings = StartSettings(isAutomatic: on)
        send(.startSettings(StartSettings(isAutomatic: on)), 86_400)
    }

    // MARK: Starting

    func start(_ text: String) {
        guard progress?.isRunning != true, let project = chosenProject else { return }
        let new = StartRequest(projectId: project.id, appId: chosenApp?.id ?? options?.apps.first?.id, text: text.trimmed)
        // The Mac may have got the last one after all: with the same id it cannot become two chats.
        if let r = request, isUnheard, (r.projectId, r.appId, r.text) == (new.projectId, new.appId, new.text) { send(.start(r), Self.life) } else {
            request = new
            send(.start(new), Self.life)
        }
        self.project = project.id
        if let app = chosenApp { self.app = app.id }
        isUnheard = true
        progress = .opening
        wait(25)
    }

    /// The connection was gone meanwhile, and what the Mac said with it.
    func connected() {
        if let request, progress?.isRunning == true { send(.start(request), Self.life) }
    }

    func forgetFailure() { if progress?.isRunning == false { progress = nil } }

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
        case .started: end(nil); started = s.id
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
            end(.failed(isUnheard ? "Mac'inden cevap gelmedi" : Self.words(.notOpened)))
        }
    }

    static func words(_ f: StartState.Failure?) -> String {
        switch f {
        case .folder: "Bu klasör artık yok"
        case .folderAccess: "Mac'in bu klasöre izin vermedi. Mac'inde Sistem Ayarları'ndan izin ver."
        case .appClosed: "Seçtiğin Claude Mac'inde kapanmış"
        case .appAccess: "Mac'in bu hesaba izin vermedi. Mac'inde Sistem Ayarları'ndan izin ver."
        case .noClaude: "Mac'inde Claude Code bulunamadı"
        case .noPlugin: "Mac'indeki Claude'da callme eklentisi yok"
        case .notOpened: "Claude sohbeti açmadı. Mac'inde açık olduğuna bak."
        case .other, nil: "Sohbet başlatılamadı"
        }
    }

    func reset() {
        patience?.cancel()
        (settings, options, progress, started, project, app, request, isUnheard) = (nil, nil, nil, nil, nil, nil, nil, false)
    }

    #if DEBUG
    func demo(_ screen: String) {
        settings = StartSettings(isAutomatic: false)
        guard screen != "new-chat-loading" else { return }
        let names = ["demir-tasarim-web", "fatura-api", "kargo-bot", "basvuru-otomasyonu", "rapor-araci", "yedek"]
        let personal = ClaudeApp(id: "a", name: "ayse@ornek.com", chats: ["Ana sayfa yenileme", "Kargo takip botu"]), work = ClaudeApp(id: "b", name: "ayse@demirtasarim.com", chats: [])
        options = StartOptions(projects: names.map { StartProject(id: $0, name: $0, place: "~/Projeler") }, apps: screen == "new-chat" ? [personal] : [personal, work])
        switch screen {
        case "new-chat-opening": progress = .opening
        case "new-chat-mac": progress = .waitsForMac
        case "new-chat-failed": progress = .failed(Self.words(.notOpened))
        default: break
        }
    }
    #endif
}
