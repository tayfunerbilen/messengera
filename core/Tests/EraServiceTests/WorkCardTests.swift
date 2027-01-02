import EraCore
@testable import EraService
import Foundation
import Testing

/// The card on the lock screen while Claude works for long.
@Suite struct WorkCardTests {
    private struct Payload: Decodable {
        struct APS: Decodable {
            struct Sealed: Decodable { var era: String }
            struct Alert: Decodable { var title, body: String; var sound: String? }
            var timestamp: Int
            var event: String
            var state: Sealed
            var staleDate, dismissalDate, inputPushToken: Int?
            var attributesType: String?
            var alert: Alert?
            enum CodingKeys: String, CodingKey {
                case timestamp, event, alert, state = "content-state", staleDate = "stale-date", dismissalDate = "dismissal-date", attributesType = "attributes-type", inputPushToken = "input-push-token"
            }
        }
        var aps: APS
    }

    private func bench(online: Bool = false) async throws -> Bench {
        let b = try await Bench()
        b.link.phone(.cardTokens(CardTokens(start: "aa01")))
        if !online { b.link.event(.peer(online: false)) }
        _ = try await eventually("address") {
            let isKnown = await b.service.state.phone?.card?.tokens.start != nil, isOnline = await b.service.isPhoneOnline
            return isKnown && isOnline == online ? true : nil
        }
        try await b.online()
        return b
    }
    private func does(_ b: Bench, _ phase: SessionActivity.Phase, _ id: String = "s1", tasks: [(String, String, Millis)] = []) async throws {
        let t = tasks.map { #"{"id":"\#($0.0)","kind":"\#($0.1)","text":"x","since":\#($0.2)}"# }.joined(separator: ",")
        try await b.service.updateActivity(EraJSON.decode(ActivityInput.self, from: Data(#"{"sessionId":"\#(id)","phase":"\#(phase.rawValue)","tasks":[\#(t)]}"#.utf8)))
    }
    private func cards(_ b: Bench) async throws -> [(push: Push, aps: Payload.APS, card: WorkCard)] {
        try await b.settle()
        let channel = try #require(await b.service.channel)
        return try await b.pusher.sent.filter { $0.kind == .liveactivity }.map {
            let aps = try JSONDecoder().decode(Payload.self, from: $0.payload).aps
            return ($0, aps, try channel.openPush(WorkCard.self, aps.state.era, kind: "card"))
        }
    }
    /// Work that is long enough, and the phone has the card.
    private func shown(_ b: Bench) async throws {
        try await does(b, .working)
        await b.pass(181)
        b.link.phone(.cardTokens(CardTokens(start: "aa01", card: "bb02")))
        _ = try await eventually("its address") { await b.service.state.phone?.card?.tokens.card == "bb02" ? true : nil }
    }

    @Test func longWorkBeginsOneAndItsEndEndsIt() async throws {
        let b = try await bench()
        try await does(b, .working)
        await b.pass(170)
        #expect(try await cards(b).isEmpty)
        await b.pass(11)
        let start = try #require(try await cards(b).first)
        #expect(start.push.token == "aa01" && start.aps.event == "start" && start.aps.attributesType == "WorkAttributes" && start.aps.inputPushToken == 1)
        #expect(start.card.name == "Ödeme sayfası" && start.card.jobs == 1 && start.card.others == 0 && !start.card.isAsking && b.clock.now - start.card.since >= 180_000)
        // It lights up the screen, but makes no sound, and Apple cannot read a name in it.
        #expect(start.aps.alert != nil && start.aps.alert?.sound == nil && !String(decoding: start.push.payload, as: UTF8.self).contains("Ödeme"))
        b.link.phone(.cardTokens(CardTokens(start: "aa01", card: "bb02")))
        _ = try await eventually("its address") { await b.service.state.phone?.card?.tokens.card == "bb02" ? true : nil }
        await b.pass(6)
        try await does(b, .idle)
        await b.pass(10)
        // Between two turns.
        try await does(b, .working)
        await b.pass(30)
        #expect(try await cards(b).allSatisfy { $0.aps.event != "end" })
        try await does(b, .idle)
        await b.pass(21)
        let end = try #require(try await cards(b).last)
        #expect(end.aps.event == "end" && end.push.token == "bb02" && (end.aps.dismissalDate ?? .max) < end.aps.timestamp)
        let all = try await cards(b).count
        for _ in 0..<5 { await b.pass(60) }
        #expect(try await cards(b).count == all)
    }

    @Test func aQuestionIsShownAtOnce() async throws {
        let b = try await bench()
        try await shown(b)
        await b.pass(6)
        try await does(b, .waitingForYou)
        let c = try #require(try await cards(b).last)
        #expect(c.aps.event == "update" && c.card.isAsking && c.push.isUrgent)
        // However long the user takes.
        for _ in 0..<20 { await b.pass(60); try await does(b, .waitingForYou) }
        #expect(try await cards(b).allSatisfy { $0.aps.event != "end" })
        try await does(b, .working)
        let d = try #require(try await cards(b).last)
        #expect(!d.card.isAsking && d.card.since == c.card.since)
    }

    @Test func saysHowMuchGoesOn() async throws {
        let b = try await bench()
        try await shown(b)
        try await b.online("s2"); try await b.online("s3")
        try await does(b, .working, "s2")
        try await does(b, .background, tasks: [("a", "agent", b.clock.now - 400_000), ("b", "agent", b.clock.now), ("w", "watch", b.clock.now)])
        await b.pass(6)
        let c = try #require(try await cards(b).last)
        #expect(c.card.sessionId == "s1" && c.card.jobs == 2 && c.card.others == 1 && !c.push.isUrgent)
    }

    @Test func aServerThatRunsOnIsNoWork() async throws {
        let b = try await bench()
        try await does(b, .background, tasks: [("a", "run", b.clock.now - 2 * 3_600_000), ("b", "watch", b.clock.now)])
        for _ in 0..<5 { await b.pass(60) }
        #expect(try await cards(b).isEmpty)
    }

    @Test func noneWhileTheAppIsOpen() async throws {
        let b = try await bench(online: true)
        try await does(b, .working)
        await b.pass(300)
        #expect(try await cards(b).isEmpty)
        b.link.event(.peer(online: false))
        _ = try await eventually("away") { await b.service.isPhoneOnline ? nil : true }
        await b.pass(1)
        #expect(try await cards(b).map(\.aps.event) == ["start"])
    }

    @Test func whatWasWipedAwayDoesNotComeBack() async throws {
        let b = try await bench()
        try await shown(b)
        b.link.phone(.cardTokens(CardTokens(start: "aa01")))
        _ = try await eventually("gone") { await b.service.state.phone?.card?.isUnwanted }
        for _ in 0..<5 { await b.pass(60) }
        #expect(try await cards(b).filter { $0.aps.event == "start" }.count == 1)
        // The next work gets one again.
        try await does(b, .idle)
        await b.pass(1); await b.pass(21)
        try await does(b, .working)
        await b.pass(181)
        #expect(try await cards(b).filter { $0.aps.event == "start" }.count == 2)
    }

    @Test func oneWhoseAddressComesLateIsEndedThen() async throws {
        let b = try await bench()
        try await does(b, .working)
        await b.pass(181)
        try await does(b, .idle)
        await b.pass(1); await b.pass(25)
        #expect(try await cards(b).map(\.aps.event) == ["start"])
        b.link.phone(.cardTokens(CardTokens(start: "aa01", card: "bb02")))
        _ = try await eventually("end") { try await cards(b).last?.aps.event == "end" ? true : nil }
    }

    @Test func appleDoesNotTakeIt() async throws {
        let b = try await bench()
        await b.pusher.answer(.failed("TooManyRequests"))
        try await does(b, .working)
        await b.pass(181)
        for _ in 0..<5 { await b.pass(20) }
        #expect(try await cards(b).count == 1)
        #expect(await b.service.pushProblem == nil)
        await b.pusher.answer(.sent(.sandbox))
        await b.pass(120)
        #expect(try await cards(b).count == 2)
        // The address of the phone itself stays.
        await b.pusher.answer(.tokenGone)
        b.link.phone(.cardTokens(CardTokens(start: "aa01", card: "bb02")))
        _ = try await eventually("gone") { let c = await b.service.state.phone?.card; return c?.tokens.card == nil && c?.isUnwanted == true ? true : nil }
        #expect(await b.service.state.phone?.hello.alertToken == "bb22")
    }

    @Test func outlastsARestartAndEndsAfterEightHours() async throws {
        let b = try await bench()
        try await shown(b)
        await b.service.stop()
        let data = try Data(contentsOf: b.home.state)
        #expect(try EraJSON.decode(ServiceState.self, from: data).phone?.card?.tokens.card == "bb02")
        let c = try await bench()
        try await shown(c)
        for _ in 0..<(8 * 60) { await c.pass(60); try await does(c, .working) }
        let all = try await cards(c)
        #expect(all.last?.aps.event == "end" && all.filter { $0.aps.event == "start" }.count == 1)
        // Now and then, so that it does not look forgotten.
        #expect((8...14).contains(all.filter { $0.aps.event == "update" }.count))
    }

    @Test func goesToApplesOwnPlace() {
        func r(_ isUrgent: Bool) -> URLRequest {
            APNsClient.request(Push(kind: .liveactivity, token: "ab", bundleId: "com.example.era", environment: .sandbox, payload: Data(), expiresAt: 9000, isUrgent: isUrgent), bearer: "x", environment: .sandbox)
        }
        #expect(r(true).value(forHTTPHeaderField: "apns-topic") == "com.example.era.push-type.liveactivity" && r(true).value(forHTTPHeaderField: "apns-push-type") == "liveactivity")
        #expect(r(true).value(forHTTPHeaderField: "apns-priority") == "10" && r(false).value(forHTTPHeaderField: "apns-priority") == "5")
    }
}
