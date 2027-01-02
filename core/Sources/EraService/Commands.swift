import EraCore
import Foundation

/// Maps socket commands to the service. Section 6 of the protocol.
extension Service {
    static let maxPluginWait: Millis = 540_000
    static var hasEnded: String { tx("This chat has ended.", tr: "Bu sohbet kapandı.") }

    private struct SessionArgs: Decodable { var sessionId, cwd: String; var name: String?; var enabled, online, working: Bool?; var endReason: String?; var pid: Int32?; var account: String?; var isHere: Bool? }
    private struct WaitArgs: Decodable { var requestId: String; var timeoutMs: Millis? }
    private struct CancelArgs: Decodable { var requestId, sessionId, by: String?; var reason: RequestStatus? }
    private struct InboxArgs: Decodable { var sessionId: String; var timeoutMs: Millis?; var pid: Int32? }
    private struct UsageArgs: Decodable {
        struct Limit: Decodable { var kind: String; var percentUsed: Double; var resetsAt: String? }
        var sessionId: String; var account: String?; var limits: [Limit]; var isOld: Bool?
    }
    private struct TuningArgs: Decodable { var sessionId: String; var model, effort: String?; var ultracode: Bool?; var done, problem: String? }
    private struct ReloadArgs: Decodable { var sessionId: String }
    private struct TakeUpArgs: Decodable { var sessionId: String }
    private struct AckArgs: Decodable { var messageId: String; var delivered: Bool; var reason: String? }
    private struct FilesArgs: Decodable { var sessionId, cwd: String; var files: [HandedFile]; var text: String?; var isHere: Bool? }
    private struct ReplyArgs: Decodable { var sessionId, cwd, text: String; var isLast, isNote, isUrgent: Bool?; var messageId: String? }
    private struct LiveArgs: Decodable { var sessionId, cwd: String; var simulators: [String]?; var url, macApp: String?; var app: String?; var isSure: Bool? }
    struct CallArgs: Codable { var request: RequestInput; var waits: Bool; var graceMs: Millis? }
    struct LookArgs: Codable { var sessionId: String; var questions: [String] }
    struct MessageArgs: Codable { var sessionId, cwd, text: String; var files: [HandedFile] }

    func handle(_ c: SocketCommand) async throws -> SocketReply {
        let args = c.args ?? .object([:])
        switch c.cmd {
        case "ping": return SocketReply()
        case "status": return SocketReply(try JSONValue(encoding: status()))

        case "plugin.session":
            let a = try args.decode(SessionArgs.self)
            learnAccount(a.account, process: a.pid)
            return SocketReply(try JSONValue(encoding: await updateSession(id: a.sessionId, cwd: a.cwd, name: a.name, enabled: a.enabled, online: a.online ?? true, working: a.working ?? false,
                                                                                endReason: a.endReason, pid: a.pid, isHere: a.isHere ?? false)))
        case "plugin.starts": return SocketReply(try JSONValue(encoding: startSettings))
        case "plugin.activity":
            try updateActivity(args.decode(ActivityInput.self))
            return SocketReply()
        case "plugin.request":
            try requirePhone()
            let input = try args.decode(RequestInput.self), id = try await createRequest(input, fromPlugin: true)
            // It knows the id beforehand: it asks for it again, or takes it back.
            return input.requestId == nil ? requestReply(id) : SocketReply(.object(["requestId": .string(id)]))
        case "plugin.wait":
            let a = try args.decode(WaitArgs.self)
            return try await waitReply(a.requestId, min(a.timeoutMs ?? Self.maxPluginWait, Self.maxPluginWait))
        case "plugin.cancel":
            let a = try args.decode(CancelArgs.self)
            try cancel(requestId: a.requestId, sessionId: a.sessionId, reason: a.reason ?? .cancelled, byChat: a.by == "chat")
            return SocketReply()
        case "plugin.takeup":
            return SocketReply(try JSONValue(encoding: takeUp(args.decode(TakeUpArgs.self).sessionId)))
        case "plugin.inbox":
            let a = try args.decode(InboxArgs.self)
            // A reader that was on its way when the session ended. One that lives reports in first, and does so after this.
            guard !hasEnded(a.sessionId) else { throw EraFailure(Self.hasEnded) }
            let found = await readInbox(a.sessionId, timeoutMs: min(a.timeoutMs ?? 0, Self.maxPluginWait), pid: a.pid)
            return SocketReply(try JSONValue(encoding: found)) { sent in
                if !sent {
                    await self.returnTuning(found.tuning, of: a.sessionId)
                    await self.returnToInbox(found.messages.map(\.id), urgent: found.urgent ?? [])
                }
            }
        case "plugin.ack":
            let a = try args.decode(AckArgs.self)
            acknowledge(messageId: a.messageId, delivered: a.delivered)
            return SocketReply()

        case "plugin.tuning":
            let a = try args.decode(TuningArgs.self)
            learnTuning(Tuning(model: a.model, effort: a.effort, ultracode: a.ultracode), of: a.sessionId, done: a.done, problem: a.problem)
            return SocketReply()
        case "plugin.usage":
            let a = try args.decode(UsageArgs.self)
            learnUsage(a.limits.map { UsageLimit(id: $0.kind, percent: $0.percentUsed, resetsAt: $0.resetsAt.flatMap(UsageReader.date)) }, account: a.account, of: a.sessionId, isOld: a.isOld == true)
            return SocketReply()
        case "plugin.reload":
            // Only a session that this service runs. The others belong to the Claude app or a terminal.
            let id = try args.decode(ReloadArgs.self).sessionId
            return SocketReply(.object(["isTaken": .bool(state.background?[id] != nil && deps.starter.reloadPlugins(of: id))]))

        case "plugin.message":
            try requirePhone()
            let a = try args.decode(ReplyArgs.self)
            if a.isNote == true { return SocketReply(.object(["messageId": .string(try await note(sessionId: a.sessionId, cwd: a.cwd, text: a.text, isUrgent: a.isUrgent ?? false, id: a.messageId))])) }
            return SocketReply(.object(["messageId": .string(try await reply(sessionId: a.sessionId, cwd: a.cwd, text: a.text, isLast: a.isLast ?? false, id: a.messageId))]))
        case "plugin.files":
            try requirePhone()
            let a = try args.decode(FilesArgs.self)
            return SocketReply(try JSONValue(encoding: await files(a.files, sessionId: a.sessionId, cwd: a.cwd, text: a.text, isHere: a.isHere ?? false)))

        case "plugin.live":
            let a = try args.decode(LiveArgs.self)
            touch(a.sessionId, cwd: a.cwd, plugin: true, name: nil)
            return SocketReply(try JSONValue(encoding: await nameLive(a.simulators ?? [], url: a.url, macApp: a.macApp, app: a.app, isSure: a.isSure ?? true, session: a.sessionId)))

        case "plugin.simulator":
            // What it types and opens is nobody else's business, so nothing of it is ever logged.
            return SocketReply(try JSONValue(encoding: await simulate(args.decode(SimulatorCall.self))))

        case "call":
            try requirePhone()
            let a = try args.decode(CallArgs.self)
            return requestReply(try await createRequest(a.request, fromPlugin: false, needsWaiter: a.waits, grace: a.graceMs))
        case "wait":
            let a = try args.decode(WaitArgs.self)
            return try await waitReply(a.requestId, a.timeoutMs ?? Self.maxPluginWait)
        case "message":
            try requirePhone()
            let a = try args.decode(MessageArgs.self)
            return SocketReply(.object(["messageId": .string(try await message(sessionId: a.sessionId, cwd: a.cwd, text: a.text, files: a.files, fromPlugin: false))]))

        case "dev-look":
            let a = try args.decode(LookArgs.self)
            return SocketReply(.array(try await tryLook(a.questions, in: a.sessionId)))

        case "pair": return SocketReply(try JSONValue(encoding: await pair()))
        case "pair.renew": return SocketReply(try JSONValue(encoding: await renewOffer()))
        case "unpair": try await unpair(); return SocketReply()
        case "setup": try await apply(args.decode(SetupChange.self)); return SocketReply()
        default: throw EraFailure(tx("Unknown command: \(c.cmd)", tr: "Bilinmeyen komut: \(c.cmd)"))
        }
    }

    /// Without a phone nobody would see it, and the caller would wait in vain.
    private func requirePhone() throws {
        guard state.phone != nil else { throw EraFailure(tx("No phone is paired. Run this first: era pair", tr: "Eşleşmiş telefon yok. Önce: era pair")) }
    }

    /// Nobody can wait for a request whose id did not get through.
    private func requestReply(_ id: String) -> SocketReply {
        SocketReply(.object(["requestId": .string(id)])) { sent in
            if !sent { try? await self.cancel(requestId: id, sessionId: nil, reason: .cancelled) }
        }
    }

    private func waitReply(_ id: String, _ timeout: Millis) async throws -> SocketReply {
        let r = try await wait(id, timeoutMs: timeout)
        return SocketReply(try JSONValue(encoding: r)) { sent in
            if sent, r.status == "decided" { await self.markApplied(id) }
        }
    }
}
