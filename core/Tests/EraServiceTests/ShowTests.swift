import EraCore
import EraVoice
import Foundation
import Testing
@testable import EraService

/// Plays the capture: a test says when there is a picture.
final class FakeStage: LiveStage, @unchecked Sendable {
    final class Show: LiveShow {
        let news: AsyncStream<LiveNews>
        let yield: AsyncStream<LiveNews>.Continuation
        let target: LiveTarget, stream: String
        let isOver = Shared(false)
        let hands: (any Hands)?
        init(_ t: LiveTarget, _ s: String, _ h: (any Hands)?) { target = t; stream = s; hands = h; (news, yield) = AsyncStream.makeStream(of: LiveNews.self) }
        func stop() async {
            yield.finish()
            try? await Task.sleep(for: .milliseconds(20))
            isOver.value = true
        }
    }
    let shows = Shared<[Show]>([])
    /// Nil: it can only be looked at.
    let hands = Shared<(any Hands)?>(nil)
    /// A second one began before the first had let go.
    let overlapped = Shared(false)
    func show(_ target: LiveTarget, to address: LiveSocket.Address) -> any LiveShow {
        if shows.value.contains(where: { !$0.isOver.value }) { overlapped.value = true }
        let s = Show(target, address.stream, hands.value)
        shows.value.append(s)
        return s
    }
}

extension FakeLink {
    var works: [CallWork] { sent.compactMap { if case .callWork(let w) = $0 { w } else { nil } } }
    var lives: [CallLive] { sent.compactMap { if case .callLive(let l) = $0 { l } else { nil } } }
}

struct ShowTests {
    static let devices = [Simulator(udid: "AAAA", name: "iPhone 17", isBooted: true), Simulator(udid: "BBBB", name: "iPhone 17 Pro", isBooted: false),
                          Simulator(udid: "CCCC", name: "Era", isBooted: false), Simulator(udid: "DDDD", name: "Era", isBooted: false)]
    var stage = FakeStage()

    func bench(showsLive: Bool = true) async throws -> Bench {
        let stage = stage
        let b = try await Bench { $0.liveStage = stage; $0.simulators = { Self.devices } }
        var h = b.phone.hello
        h.showsLive = showsLive
        b.link.phone(.hello(h))
        _ = try await eventually("hello") { await b.service.state.phone?.hello.showsLive == showsLive ? true : nil }
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: true, online: true)
        return b
    }
    func live(_ b: Bench, _ count: Int) async throws -> CallLive {
        try await eventually("live \(count)") { let l = await b.link.lives; return l.count >= count ? l[count - 1] : nil }
    }
    func show(_ count: Int) async throws -> FakeStage.Show { try await eventually("show \(count)") { let s = stage.shows.value; return s.count >= count ? s[count - 1] : nil } }
    func isShowing(_ b: Bench, _ udid: String?) async throws { _ = try await eventually("shows \(udid ?? "nothing")") { await b.service.showing?.target.udid == udid ? true : nil } }
    static func wish(_ on: Bool) -> Step { var s = Step(text: on ? "Açıyorum." : "Tamam, kapattım.", expects: .reply, heard: "x"); s.live = on; return s }

    @Test func aSimulatorBelongsToWhoUsedItLast() async throws {
        let b = try await bench()
        _ = try await b.service.updateSession(id: "s2", cwd: "/tmp/x", name: nil, enabled: true, online: true)
        func name(_ s: [String], app: String? = nil, sure: Bool = true, _ id: String = "s1") async -> LiveReply { await b.service.nameLive(s, app: app, isSure: sure, session: id) }
        func target(_ id: String) async -> LiveTarget? { await b.service.state.sessions.first { $0.info.id == id }?.live?.target }
        #expect(await name(["aaaa"], app: "com.x") == LiveReply(state: .ready, name: "iPhone 17", isPossible: true))
        #expect(await name(["iPhone 17"]).state == .ready)
        #expect(await target("s1") == .simulator(udid: "AAAA", name: "iPhone 17", app: "com.x"))
        #expect(await name(["Era"]).state == .ambiguous)
        #expect(await name(["Benim iPhone'um"]).state == .unknown)
        // A build says less than what runs, and never takes the simulator of another session.
        _ = await name(["BBBB"], sure: false)
        _ = await name(["AAAA"], sure: false, "s2")
        #expect(await target("s1")?.udid == "AAAA"); #expect(await target("s2") == nil)
        #expect(await name(["AAAA"], "s2").state == .ready)
        #expect(await target("s1") == nil); #expect(await target("s2")?.udid == "AAAA")
    }

    @Test func itComesByWishAndGoesWithTheCall() async throws {
        let b = try await bench()
        _ = await b.service.nameLive(["AAAA"], app: nil, isSure: true, session: "s1")
        let r = try await b.request()
        let ring = try await b.answeredCall(FakeConversation(steps: [Self.wish(true), Self.wish(false), Self.wish(true)]))
        await b.speak(ring, turn: 1)
        #expect(try await b.say(2).text == "Açıyorum.")
        let first = try await show(1)
        // It began as a voice call, so the phone was only told that there is something to see.
        #expect(await b.link.lives == [CallLive(callId: ring.callId, number: 1, state: .off, source: LiveSource(kind: .simulator, name: "iPhone 17"))])
        first.yield.yield(.ready)
        let on = try await live(b, 2)
        #expect(on == CallLive(callId: ring.callId, number: 2, state: .on, stream: first.stream, source: LiveSource(kind: .simulator, name: "iPhone 17")))
        // Nobody has to say anything while they look.
        await b.pass(400)
        #expect(await b.service.call != nil); #expect(await b.link.says.count == 2); #expect(await b.status(r.id) == .open)
        await b.speak(ring, turn: 2)
        #expect(try await live(b, 3).state == .off)
        _ = try await b.say(3)
        await b.speak(ring, turn: 3)
        try await show(2).yield.yield(.ready)
        let again = try await live(b, 4)
        #expect(again.number == 4 && again.state == .on && again.stream != on.stream)
        try await b.hangUp(ring.callId)
        _ = try await eventually("it is over") { stage.shows.value.allSatisfy { $0.isOver.value } ? true : nil }
        #expect(!stage.overlapped.value); #expect(await b.service.showing == nil)
    }

    @Test func fastButtonsLeaveOneOrNone() async throws {
        let b = try await bench()
        _ = await b.service.nameLive(["AAAA"], app: nil, isSure: true, session: "s1")
        _ = try await b.request()
        let ring = try await b.answeredCall()
        for on in [true, false, true, true, false, true, false] { b.link.phone(.callShow(CallShow(callId: ring.callId, isWanted: on))) }
        _ = try await eventually("the last word counts") { await b.link.lives.last?.state == .off ? true : nil }
        b.link.phone(.callShow(CallShow(callId: ring.callId, isWanted: true)))
        _ = try await eventually("one runs") { stage.shows.value.count(where: { !$0.isOver.value }) == 1 && stage.shows.value.last?.isOver.value == false ? true : nil }
        try await b.hangUp(ring.callId)
        _ = try await eventually("none runs") { stage.shows.value.allSatisfy { $0.isOver.value } ? true : nil }
        #expect(!stage.overlapped.value)
        let numbers = await b.link.lives.map(\.number)
        #expect(numbers == Array(1...numbers.count)); #expect(await b.link.says.count == 1)
    }

    @Test func whatFailsIsSaidOnceNothingElseIs() async throws {
        let b = try await bench()
        _ = await b.service.nameLive(["AAAA"], app: nil, isSure: true, session: "s1")
        _ = try await b.request()
        let ring = try await b.answeredCall()
        b.link.phone(.callShow(CallShow(callId: ring.callId, isWanted: true)))
        try await show(1).yield.yield(.failed(.notRunning))
        #expect(try await live(b, 2).state == .failed)
        await b.service.tick()
        #expect(await b.link.says.count == 1)
        await b.pass(8)
        let news = try await b.say(2)
        // The session waits for an answer and could start nothing. It would read the wish when nobody looks any more.
        #expect(news.text == "Görüntüyü açamadım, simülatör kapalı."); #expect(news.expects == .reply)
        let state = await b.service.state
        #expect(state.requests.last?.told == nil && state.inbox.isEmpty)
        await b.pass(130)
        #expect(await b.service.call == nil)
    }

    @Test func aCallAboutSomethingLiveBringsIt() async throws {
        let b = try await bench()
        var i = b.input()
        i.live = true
        await #expect(throws: EraFailure.self) { try await b.service.createRequest(i, fromPlugin: true) }
        _ = await b.service.nameLive(["BBBB"], app: nil, isSure: true, session: "s1")
        await #expect(throws: EraFailure.self) { try await b.service.createRequest(i, fromPlugin: true) }
        _ = await b.service.nameLive(["AAAA"], app: nil, isSure: true, session: "s1")
        let id = try await b.service.createRequest(i, fromPlugin: true)
        let r = try await eventually("request") { await b.link.requests.last { $0.id == id } }
        #expect(r.isLive == true && r.actionHash == r.computeActionHash())
        let ring = try await b.answeredCall()
        #expect(ring.hasImages)
        try await show(1).yield.yield(.ready)
        #expect(try await live(b, 1).state == .on)
        await b.service.stop()
        #expect(stage.shows.value.allSatisfy { $0.isOver.value })
    }

    @Test func anOldAppNeverHearsOfIt() async throws {
        let b = try await bench(showsLive: false)
        #expect(await b.service.nameLive(["AAAA"], app: nil, isSure: true, session: "s1").isPossible == false)
        _ = try await b.request()
        let ring = try await b.answeredCall(FakeConversation(steps: [Self.wish(true)]))
        await b.speak(ring, turn: 1)
        _ = try await b.say(2)
        _ = await b.service.nameLive(["AAAA"], app: nil, isSure: true, session: "s1")
        #expect(await b.link.lives.isEmpty && stage.shows.value.isEmpty)
    }

    @Test func aWishWaitsForTheSession() async throws {
        let b = try await bench()
        b.conversations.value.append(FakeConversation(steps: [Self.wish(true)]))
        b.link.phone(.callRequest(CallRequest(callId: "c1", sessionId: "s1", requestId: nil)))
        _ = try await b.say(1)
        let blob = await b.link.put(wav)
        b.link.phone(.callUtterance(CallUtterance(callId: "c1", turn: 1, audioBlobId: blob, durationMs: 900)))
        _ = try await b.say(2)
        #expect(try await live(b, 1).state == .failed)
        #expect(await b.service.state.inbox.last?.text?.contains("show_live") == true)
        _ = await b.service.nameLive(["AAAA"], app: nil, isSure: true, session: "s1")
        _ = try await show(1)
        await b.service.stop()
    }

    @Test func aWishGoesOutOnceAndOnlyThenIsPromised() async throws {
        let b = try await bench()
        b.link.phone(.callRequest(CallRequest(callId: "c1", sessionId: "s1", requestId: nil)))
        _ = try await b.say(1)
        func press() { b.link.phone(.callShow(CallShow(callId: "c1", isWanted: true))) }
        press()
        #expect(try await live(b, 1).state == .failed)
        await b.pass(30)
        #expect(try await b.say(2).text == "Şu an gösteremiyorum, bu sohbet hangi simülatörde, sayfada ya da uygulamada çalıştığını henüz bildirmedi. Sohbete iletiyorum.")
        press()
        _ = try await live(b, 2)
        await b.pass(30)
        #expect(try await b.say(3).text == "Şu an gösteremiyorum, bu sohbet hangi simülatörde, sayfada ya da uygulamada çalıştığını henüz bildirmedi.")
        #expect(await b.service.state.inbox.count == 1)
        // They have seen it by now, so it was no failed start.
        _ = await b.service.nameLive(["AAAA"], app: nil, isSure: true, session: "s1")
        let s = try await show(1)
        s.yield.yield(.ready)
        #expect(try await live(b, 3).state == .on)
        s.yield.yield(.failed(.notRunning))
        #expect(try await live(b, 4).state == .failed)
        await b.pass(30)
        #expect(try await b.say(4).text == "Görüntü kesildi, simülatör kapandı.")
        #expect(await b.service.state.inbox.count == 1)
        await b.service.stop()
    }

    @Test func aVoiceCallLearnsWhatThereIsToSee() async throws {
        let b = try await bench()
        _ = try await b.request()
        _ = try await b.answeredCall()
        #expect(await b.link.lives.isEmpty)
        _ = await b.service.nameLive(["AAAA"], app: nil, isSure: true, session: "s1")
        let offer = try await live(b, 1)
        #expect(offer.state == .off && offer.stream == nil && offer.source?.name == "iPhone 17")
        _ = await b.service.nameLive(["AAAA"], app: nil, isSure: true, session: "s1")
        #expect(await b.link.lives.count == 1 && stage.shows.value.isEmpty)
        await b.service.stop()
    }

    @Test func thePictureFollowsItsSessionAndNoOther() async throws {
        let stage = stage
        let b = try await Bench { $0.liveStage = stage; $0.simulators = { [Simulator(udid: "AAAA", name: "Bir", isBooted: true), Simulator(udid: "BBBB", name: "İki", isBooted: true)] } }
        var h = b.phone.hello
        h.showsLive = true
        b.link.phone(.hello(h))
        _ = try await eventually("hello") { await b.service.state.phone?.hello.showsLive }
        for id in ["s1", "s2"] { _ = try await b.service.updateSession(id: id, cwd: "/tmp/proje", name: nil, enabled: true, online: true) }
        _ = await b.service.nameLive(["AAAA"], app: nil, isSure: true, session: "s1")
        _ = try await b.request()
        let ring = try await b.answeredCall()
        b.link.phone(.callShow(CallShow(callId: ring.callId, isWanted: true)))
        try await isShowing(b, "AAAA")
        _ = await b.service.nameLive(["BBBB"], app: nil, isSure: true, session: "s1")
        #expect(await b.service.showing?.target.udid == "BBBB")
        // What another session does elsewhere, or only builds for, changes nothing.
        _ = await b.service.nameLive(["AAAA"], app: nil, isSure: true, session: "s2")
        _ = await b.service.nameLive(["BBBB"], app: nil, isSure: false, session: "s2")
        #expect(await b.service.showing?.target.udid == "BBBB")
        _ = await b.service.nameLive(["BBBB"], app: nil, isSure: true, session: "s2")
        #expect(await b.service.showing == nil)
        await b.pass(30)
        #expect(try await b.say(2).text.contains("başka bir sohbet"))
        #expect(await b.link.lives.last?.state == .off && !stage.overlapped.value)
        await b.service.stop()
    }

    @Test func aPageBelongsToItsProject() async throws {
        let stage = stage, up = Shared<Set<Int>>([3000, 5173])
        let b = try await Bench { $0.liveStage = stage; $0.simulators = { Self.devices }; $0.page = { up.value.contains(BrowserAddress.port($0)) } }
        for (id, cwd) in [("s1", "/tmp/a"), ("s2", "/tmp/a"), ("s3", "/tmp/b")] { _ = try await b.service.updateSession(id: id, cwd: cwd, name: nil, enabled: true, online: true) }
        func name(_ url: String, sure: Bool = true, _ id: String = "s1") async -> LiveReply { await b.service.nameLive([], url: url, app: nil, isSure: sure, session: id) }
        func target(_ id: String) async -> String? { await b.service.state.sessions.first { $0.info.id == id }?.live?.target.source.name }
        for s in ["http://example.com/", "http://localhost:8787/", "file:///etc/hosts"] { #expect(await name(s).state == .refused) }
        #expect(await name("localhost:4000", sure: false) == LiveReply(state: .off, name: "localhost:4000", isPossible: false))
        // Nothing answers there, so even a guess is better.
        _ = await name("http://localhost:3000/x", sure: false)
        #expect(await target("s1") == "localhost:3000")
        _ = await name("localhost:5173", sure: false)
        #expect(await target("s1") == "localhost:3000")
        #expect(await name("localhost:5173").state == .ready)
        // The same project may show it in two sessions, another one only when it says so itself.
        _ = await name("127.0.0.1:5173", "s2")
        _ = await name("localhost:5173", sure: false, "s3")
        #expect(await target("s1") == "localhost:5173"); #expect(await target("s2") == "127.0.0.1:5173"); #expect(await target("s3") == nil)
        _ = await name("localhost:5173", "s3")
        #expect(await target("s1") == nil); #expect(await target("s2") == nil); #expect(await target("s3") == "localhost:5173")
        // The last sure word counts, whichever kind it is.
        _ = await b.service.nameLive(["AAAA"], app: nil, isSure: true, session: "s3")
        _ = await name("localhost:3000", sure: false, "s3")
        #expect(await target("s3") == "iPhone 17")
        await b.service.stop()
    }

    @Test func onlyAppsThatAreBuiltHereAreShown() {
        for p in ["/Applications/Safari.app", "/System/Applications/Mail.app", "/applications/X.app", "/usr/bin/true", "/Users/a/Applications/X.app", "/Users/a/Library/Messages/X.app", "/Users/a/.era/bin/era", "/a/../Applications/X.app"] {
            #expect(!MacApp.isAllowed(p, home: "/Users/a"), "\(p)")
        }
        for p in ["/Users/a/Library/Developer/Xcode/DerivedData/N/Build/Products/Debug/N.app", "/Users/a/code/n/target/debug/n"] { #expect(MacApp.isAllowed(p, home: "/Users/a"), "\(p)") }
        func match(_ s: String, _ running: [String]) -> MacApp.Found { MacApp.match(s, running: running, id: { $0.hasSuffix("Notes.app") ? "dev.notes" : nil }, exists: { !$0.contains("none") }) }
        let notes = "/w/build/Notes.app", program = notes + "/Contents/MacOS/Notes", there = MacApp.Found.app(MacApp(path: notes, name: "Notes", isRunning: true))
        for s in [notes, program, "dev.notes", "notes", "Notes.app"] { #expect(match(s, [program, "/Applications/Notes.app/Contents/MacOS/Notes"]) == there) }
        #expect(match(notes, []) == .app(MacApp(path: notes, name: "Notes", isRunning: false)))
        #expect(match("Notes", []) == .unknown); #expect(match("/w/none.app", []) == .unknown)
        #expect(match("Notes", [program, "/v/Notes.app/Contents/MacOS/Notes"]) == .ambiguous)
        #expect(match("Notes", ["/Applications/Notes.app/Contents/MacOS/Notes"]) == .refused)
    }

    @Test func theWindowInFrontIsShownButNoSmallOneOverIt() {
        func w(_ id: UInt32, _ width: Double, _ height: Double) -> MacApp.Window { .init(id: id, pid: 1, size: CGSize(width: width, height: height)) }
        #expect(MacApp.best([w(1, 200, 100), w(2, 900, 600), w(3, 1000, 700)])?.id == 2)
        #expect(MacApp.best([]) == nil)
    }

    @Test func aMacAppIsNamedAndShown() async throws {
        let stage = stage, found = Shared<MacApp.Found>(.unknown), app = MacApp(path: "/w/Notes.app", name: "Notes", isRunning: true)
        let b = try await Bench { $0.liveStage = stage; $0.simulators = { Self.devices }; $0.macApp = { _ in found.value } }
        _ = try await b.service.updateSession(id: "s1", cwd: "/w", name: nil, enabled: true, online: true)
        func name() async -> LiveReply.State { await b.service.nameLive([], macApp: "Notes", app: nil, isSure: true, session: "s1").state }
        func target() async -> LiveTarget? { await b.service.state.sessions.first { $0.info.id == "s1" }?.live?.target }
        #expect(await name() == .unknown)
        found.value = .refused
        #expect(await name() == .refused); #expect(await target() == nil)
        found.value = .noPermission(app)
        #expect(await name() == .noPermission)
        found.value = .app(app)
        #expect(await name() == .ready); #expect(await target() == .app(path: "/w/Notes.app", name: "Notes"))
        await b.service.stop()
    }

    @Test func aShownPageFollowsWhatIsNamed() async throws {
        let stage = stage, up = Shared<Set<Int>>([]), hands = Moves()
        stage.hands.value = hands
        let b = try await Bench { $0.liveStage = stage; $0.simulators = { Self.devices }; $0.page = { up.value.contains(BrowserAddress.port($0)) } }
        var h = b.phone.hello
        h.showsLive = true
        b.link.phone(.hello(h))
        _ = try await eventually("hello") { await b.service.state.phone?.hello.showsLive }
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp/proje", name: nil, enabled: true, online: true)
        var i = b.input()
        i.live = true
        func name(_ url: String) async { _ = await b.service.nameLive([], url: url, app: nil, isSure: true, session: "s1") }
        await name("localhost:3000")
        await #expect(throws: EraFailure.self) { try await b.service.createRequest(i, fromPlugin: true) }
        b.link.phone(.callRequest(CallRequest(callId: "c1", sessionId: "s1", requestId: nil)))
        _ = try await b.say(1)
        b.link.phone(.callShow(CallShow(callId: "c1", isWanted: true)))
        let show = try await self.show(1)
        #expect(show.target.source == LiveSource(kind: .browser, name: "localhost:3000"))
        // The picture is there and waits for the server, and the session is told to start it.
        _ = try await eventually("the wish") { await b.service.state.inbox.last?.text?.contains("show_live") }
        await b.pass(30)
        #expect(try await b.say(2).text == "Sayfa şu an cevap vermiyor. Açılınca kendiliğinden görünecek. Sohbete iletiyorum.")
        show.yield.yield(.ready)
        _ = try await eventually("picture") { await b.service.showing?.isReady == true ? true : nil }
        up.value = [3000, 4000]
        await name("http://127.0.0.1:3000/ayarlar?a=1#b")
        _ = try await eventually("the new place") { hands.acts.value == [.open("/ayarlar?a=1#b")] ? true : nil }
        await name("http://127.0.0.1:3000/ayarlar?a=1#b")
        _ = try await eventually("anew") { hands.acts.value.last == .restart ? true : nil }
        #expect(stage.shows.value.count == 1)
        await name("localhost:4000")
        #expect(try await self.show(2).target.source.name == "localhost:4000")
        await b.service.stop()
        #expect(!stage.overlapped.value)
    }

    private final class Moves: Hands {
        let acts = Shared<[ScreenAct]>([])
        func look() async -> ScreenState? { nil }
        func act(_ act: ScreenAct) async throws(ScreenProblem) -> ScreenState { acts.value.append(act); throw .nothingHappened }
        func photo() async -> URL? { nil }
    }

    @Test func anOlderServiceCanReadWhatIsNoted() throws {
        // What the older one knew.
        enum OldTarget: Codable { case simulator(udid: String, name: String, app: String?), test }
        struct OldNote: Codable { var target: OldTarget, at: Millis }
        let page = LiveNote(target: .browser(url: try #require(URL(string: "http://localhost:3000/a?b=1")), name: "Dükkân"), at: 5)
        let app = LiveNote(target: .app(path: "/w/build/Notes.app", name: "Notes"), at: 6)
        for note in [page, app, LiveNote(target: .simulator(udid: "A", name: "iPhone", app: "com.x"), at: 7)] {
            let data = try JSONEncoder().encode(note)
            #expect(try JSONDecoder().decode(LiveNote.self, from: data) == note)
            #expect(try JSONDecoder().decode(OldNote.self, from: data).at == note.at)
        }
        #expect(try JSONDecoder().decode(LiveNote.self, from: Data(#"{"target":{"simulator":{"udid":"A","name":"iPhone"}},"at":1}"#.utf8)).target.udid == "A")
        #expect(try JSONDecoder().decode(LiveNote.self, from: Data(#"{"target":{"window":{"id":3}},"at":1}"#.utf8)).target.udid == "")
    }

    @Test func theListOfXcode() {
        let json = #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[{"udid":"A","name":"iPhone","state":"Booted","isAvailable":true},{"udid":"B","name":"Alt","state":"Shutdown","isAvailable":false}]}}"#
        #expect(Simulator.read(Data(json.utf8)) == [Simulator(udid: "A", name: "iPhone", isBooted: true)])
    }
}
