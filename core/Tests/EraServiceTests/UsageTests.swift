import EraCore
@testable import EraService
import Foundation
import Testing

@Suite struct UsageTests {
    private let day: Millis = 86_400_000

    @Test func readsWhatClaudeCodeSays() throws {
        let out = #"{"type":"control_response","response":{"subtype":"success","request_id":"who","response":{"account":{"email":"a@example.com","subscriptionType":"Claude Max"},"models":[]}}}"# + "\n"
            + #"{"type":"control_response","response":{"subtype":"success","request_id":"usage","response":{"rate_limits":{"five_hour":null,"seven_day":{"utilization":48,"utilization_precise":47.8,"resets_at":"2027-01-04T10:00:00+00:00"},"limits":[],"model_scoped":[{"display_name":"Fable","utilization":3,"resets_at":"2027-01-04T10:00:00.120+00:00"}]}}}}"#
        let u = try #require(UsageReader.parse(Data(out.utf8), now: 5))
        #expect(u.id == "a@example.com" && u.plan == "Claude Max" && u.at == 5 && u.isAsked == true)
        #expect(u.limits == [UsageLimit(id: "seven_day", percent: 47.8, resetsAt: 1_799_056_800_000), UsageLimit(id: "seven_day:Fable", percent: 3, resetsAt: 1_799_056_800_120, model: "Fable")])
        #expect(UsageReader.parse(Data(), now: 5) == nil)
    }

    @Test func onlyGrowsWithinAWindow() {
        let l = UsageLimit(id: "seven_day", percent: 40, resetsAt: 7 * day)
        #expect(l.with(UsageLimit(id: "seven_day", percent: 38, resetsAt: 7 * day + 1000)).percent == 40)
        #expect(l.with(UsageLimit(id: "seven_day", percent: 41, resetsAt: 7 * day)).percent == 41)
        #expect(l.with(UsageLimit(id: "seven_day", percent: 2, resetsAt: 14 * day)).percent == 2)
        #expect(l.with(UsageLimit(id: "seven_day", percent: 90, resetsAt: day)).percent == 40)
    }

    @Test func accountsComeFromClaudeAndFromTheSessions() async throws {
        let b = try await Bench()
        b.starter.used.value = AccountUsage(id: "a@example.com", plan: "Claude Max", limits: [UsageLimit(id: "seven_day", percent: 40, resetsAt: 7 * day)], at: 1, isAsked: true)
        try await b.online(); try await b.online("s2")
        await b.service.learnUsage([UsageLimit(id: "five_hour", percent: 9, resetsAt: day), UsageLimit(id: "seven_day", percent: 12, resetsAt: 7 * day)], account: "b@example.com", of: "s2", isOld: false)
        await b.service.tellUsage()
        // Without an account it is the one of `claude`.
        await b.service.learnUsage([UsageLimit(id: "seven_day", percent: 41, resetsAt: 7 * day)], account: nil, of: "s1", isOld: false)
        await b.service.learnUsage([UsageLimit(id: "seven_day", percent: 5, resetsAt: 7 * day)], account: "b@example.com", of: "s2", isOld: true)
        let all = try #require(await b.service.state.usage)
        #expect(all.map(\.id) == ["a@example.com", "b@example.com"] && all[0].limits[0].percent == 41 && all[0].plan == "Claude Max")
        #expect(all[1].limits.map(\.id) == ["seven_day", "five_hour"] && all[1].limits[0].percent == 12 && all[1].isAsked == nil)
        // Not every account has the limit of five hours, and it can go.
        await b.service.learnUsage([UsageLimit(id: "seven_day", percent: 13, resetsAt: 7 * day)], account: "b@example.com", of: "s2", isOld: false)
        #expect(await b.service.state.usage?[1].limits.map(\.id) == ["seven_day"])
    }
}
