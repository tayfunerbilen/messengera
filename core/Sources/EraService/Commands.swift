import EraCore
import Foundation

/// Maps socket commands to the service. Section 6 of the protocol.
extension Service {
    static let maxPluginWait: Millis = 540_000

    private struct SessionArgs: Decodable { var sessionId, cwd: String; var name: String?; var enabled, online, working: Bool? }
    private struct WaitArgs: Decodable { var requestId: String; var timeoutMs: Millis? }
    private struct CancelArgs: Decodable { var requestId, sessionId, by: String?; var reason: RequestStatus? }
    private struct InboxArgs: Decodable { var sessionId: String; var timeoutMs: Millis? }
    private struct AckArgs: Decodable { var messageId: String; var delivered: Bool }
    private struct FilesArgs: Decodable { var sessionId, cwd: String; var files: [String]; var text: String?; var isHere: Bool? }
    private struct ReplyArgs: Decodable { var sessionId, cwd, text: String; var isLast, isNote: Bool? }
    struct CallArgs: Codable { var request: RequestInput; var waits: Bool; var graceMs: Millis? }
    struct MessageArgs: Codable { var sessionId, cwd, text: String; var images: [String] }

    func handle(_ c: SocketCommand) async throws -> SocketReply {
        let args = c.args ?? .object([:])
        switch c.cmd {
        case "ping": return SocketReply()
        case "status": return SocketReply(try JSONValue(encoding: status()))

        case "plugin.session":
            let a = try args.decode(SessionArgs.self)
            return SocketReply(try JSONValue(encoding: await updateSession(id: a.sessionId, cwd: a.cwd, name: a.name, enabled: a.enabled, online: a.online ?? true, working: a.working ?? false)))
        case "plugin.request":
            try requirePhone()
            return SocketReply(.object(["requestId": .string(try await createRequest(args.decode(RequestInput.self), fromPlugin: true))]))
        case "plugin.wait":
            let a = try args.decode(WaitArgs.self)
            return try await waitReply(a.requestId, min(a.timeoutMs ?? Self.maxPluginWait, Self.maxPluginWait))
        case "plugin.cancel":
            let a = try args.decode(CancelArgs.self)
            try cancel(requestId: a.requestId, sessionId: a.sessionId, reason: a.reason ?? .cancelled, byChat: a.by == "chat")
            return SocketReply()
        case "plugin.inbox":
            let a = try args.decode(InboxArgs.self)
            let found = await inbox(a.sessionId, timeoutMs: min(a.timeoutMs ?? 0, Self.maxPluginWait)), ids = found.map(\.id)
            return SocketReply(.object(["messages": try JSONValue(encoding: found)])) { sent in
                if !sent, !ids.isEmpty { await self.returnToInbox(ids) }
            }
        case "plugin.ack":
            let a = try args.decode(AckArgs.self)
            acknowledge(messageId: a.messageId, delivered: a.delivered)
            return SocketReply()

        case "plugin.message":
            try requirePhone()
            let a = try args.decode(ReplyArgs.self)
            if a.isNote == true { return SocketReply(.object(["messageId": .string(try await note(sessionId: a.sessionId, cwd: a.cwd, text: a.text))])) }
            return SocketReply(.object(["messageId": .string(try await reply(sessionId: a.sessionId, cwd: a.cwd, text: a.text, isLast: a.isLast ?? false))]))
        case "plugin.files":
            try requirePhone()
            let a = try args.decode(FilesArgs.self)
            return SocketReply(try JSONValue(encoding: await files(a.files, sessionId: a.sessionId, cwd: a.cwd, text: a.text, isHere: a.isHere ?? false)))

        case "call":
            try requirePhone()
            let a = try args.decode(CallArgs.self)
            return SocketReply(.object(["requestId": .string(try await createRequest(a.request, fromPlugin: false, needsWaiter: a.waits, grace: a.graceMs))]))
        case "wait":
            let a = try args.decode(WaitArgs.self)
            return try await waitReply(a.requestId, a.timeoutMs ?? Self.maxPluginWait)
        case "message":
            try requirePhone()
            let a = try args.decode(MessageArgs.self)
            return SocketReply(.object(["messageId": .string(try await message(sessionId: a.sessionId, cwd: a.cwd, text: a.text, images: a.images, fromPlugin: false))]))

        case "pair": return SocketReply(try JSONValue(encoding: await pair()))
        case "pair.renew": return SocketReply(try JSONValue(encoding: await renewOffer()))
        case "unpair": try await unpair(); return SocketReply()
        case "setup": try await apply(args.decode(SetupChange.self)); return SocketReply()
        default: throw EraFailure("Bilinmeyen komut: \(c.cmd)")
        }
    }

    /// Without a phone nobody would see it, and the caller would wait in vain.
    private func requirePhone() throws {
        guard state.phone != nil else { throw EraFailure("Eşleşmiş telefon yok. Önce: era pair") }
    }

    private func waitReply(_ id: String, _ timeout: Millis) async throws -> SocketReply {
        let r = try await wait(id, timeoutMs: timeout)
        return SocketReply(try JSONValue(encoding: r)) { sent in
            if sent, r.status == "decided" { await self.markApplied(id) }
        }
    }
}
