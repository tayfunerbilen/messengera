import EraCore
@testable import EraService
import Foundation
import Testing

@Suite struct TuningTests {
    static let options = ModelOptions(models: [ModelChoice(id: "opus", name: "Opus 9", model: "claude-opus-9", efforts: ["low", "high"]),
                                               ModelChoice(id: "claude-opus-8", name: "Opus 8", model: "claude-opus-8", efforts: [], isOlder: true)],
                                      best: "claude-opus-9", effort: "high", hasUltracode: true)

    private func send(_ b: Bench, _ cmd: String, _ args: [String: String]) async throws { _ = try await b.service.handle(SocketCommand(cmd: cmd, args: .object(args.mapValues { $0 == "yes" ? .bool(true) : .string($0) }))) }

    @Test func readsWhatClaudeCodeSays() throws {
        let out = #"""
        {"type":"system","subtype":"init"}
        {"type":"control_response","response":{"subtype":"success","request_id":"list","response":{"commands":[],"models":[
        """#.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "}{", with: "}\n{")
            + #"{"value":"default","resolvedModel":"claude-opus-9","displayName":"Default"},{"value":"opus","resolvedModel":"claude-opus-9[1m]","displayName":"Opus 9","supportsEffort":true,"supportedEffortLevels":["low","high","huge","--x"]},"#
            + #"{"value":"claude-haiku-4-5","resolvedModel":"claude-haiku-4-5","displayName":"Haiku 4.5","overflow":true},{"value":"x; rm","resolvedModel":"x"}]}}}"# + "\n"
            + #"{"type":"control_response","response":{"subtype":"success","request_id":"now","response":{"applied":{"model":"claude-opus-9","effort":"medium","ultracodeAvailable":true}}}}"#
        let o = try #require(ModelList.parse(Data(out.utf8)))
        #expect(o.models == [ModelChoice(id: "opus", name: "Opus 9", model: "claude-opus-9", efforts: ["low", "high", "huge"]),
                             ModelChoice(id: "claude-haiku-4-5", name: "Haiku 4.5", model: "claude-haiku-4-5", efforts: [], isOlder: true)])
        #expect(o.best == "claude-opus-9" && o.effort == "medium" && o.hasUltracode)
        #expect(o.choice("best")?.id == "opus" && o.choice("claude-opus-9[1m]")?.id == "opus")
        // What the user has saved for this model counts, for another one it does not.
        let saved = #"{"modelSettings":{"\#(o.best)":{"effortLevel":"max"},"other":{"effortLevel":"low"}}}"#
        #expect(ModelList.parse(Data(out.utf8), settings: Data(saved.utf8))?.effort == "max")
        #expect(ModelList.parse(Data()) == nil)
    }

    @Test func aChoiceGoesToTheSessionOnceAndIsConfirmed() async throws {
        let b = try await Bench()
        b.starter.offered.value = Self.options
        _ = await b.service.currentModels()
        try await b.online()
        b.link.phone(.setTuning(TuningChange(sessionId: "s1", tuning: Tuning(model: "best"))))
        b.link.phone(.setTuning(TuningChange(sessionId: "s1", tuning: Tuning(effort: "low", ultracode: true))))
        // It becomes part of a command.
        b.link.phone(.setTuning(TuningChange(sessionId: "s1", tuning: Tuning(model: "opus --x"))))
        _ = try await eventually { await b.service.session("s1")?.info.nextTuning == Tuning(model: "best", effort: "low", ultracode: true) ? true : nil }
        let order = try #require(await b.service.readInbox("s1", timeoutMs: 0).tuning)
        #expect(order.model == "best" && order.expected == "claude-opus-9" && order.effort == "low" && order.ultracode == true)
        #expect(await b.service.readInbox("s1", timeoutMs: 0).tuning == nil)
        // It never arrived.
        await b.service.returnTuning(order, of: "s1")
        #expect(await b.service.readInbox("s1", timeoutMs: 0).tuning == order)

        try await send(b, "plugin.tuning", ["sessionId": "s1", "model": "claude-opus-8", "done": "an older one"])
        #expect(await b.service.session("s1")?.info.nextTuning != nil)
        try await send(b, "plugin.tuning", ["sessionId": "s1", "model": "us.anthropic.claude-opus-9@1:0", "effort": "low", "ultracode": "yes", "done": order.id])
        let info = try #require(await b.service.session("s1")?.info)
        #expect(info.tuning == Tuning(model: "us.anthropic.claude-opus-9@1:0", effort: "low", ultracode: true) && info.nextTuning == nil)
    }

    @Test func aNewChatBeginsWithWhatWasChosen() async throws {
        let b = try await Bench()
        b.starter.offered.value = Self.options
        b.starter.own.value = "a@example.com"
        b.starter.onCreate.value = { try await b.online($0) }
        b.starter.onRun.value = { try await b.online($0) }
        let r = StartRequest(projectId: "/tmp/proje", text: "Merhaba", tuning: Tuning(model: "best", effort: "low", ultracode: true))
        b.link.phone(.start(r))
        _ = try await eventually { b.starter.tunings.value == [Tuning(model: "best", effort: "low")] ? true : nil }
        // There is no option for it, so the session gets it before the message.
        let found = try await eventually { let f = await b.service.readInbox(r.id, timeoutMs: 0); return f.isEmpty ? nil : f }
        #expect(found.tuning?.ultracode == true && found.tuning?.model == nil)
    }
}
