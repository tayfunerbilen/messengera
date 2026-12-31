import EraCore
import EraVoice
import Foundation

/// The live picture of a call. There is one at most, and it never outlives the call.
struct Showing {
    /// Never the same number twice, so late news of one show cannot touch another.
    let run: Int
    let target: LiveTarget
    let stream = UUID().uuidString.lowercased()
    /// Nil until the one before it has let go of the simulator.
    var show: (any LiveShow)?
    var isReady = false
}

/// What a session has told last, and when.
struct LiveNote: Codable, Sendable, Hashable {
    var target: LiveTarget
    var at: Millis
}

extension LiveTarget {
    func isSame(as other: LiveTarget) -> Bool {
        if case .simulator(let a, _, _) = self, case .simulator(let b, _, _) = other { return a == b }
        return self == other
    }
}

/// What the plugin gets back when a session names what it builds.
struct LiveReply: Codable, Sendable, Equatable {
    enum State: String, Codable {
        /// It can be shown in the next call.
        case ready
        /// It is noted, but switched off.
        case off
        case unknown
        /// Several simulators have this name.
        case ambiguous
        /// This Mac cannot list its simulators.
        case noTools
    }
    var state: State
    var name: String?
    /// The app on the phone and this Mac can do it.
    var isPossible: Bool
}

extension Service {
    /// Looking takes its time, and nobody has to say anything meanwhile.
    static let liveTime: Millis = 600_000

    /// So long nobody has to answer.
    func patience(_ expects: CallSay.Expects?) -> Millis { showing != nil ? Self.liveTime : expects == .screenApproval ? Self.approvalTime : Self.replyTime }

    // MARK: What can be shown

    /// `simulators`: ids or names, the newest last. `isSure`: Claude named it itself, or has started something on it; a mere build for it says less.
    func nameLive(_ simulators: [String], app: String?, isSure: Bool, session id: String) async -> LiveReply {
        let isPossible = deps.liveStage != nil && state.phone?.hello.showsLive == true
        func reply(_ s: LiveReply.State, _ name: String? = nil) -> LiveReply { LiveReply(state: s, name: name, isPossible: isPossible) }
        guard let known = await deps.simulators() else { return reply(.noTools) }
        var worst = LiveReply.State.unknown
        for wanted in simulators.reversed() {
            var found = known.filter { $0.udid.caseInsensitiveCompare(wanted) == .orderedSame }
            if found.isEmpty { found = known.filter { wanted == "booted" ? $0.isBooted : $0.name.caseInsensitiveCompare(wanted) == .orderedSame } }
            if found.count > 1, found.count(where: \.isBooted) == 1 { found = found.filter(\.isBooted) }
            guard found.count <= 1 else { worst = .ambiguous; continue }
            guard let s = found.first, let i = state.sessions.firstIndex(where: { $0.info.id == id }) else { continue }
            var app = app
            if case .simulator(s.udid, _, let before)? = state.sessions[i].live?.target { app = app ?? before }
            let isElsewhere = state.sessions.contains { $0.info.id != id && $0.live?.target.udid == s.udid }
            if !isSure, state.sessions[i].live != nil && state.sessions[i].live?.target.udid != s.udid || isElsewhere { return reply(s.isBooted ? .ready : .off, s.name) }
            // A simulator belongs to the session that used it last. Another one must not show it as its own work.
            for k in state.sessions.indices where k != i && state.sessions[k].live?.target.udid == s.udid { state.sessions[k].live = nil }
            state.sessions[i].live = LiveNote(target: .simulator(udid: s.udid, name: s.name, app: app), at: now)
            changed()
            if let c = call, c.phase == .active, c.ending == nil {
                if c.sessionId == id {
                    // They look at the one that the session has left, or asked for it before there was anything to see.
                    let isWanted = showing.map { $0.target.udid != s.udid } ?? c.waitsForLive
                    if s.isBooted, isWanted { wantLive(true) } else { tellView(); offerLive() }
                } else if showing?.target.udid == s.udid {
                    stopShowing(tell: true)
                    call?.liveNews = tx("Another chat uses this simulator now, so I turned the picture off.", tr: "Bu simülatörü şimdi başka bir sohbet kullanıyor, görüntüyü kapattım.")
                    reschedule()
                }
            }
            return reply(s.isBooted ? .ready : .off, s.name)
        }
        return reply(worst)
    }

    /// Refuses a call about something live that could not be shown, so that Claude can do something about it before the phone rings.
    func checkLive(_ sessionId: String) async throws {
        guard deps.liveStage != nil else { throw EraFailure(tx("Live pictures don't work on this Mac. Call again without live, with screenshots.", tr: "Bu Mac'te canlı görüntü çalışmıyor. live olmadan, ekran görüntüleriyle yeniden ara.")) }
        guard state.phone?.hello.showsLive == true else { throw EraFailure(tx("The app on the phone is too old for live pictures. Call again without live, with screenshots.", tr: "Telefondaki uygulama canlı görüntü için eski. live olmadan, ekran görüntüleriyle yeniden ara.")) }
        guard case .simulator(let udid, let name, _)? = session(sessionId)?.live?.target else {
            throw EraFailure(tx("Nothing to show live is known yet. Start the app in a simulator, name it with show_live, then call again.", tr: "Canlı gösterilecek bir şey henüz bilinmiyor. Uygulamayı bir simülatörde başlat, show_live ile bildir, sonra yeniden ara."))
        }
        if let known = await deps.simulators(), known.first(where: { $0.udid == udid })?.isBooted != true {
            throw EraFailure(tx("The simulator “\(name)” is switched off. Start it with the app, then call again.", tr: "“\(name)” simülatörü kapalı. Onu uygulamayla birlikte başlat, sonra yeniden ara."))
        }
    }

    // MARK: Showing it

    /// The button on the phone.
    func phoneShows(_ s: CallShow) {
        guard let c = call, c.id == s.callId, c.phase == .active else { return }
        if s.isWanted, let why = view(c).problem {
            tellLive(.failed)
            // The button cannot say it.
            call?.liveNews = why
            passLiveWish()
        } else { wantLive(s.isWanted) }
        reschedule()
    }

    /// `isAboutIt`: the call itself is about looking.
    func wantLive(_ on: Bool, isAboutIt: Bool = false) {
        guard let c = call, c.phase == .active, c.ending == nil else { return }
        guard on else {
            call?.waitsForLive = false
            call?.liveNews = nil
            return stopShowing(tell: true)
        }
        if let why = view(c).problem {
            if isAboutIt { call?.liveNews = why }
            tellLive(.failed)
            passLiveWish()
            return
        }
        guard let target = session(c.sessionId)?.live?.target else { return }
        if let s = showing, s.target.isSame(as: target) { return }
        stopShowing(tell: false)
        showRuns += 1
        let run = showRuns, before = stoppingShow
        showing = Showing(run: run, target: target)
        call?.waitsForLive = false
        call?.liveNews = nil
        log.write("live picture of \(target.source.kind.rawValue) wanted")
        stayForLive()
        tellView()
        // Never two at once.
        Task { await before?.value; self.beginShow(run) }
    }

    private func beginShow(_ run: Int) {
        guard let s = showing, s.run == run, let stage = deps.liveStage else { return }
        guard let pairing = secrets.pairing, let address = try? LiveSocket.Address(pairing, stream: s.stream) else { return liveNews(.failed(.broken), run) }
        let show = stage.show(s.target, to: address)
        showing?.show = show
        Task {
            for await n in show.news { self.liveNews(n, run) }
            self.liveNews(.failed(.broken), run)
        }
    }

    private func liveNews(_ n: LiveNews, _ run: Int) {
        guard let s = showing, s.run == run else { return }
        switch n {
        case .ready:
            guard !s.isReady else { return }
            showing?.isReady = true
            log.write("live picture is on")
            tellLive(.on, s)
        case .failed(let p):
            log.write("live picture failed: \(p.rawValue)")
            if p == .oldRelay { call?.isRelayOld = true }
            stopShowing(tell: false)
            tellLive(.failed)
            let isPassed = p == .notRunning && passLiveWish()
            call?.liveNews = Self.why(p, wasSeen: s.isReady) + (isPassed ? Self.passesOn : "")
            reschedule()
        }
    }

    /// `tell`: the phone does not know yet that it is over.
    func stopShowing(tell: Bool) {
        guard let s = showing else { return }
        showing = nil
        if let show = s.show {
            let before = stoppingShow
            stoppingShow = Task { await before?.value; await show.stop() }
        }
        log.write("live picture is over")
        guard let c = call else { return }
        if tell { tellLive(.off) }
        tellView()
        // From here on silence counts again.
        if !c.isBusy, c.ending == nil { call?.deadline = now + patience(c.lastSay?.expects) }
        reschedule()
    }

    func tellLive(_ state: CallLive.State, _ s: Showing? = nil, source: LiveSource? = nil) {
        guard let c = call, self.state.phone?.hello.showsLive == true else { return }
        call?.liveNumber += 1
        post(.callLive(CallLive(callId: c.id, number: c.liveNumber + 1, state: state, stream: s?.stream, source: s?.target.source ?? source)), ttl: 60)
    }

    /// The phone has a button for the picture from the first `callLive` on. A call that began without one gets it as soon as there is something to see.
    func offerLive() {
        guard let c = call, c.phase == .active, c.ending == nil, c.liveNumber == 0, showing == nil,
              let target = session(c.sessionId)?.live?.target, view(c).problem == nil else { return }
        tellLive(.off, source: target.source)
    }

    private func stayForLive() {
        guard let c = call, !c.isBusy, c.ending == nil else { return }
        call?.deadline = max(c.deadline, now + Self.liveTime)
        reschedule()
    }

    // MARK: Talking about it

    /// What the conversation knows about it.
    private func view(_ c: Call) -> LiveView {
        let target = session(c.sessionId)?.live?.target
        var v = LiveView(name: target?.source.name, isShown: showing != nil)
        if let s = showing { v.name = s.target.source.name }
        else if deps.liveStage == nil { v.problem = tx("This Mac can't show live pictures.", tr: "Bu Mac canlı görüntü gösteremiyor.") }
        else if state.phone?.hello.showsLive != true { v.problem = tx("The app on your phone is too old for live pictures.", tr: "Telefonundaki uygulama canlı görüntü için eski, güncellemen gerekiyor.") }
        else if c.isRelayOld { v.problem = Self.why(.oldRelay) }
        else if target == nil {
            v.problem = tx("I can't show it yet, because this chat hasn't told me which simulator it uses.", tr: "Şu an gösteremiyorum, bu sohbet hangi simülatörde çalıştığını henüz bildirmedi.") + (canPassLiveWish(c) ? Self.passesOn : "")
        }
        return v
    }

    private static var passesOn: String { tx(" I'll pass that on.", tr: " Sohbete iletiyorum.") }

    private static func why(_ p: LiveProblem, wasSeen: Bool = false) -> String {
        switch p {
        case .notRunning where wasSeen: tx("The picture is gone, the simulator was switched off.", tr: "Görüntü kesildi, simülatör kapandı.")
        case .notRunning: tx("I couldn't show it, the simulator is switched off.", tr: "Görüntüyü açamadım, simülatör kapalı.")
        case .noPicture: tx("The simulator is running, but I can't get a picture from it.", tr: "Simülatör açık ama ondan görüntü alamıyorum.")
        case .oldRelay: tx("Your relay server is too old for live pictures.", tr: "Aktarma sunucun canlı görüntü için eski, güncellenmesi gerekiyor.")
        case .broken: tx("The live picture broke off.", tr: "Canlı görüntü kesildi.")
        }
    }

    /// One after the other, so that the conversation is left with the newest.
    func tellView() {
        guard let c = call, let conversation = c.conversation else { return }
        let v = view(c), before = telling
        call?.toldView = v
        telling = Task { await before?.value; await conversation.sees(v) }
    }

    /// What it says about passing the wish on depends on more than the picture: on open requests, and on whether the session is there.
    func followView() {
        guard let c = call, c.toldView != nil, c.conversation != nil, view(c) != c.toldView else { return }
        tellView()
    }

    /// Only a session that can start something right now gets the wish, once in a call. One that waits for an answer would read it after the call, when nobody looks any more.
    private func canPassLiveWish(_ c: Call) -> Bool {
        guard !c.hasPassedLive, !c.isRelayOld, deps.liveStage != nil, state.phone?.hello.showsLive == true, let s = session(c.sessionId) else { return false }
        return s.hasPlugin && s.info.isEnabled && s.info.isOnline && !isBlocked(c.sessionId)
    }

    /// True when it went out now.
    @discardableResult
    private func passLiveWish() -> Bool {
        guard let c = call else { return false }
        // The session knows already, and the picture still comes by itself.
        if c.hasPassedLive { call?.waitsForLive = true }
        guard canPassLiveWish(c) else { return false }
        call?.waitsForLive = true
        call?.hasPassedLive = true
        passAside(tx("I'd like to see live what you're building. Start it in a simulator and name that with show_live.", tr: "Yaptığın şeyi canlı görmek istiyorum. Simülatörde başlat ve show_live ile bildir."), session: c.sessionId, isTalk: true)
        return true
    }

    /// When the sentence before it is over, so that nothing is cut off.
    func liveNewsTime(_ c: Call) -> Millis? {
        guard c.liveNews != nil, c.phase == .active, !c.isBusy, c.ending == nil, let last = c.lastSay else { return nil }
        return c.saidAt + c.heldTime + Self.speechTime(last.text)
    }
}
