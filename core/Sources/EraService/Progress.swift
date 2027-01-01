import EraCore
import EraVoice
import Foundation

/// Somebody who gave work in a call waits for it. They hear that it arrived and what is being done, and read it on the screen. Silence sounds as if nobody had listened.
extension Service {
    /// The step that runs is mostly over by then, and nothing has to be said.
    static let untilItWaits: Millis = 6_000
    /// Between two sentences about different steps. The screen shows each of them; a voice that never rests is no help.
    static let firstStep: Millis = 10_000, nextStep: Millis = 22_000
    /// When nothing new can be told.
    static let sameStep: Millis = 60_000
    /// After that only the end is told.
    static let longestTelling: Millis = 15 * 60_000

    func ordered(_ id: String, isRead: Bool = false) {
        call?.screen.orders.append(.init(id: id, givenAt: now, isRead: isRead))
        call?.screen.progress = .init(since: now, wordsAt: now)
    }

    /// The next sentence about the work, and when it may come. Nil: nothing runs, or the screen has it all.
    func whatGoesOn(_ c: Call, quiet: Millis) -> (text: String, from: Millis)? {
        let open = c.screen.orders.filter { !$0.isOver }, p = c.screen.progress
        guard showing != nil, !open.isEmpty, c.screen.ended == nil, now - p.since < Self.longestTelling, !isBlocked(c.sessionId) else { return nil }
        // They think about a question of ours.
        guard c.lastSay?.text.hasSuffix("?") != true else { return nil }
        let doing = shown(c.sessionId)
        guard doing.phase.isBusy, doing.phase != .waitingForYou else { return nil }
        if doing.phase == .waitingAtMac {
            guard !p.hasToldWindow else { return nil }
            return (doing.cause == .permission ? tx("A permission window is open on your Mac. I can't go on until it's answered there.", tr: "Mac'inde bir izin penceresi açık. Orada cevaplanana kadar devam edemiyorum.")
                : tx("A window on your Mac is waiting for your answer. I can't go on until then.", tr: "Mac'inde cevabını bekleyen bir pencere var. O zamana kadar devam edemiyorum."), quiet + 1_500)
        }
        let step = ActivityText.spoken(doing.text)
        guard open.contains(where: \.isRead) else {
            if !p.hasSaidItWaits {
                return ([tx("I got it, and I'll start as soon as this step is done.", tr: "İsteğini aldım, elimdeki adım biter bitmez başlıyorum."), step].compactMap { $0 }.joined(separator: " "), max(quiet, p.since + Self.untilItWaits))
            }
            return still(p, step, quiet)
        }
        // Claude's own words say best what was found and what comes next. While more of them are being written they may be the last ones, which `whatBecame` says.
        if doing.phase != .writing, let m = newWords(c), let said = Spoken.short(Redactor.redact(m.text)) { return (said, max(quiet + 1_000, m.createdAt + 3_000)) }
        return still(p, step, quiet)
    }

    private func still(_ p: ScreenTalk.Progress, _ step: String?, _ quiet: Millis) -> (text: String, from: Millis) {
        if let step, step != p.step { return (step, quiet + (p.count == 0 ? Self.firstStep : Self.nextStep)) }
        let from = quiet + Self.sameStep, minutes = Int((from - p.since) / 60_000)
        return (minutes < 2 ? tx("I'm still working on it.", tr: "Hâlâ üzerinde çalışıyorum.") : tx("I'm still working on it, for \(minutes) minutes now.", tr: "Hâlâ üzerinde çalışıyorum, \(minutes) dakika oldu."), from)
    }

    private func newWords(_ c: Call) -> ChatMessage? {
        state.messages.last { $0.message.sessionId == c.sessionId && $0.message.author == .agent && $0.message.requestId == nil && !$0.message.text.isEmpty && $0.message.createdAt > c.screen.progress.wordsAt }?.message
    }

    func sayProgress(_ c: Call, quiet: Millis) -> Bool {
        guard let w = whatGoesOn(c, quiet: quiet), now >= w.from else { return false }
        let doing = shown(c.sessionId), isRead = c.screen.orders.contains { $0.isRead && !$0.isOver }
        if doing.phase == .waitingAtMac { call?.screen.progress.hasToldWindow = true }
        if !isRead { call?.screen.progress.hasSaidItWaits = true }
        if let m = newWords(c) { call?.screen.progress.wordsAt = m.createdAt }
        call?.screen.progress.step = ActivityText.spoken(doing.text)
        call?.screen.progress.count += 1
        log.write("the user hears how the work goes on")
        say(w.text, expects: .reply)
        return true
    }

    /// For the line on the call screen.
    func tellWork() {
        guard let c = call, c.phase == .active, c.ending == nil, state.phone?.hello.showsWork == true else { return }
        let open = c.screen.orders.filter { !$0.isOver }
        let new: CallWork.State? = !open.isEmpty ? open.contains { !$0.isRead } ? .waiting : .working : !c.screen.orders.isEmpty ? .done : c.toldWork == nil ? nil : .gone
        guard let new, new != c.toldWork else { return }
        call?.toldWork = new
        call?.workNumber += 1
        post(.callWork(CallWork(callId: c.id, number: c.workNumber + 1, state: new)), ttl: 60)
    }

    /// For the conversation, which is asked "Are you on it?". In English, as all that it reads.
    func doingNow(_ c: Call) -> String? {
        let doing = shown(c.sessionId), open = c.screen.orders.filter { !$0.isOver }
        // What waits for the user is the matter of the call itself.
        guard doing.phase != .waitingForYou, !isBlocked(c.sessionId), doing.phase.isBusy || open.contains(where: { !$0.isRead }) else { return nil }
        let step = doing.phase == .waitingAtMac ? "waits for a window on the Mac that only the user can answer there" : ActivityText.spoken(doing.text) ?? "no details known"
        let about = open.isEmpty ? "the agent works" : open.contains { !$0.isRead } ? "the agent has received what the user asked for in this call and begins with it after the present step" : "the agent works on what the user asked for in this call"
        return "\(about); right now: \(step)"
    }
}
