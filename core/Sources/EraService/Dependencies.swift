import EraCore
import EraVoice
import Foundation
import IOKit.ps
import IOKit.pwr_mgt

/// The service's end of the relay. Tests replace it.
public protocol PhoneLink: Sendable {
    var events: AsyncStream<RelayEvent> { get }
    func start() async
    func stop() async
    func send(_ message: Message, ttl: TimeInterval) async throws
    func upload(_ data: Data) async throws -> String
    func download(_ id: String) async throws -> Data
    func deleteBlob(_ id: String) async throws
}
extension RelayClient: PhoneLink {
    public func send(_ message: Message, ttl: TimeInterval) async throws { try await send(message, ttl: ttl, id: UUID().uuidString.lowercased()) }
}

public struct RiskInput: Sendable {
    public var kind: RequestKind
    public var toolName: String?
    public var toolInput: JSONValue?
    public var detail: String?
    public var prompt: String
    public var summary: String
    public var requested: Risk?
}

/// Everything the service gets from outside, so tests can replace it.
public struct Dependencies: Sendable {
    public var now: @Sendable () -> Millis = { .now }
    /// The last argument: where to look when the user asks something during the call.
    public var makeConversation: @Sendable (EraRequest, [ChatMessage], VoiceConfig, LookPlace?) async -> any Conversation
    public var assessRisk: @Sendable (RiskInput) -> Risk
    public var needsAnswer: @Sendable (String) -> Bool
    public var sessionName: @Sendable (String, EraConfig) async -> String? = { id, c in
        await ClaudeSessions.name(of: id, claude: Tools.claude(configured: c.claudePath))
    }
    /// The last argument writes to the service's log.
    public var makeLink: @Sendable (RelayConfig, URL, @escaping @Sendable (String) -> Void) throws -> any PhoneLink = {
        try RelayClient(config: $0, role: .mac, stateURL: $1, log: $2)
    }
    public var makePusher: @Sendable (EraConfig, EraSecrets) throws -> (any PushSender)? = { c, s in
        guard let pem = s.apnsKey, let key = c.apnsKeyId, let team = c.apnsTeamId else { return nil }
        return try APNsClient(pem: pem, keyId: key, teamId: team)
    }
    public var createRoom: @Sendable (String, String) async throws -> RelayClient.NewRoom = { try await RelayClient.createRoom(relay: $0, secret: $1) }
    public var newCode: @Sendable (RelayConfig) async throws -> String = {
        try await RelayClient.newCode(relay: $0.relay, room: $0.room, macToken: $0.token)
    }
    public var deleteRoom: @Sendable (RelayConfig) async throws -> Void = { try await RelayClient.deleteRoom($0) }
    public var keepAwake: @Sendable (Bool) -> Void = { KeepAwake.shared.set($0) }
    /// Not on battery.
    public var isOnMains: @Sendable () -> Bool = { IOPSGetProvidingPowerSourceType(nil)?.takeUnretainedValue() as String? == kIOPMACPowerKey }
    public var process: @Sendable (Int32) -> ProcessMark? = { ProcessMark(id: $0) }
    public var starter: any SessionStarter = ClaudeDesktop()
    /// macOS asks the user at the Mac for a permission.
    public var permissionWindow: @Sendable () async -> Bool = { await PermissionWindow.shared.isOpen() }
    /// Writes down a voice message: file, session name, the chat before it.
    public var readVoice: @Sendable (URL, String, [ChatMessage], VoiceConfig) async -> String? = { await VoiceReader(config: $3).read($0, session: $1, context: $2) }
    /// A new account of a session: the last one, what happened since.
    public var writeBrief: @Sendable (String, String, VoiceConfig) async -> String? = { await BriefWriter(claudePath: $2.claudePath, model: $2.quickModel).write(old: $0, new: $1) }
    /// Where Claude Code keeps the records of its sessions.
    var projects = Story.projects
    /// Nil: the phone reads everything itself.
    public var makeSpeaker: @Sendable (EraHome, EraLog) -> (any SpeechMaker)? = { _, _ in nil }
    /// Loads what listening needs, when the phone rings or a call begins. It rests by itself some minutes after the last call.
    public var warmUp: @Sendable (VoiceConfig) -> Void = { _ in }
    public var coolDown: @Sendable () async -> Void = {}
    /// The first words of a call about a request, so that their sound can be made while the phone rings.
    public var opening: @Sendable (EraRequest) -> String? = { _ in nil }
    public var uploadRetry: TimeInterval = 2
    /// Shows live in a call what a session builds. Nil: this Mac cannot.
    public var liveStage: (any LiveStage)?
    /// Nil: nobody knows, for example because Xcode is not there.
    public var simulators: @Sendable () async -> [Simulator]? = { await Simulator.all() }
    /// Moves one of them for a session, in a process of its own.
    var moveSimulator: @Sendable (String) -> any SimulatorLine = { LiveHelper().move($0) }
    /// Runs `xcrun` with these words, for so many seconds at most.
    var xcrun: @Sendable ([String], TimeInterval) async -> Tools.Output = { await Tools.run("/usr/bin/xcrun", $0, timeout: $1) }
    /// Whether something answers for a page that this Mac serves itself. Nil: there is no browser that could show it.
    public var page: @Sendable (URL) async -> Bool? = { url in BrowserChrome.program == nil ? nil : await BrowserAddress.answers(url) }
    /// A Mac app that a session names: its path, its bundle id or its name.
    public var macApp: @Sendable (String) async -> MacApp.Found = { await MacApp.find($0) }
    /// What the owner of this Mac is called.
    public var ownName: String?
    /// Tests switch this off and call `tick()`.
    public var runsTimer = true

    public init(makeConversation: @escaping @Sendable (EraRequest, [ChatMessage], VoiceConfig, LookPlace?) async -> any Conversation,
                assessRisk: @escaping @Sendable (RiskInput) -> Risk, needsAnswer: @escaping @Sendable (String) -> Bool) {
        self.makeConversation = makeConversation; self.assessRisk = assessRisk; self.needsAnswer = needsAnswer
    }
}

/// Stops the Mac from falling asleep by itself while a chat has to be reachable. Closing the lid still works.
public final class KeepAwake: @unchecked Sendable {
    public static let shared = KeepAwake()
    private let lock = NSLock()
    private var id = IOPMAssertionID(0)

    public var isOn: Bool { lock.lock(); defer { lock.unlock() }; return id != 0 }

    public func set(_ on: Bool) {
        lock.lock(); defer { lock.unlock() }
        if on, id == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                        tx("Messengera: a chat can be reached from the phone", tr: "Messengera: sohbet telefondan ulaşılabilir") as CFString, &id)
        } else if !on, id != 0 {
            IOPMAssertionRelease(id)
            id = 0
        }
    }
}
