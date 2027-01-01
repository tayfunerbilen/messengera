import EraCore
@testable import EraService
import Foundation
import Testing

@Suite struct GlanceTests {
    private func bench() async throws -> Bench {
        let b = try await Bench()
        var h = await b.phone.hello
        h.showsGlance = true
        h.alertToken = h.alertToken ?? "aa"
        b.link.phone(.hello(h))
        _ = try await eventually("hello") { await b.service.wantsGlance ? true : nil }
        return b
    }
    private func told(_ b: Bench) async -> [Glance] { await b.link.sent.compactMap { if case .glance(let g) = $0 { g } else { nil } } }
    private func silent(_ b: Bench) async -> [Push] { await b.pusher.sent.filter { $0.kind == .background } }
    private func works(_ b: Bench, _ id: String = "s1", _ phase: SessionActivity.Phase = .working) async throws {
        try await b.service.updateActivity(EraJSON.decode(ActivityInput.self, from: Data(#"{"sessionId":"\#(id)","phase":"\#(phase.rawValue)"}"#.utf8)))
    }

    @Test func theOpenAppHearsOfEveryChange() async throws {
        let b = try await bench()
        try await b.online(); try await b.online("s2")
        try await works(b)
        try await works(b, "s2")
        let g = try await eventually("two at work") { await told(b).last { $0.working == 2 } }
        #expect(g.asking == 0 && g.chats.count == 2 && g.chats.allSatisfy { !$0.isAsking })
        _ = try await b.request(.question)
        let asked = try await eventually("one asks") { await told(b).last { $0.asking == 1 } }
        // What waits stands first, and is not counted as work.
        #expect(asked.chats.first?.isAsking == true && asked.chats.first?.id == "s1" && asked.working == 1)
        #expect(await silent(b).isEmpty)
    }

    @Test func nobodyIsToldWithoutAWidget() async throws {
        let b = try await Bench()
        try await b.online()
        try await works(b)
        b.link.event(.peer(online: false))
        try await b.settle()
        for _ in 0..<10 { await b.pass(30) }
        #expect(await told(b).isEmpty)
        #expect(await silent(b).isEmpty)
    }

    @Test func aPhoneThatIsAwayGetsAFewSilentPushes() async throws {
        let b = try await bench()
        try await b.online()
        b.link.event(.peer(online: false))
        _ = try await eventually("away") { await b.service.isPhoneOnline ? nil : true }
        try await works(b)
        #expect(await silent(b).isEmpty)
        await b.pass(30)
        let first = try #require(await eventually("push") { await silent(b).first })
        struct P: Decodable { struct A: Decodable { var contentAvailable: Int?; enum CodingKeys: String, CodingKey { case contentAvailable = "content-available" } }; var aps: A; var era: String }
        let p = try JSONDecoder().decode(P.self, from: first.payload)
        #expect(p.aps.contentAvailable == 1 && first.collapseId == "glance")
        #expect(try await b.service.channel?.openPush(Glance.self, p.era, kind: "glance").working == 1)
        // It stops and starts again and again.
        for i in 0..<40 { try await works(b, "s1", i.isMultiple(of: 2) ? .idle : .working); await b.pass(60) }
        try await b.settle()
        #expect(await silent(b).count <= Service.glancePushes)
    }

    @Test func aNotificationTakesItAlong() async throws {
        let b = try await bench()
        try await b.online()
        b.link.event(.peer(online: false))
        _ = try await eventually("away") { await b.service.isPhoneOnline ? nil : true }
        _ = try await b.request(.question)
        let push = try await eventually("alert") { await b.pusher.sent.last { $0.kind == .alert } }
        struct P: Decodable { var glance: String? }
        let box = try #require(try JSONDecoder().decode(P.self, from: push.payload).glance)
        #expect(try await b.service.channel?.openPush(Glance.self, box, kind: "glance").asking == 1)
        #expect(push.payload.count <= PushPayload.maxBytes)
        // So nothing more is needed.
        for _ in 0..<4 { await b.pass(30) }
        #expect(await silent(b).isEmpty)
    }

    @Test func theTimesAloneAreNoNews() {
        let limit = UsageLimit(id: "seven_day", percent: 40, resetsAt: 100_000_000)
        func g(_ since: Millis, _ percent: Double) -> Glance {
            Glance(at: since, chats: [.init(id: "s", name: "S", isAsking: false, since: since)], asking: 0, working: 1, accounts: [AccountUsage(id: "a", limits: [UsageLimit(id: limit.id, percent: percent, resetsAt: limit.resetsAt)], at: since)])
        }
        #expect(!g(1, 40).differs(from: g(9, 40.4), percent: 1) && g(1, 40).differs(from: g(1, 41), percent: 1))
        #expect(!g(1, 40).differs(from: g(1, 44), percent: 5) && !g(1, 40).differs(from: g(1, 90), percent: nil))
        #expect(g(1, 1).differs(from: nil, percent: nil))
        #expect(limit.percent(at: 99) == 40 && limit.percent(at: 100_000_000) == 0)
    }

    @Test func aSilentPushIsNoUrgentOne() {
        let r = APNsClient.request(Push(kind: .background, token: "ab", bundleId: "com.example.era", environment: .sandbox, payload: Data(), expiresAt: 9000, collapseId: "glance"), bearer: "x", environment: .sandbox)
        #expect(r.value(forHTTPHeaderField: "apns-priority") == "5" && r.value(forHTTPHeaderField: "apns-push-type") == "background" && r.value(forHTTPHeaderField: "apns-topic") == "com.example.era")
    }
}
