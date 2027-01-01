#if DEBUG
import EraCore

/// One chat in every state, `state-<name>`, and with a message that waits in it, `wait-<name>`. `states-list` shows the states below each other in the chat list.
/// `failure-<name>` opens what is said about a message that did not get through; `ticks` shows how far own messages have come.
extension Demo {
    private static let id = "s-dagitim"

    /// What the names stand for. The connection itself comes from `connection(of:)`.
    private static let phases: [String: (phase: SessionActivity.Phase, text: String?, cause: SessionActivity.Cause?, minutes: Millis)] = [
        "writing": (.writing, nil, nil, 0), "steps": (.working, tx("Right now: Run the billing tests", tr: "Şu an: Fatura testlerini çalıştırır"), nil, 0), "steps-few": (.working, tx("Thinking", tr: "Düşünüyor"), nil, 0), "steps-picture": (.working, tx("Right now: Run the billing tests", tr: "Şu an: Fatura testlerini çalıştırır"), nil, 0), "steps-detail": (.working, tx("Right now: Run the billing tests", tr: "Şu an: Fatura testlerini çalıştırır"), nil, 0), "steps-over": (.working, tx("Thinking", tr: "Düşünüyor"), nil, 0), "working": (.working, tx("Right now: Run the billing tests", tr: "Şu an: Fatura testlerini çalıştırma"), nil, 4), "long": (.working, tx("Its helpers are working", tr: "Yardımcıları çalışıyor"), nil, 65),
        "model": (.waitingForModel, nil, nil, 1), "model-late": (.waitingForModel, nil, nil, 3), "compacting": (.compacting, nil, nil, 0), "question": (.waitingForYou, nil, nil, 0),
        "permission": (.waitingAtMac, nil, .permission, 0), "window": (.waitingAtMac, nil, .window, 0), "limit": (.limited, nil, nil, 0), "limit-unknown": (.limited, nil, nil, 0),
        "stopped": (.stopped, nil, nil, 0), "background": (.background, nil, nil, 0), "background-detail": (.background, nil, nil, 0), "background-workflow": (.background, nil, nil, 0), "background-agent": (.background, nil, nil, 0), "steps-background": (.working, tx("Right now: Run the billing tests", tr: "Şu an: Fatura testlerini çalıştırır"), nil, 0), "idle": (.idle, nil, nil, 0),
    ]
    private static let failures: [String: ChatMessage.Failure] = ["off": .off, "expired": .expired, "file": .file, "unclear": .unclear, "large": .tooLarge, "refused": .refused]

    static func connection(of screen: String) -> (status: RelayLink.Status, isMacOnline: Bool, hasNetwork: Bool)? {
        guard screen.hasPrefix("state-") || screen.hasPrefix("wait-") else { return nil }
        return switch screen.split(separator: "-", maxSplits: 1).last {
        case "refused": (.refused, false, true)
        case "no-network": (.connecting, false, false)
        case "connecting": (.connecting, false, true)
        case "mac-offline": (.connected, false, true)
        default: (.connected, true, true)
        }
    }

    @MainActor static func showStatus(_ screen: String, in m: AppModel) -> Bool {
        let parts = screen.split(separator: "-", maxSplits: 1).map(String.init), now = Millis.now
        if screen == "states-list" { showAll(in: m); return true }
        guard screen == "ticks" || parts.count == 2 && ["state", "wait", "failure"].contains(parts[0]) else { return false }
        func say(_ n: Int, _ author: ChatMessage.Author, _ text: String, ago: Millis, _ change: (inout ChatMessage) -> Void = { _ in }) {
            var message = ChatMessage(id: "st\(n)", sessionId: id, author: author, text: text, createdAt: now - ago * 1000)
            change(&message)
            m.store.update { $0.add(message) }
        }
        let name = parts.last ?? ""
        session(id, tx("Release pipeline", tr: "Dağıtım hattı"), name, in: m)
        say(1, .user, tx("Ship the new version, then run the tests.", tr: "Yeni sürümü yayına al, sonra testleri çalıştır."), ago: 600)
        say(2, .agent, tx("Shipping it now.", tr: "Yayına alıyorum."), ago: 580)
        if screen == "ticks" {
            say(3, .user, tx("Read", tr: "Okundu"), ago: 50)
            say(4, .user, "", ago: 40) { $0.attachments = [Attachment(id: "00000000-0000-4000-8000-000000000001", number: 1, name: "", mime: "image/png", size: 1, width: 1200, height: 900)] }
            say(5, .user, tx("On your Mac", tr: "Mac'e ulaştı"), ago: 30) { $0.delivery = .queued }
            say(6, .user, "", ago: 25) { $0.delivery = .queued; $0.voice = VoiceNote(durationMs: 12_000, levels: [40, 60, 30]) }
            say(7, .user, tx("Sent", tr: "Gönderildi"), ago: 20) { $0.delivery = .sending }
            say(8, .user, tx("Sending", tr: "Gönderiliyor"), ago: 10) { $0.delivery = .sending }
            m.store.update { $0.markLeft("st7") }
        } else if parts[0] == "wait" {
            say(3, .user, tx("Give me a summary when you're done.", tr: "Bitince bana özet geç."), ago: 60) {
                $0.delivery = ["mac-offline", "no-network", "connecting"].contains(name) ? .sending : .queued
                if ["file", "file-voice", "transcribing"].contains(name) { $0.stage = name == "transcribing" ? .transcribing : .file; $0.text = "" }
                if name == "file" { $0.attachments = [Attachment(id: "00000000-0000-4000-8000-000000000001", number: 1, name: "", mime: "image/png", size: 1, width: 1200, height: 900)] }
                if ["file-voice", "transcribing"].contains(name) { $0.voice = VoiceNote(durationMs: 12_000, levels: [40, 60, 30]) }
            }
            if ["hurry", "hurry-dialog", "hurried"].contains(name) { act(id, "long", in: m) }
        } else if parts[0] == "failure" {
            say(3, .user, name == "unclear" ? "" : tx("Try again tomorrow morning.", tr: "Yarın sabah yeniden dene."), ago: 60) {
                $0.delivery = .failed
                $0.failure = failures[name]
                if name == "unclear" { $0.voice = VoiceNote(durationMs: 4_000, levels: [40, 60, 30], isUnclear: true) }
            }
        }
        if name == "question" {
            m.store.update { $0.apply(.request(EraRequest(id: "st-r", sessionId: id, sessionName: tx("Release pipeline", tr: "Dağıtım hattı"), kind: .call, risk: .medium, title: tx("Release", tr: "Yayın"), summary: "", prompt: tx("Can I delete the old version?", tr: "Eski sürümü silebilir miyim?"), createdAt: now - 20_000, expiresAt: now + 3_600_000))) }
        }
        m.store.update { $0.markRead(id) }
        m.chat = id
        // What the model does itself while the app is in front.
        if name == "hurried" { Task { try? await Task.sleep(for: .seconds(3)); m.readNow("st3", in: id) } }
        return true
    }

    @MainActor private static func session(_ id: String, _ title: String, _ name: String, in m: AppModel) {
        let absence: SessionAbsence.Reason? = ["off": .off, "closed": .closed, "silent": .silent][name]
        m.store.receive(.session(SessionInfo(id: id, name: title, project: tx("release-tools", tr: "dagitim"), isEnabled: name != "off", isOnline: absence == nil, absence: absence.map { SessionAbsence(reason: $0, since: .now - 60_000) })))
        act(id, name, in: m)
        if name == "steps-over" { Task { try? await Task.sleep(for: .seconds(1)); 
            m.store.receive(.steps(StepGroup(id: "demo", sessionId: id, since: .now - 150_000, until: .now, steps: steps)))
            act(id, "idle", in: m)
            m.store.receive(.chat(ChatMessage(sessionId: id, author: .agent, text: tx("Done. Refunds are now possible for 14 days.", tr: "Bitti. İade süresi artık 14 gün."))))
        } }
        if name.hasPrefix("steps") || name.hasPrefix("background") { m.showDemoStep(); if let d = stepStill { m.showDemoPreview(d, "toolu_demo6") } }
    }

    @MainActor static func act(_ id: String, _ name: String, in m: AppModel) {
        guard let p = phases[name] else { return }
        let now = Millis.now
        revision += 1
        m.store.receive(.activity(SessionActivity(sessionId: id, phase: p.phase, text: p.text, cause: p.cause, until: name == "limit" ? now + 5_400_000 : nil, since: now - p.minutes * 60_000 - 1_000, at: now, rev: now + revision,
                                                        group: name.hasPrefix("steps") ? StepGroup(id: "demo", sessionId: id, since: now - 150_000, steps: name == "steps-few" ? Array(steps.prefix(2)) : steps) : nil, tasks: name.contains("background") ? tasks : nil)))
    }
    @MainActor private static var revision: Int64 = 0
    private static var tasks: [SessionTask] {
        [SessionTask(id: "bdemo0001", kind: .run, text: tx("Renders the film with music", tr: "Müzikli videoyu oluşturur"), since: .now - 408_000),
         SessionTask(id: "wdemo0001", kind: .workflow, text: tx("Checks the app and repairs it", tr: "Uygulamayı denetler ve düzeltir"), since: .now - 1_260_000),
         SessionTask(id: "ademo0001", kind: .agent, text: tx("Try the app with real taps", tr: "Uygulamayı gerçek dokunuşlarla dene"), now: tx("Editing a file menu.ts", tr: "Dosya düzenliyor menu.ts"), since: .now - 95_000)]
    }
    /// Which of them opens by itself: `-demo state-background-detail`, `-workflow`, `-agent`.
    static let taskScreens = ["bdemo0001": "detail", "wdemo0001": "workflow", "ademo0001": "agent"]
    static var taskDetails: [StepDetail] {
        let now = Millis.now
        func helper(_ id: String, _ text: String, _ state: StepDetail.State, _ doing: String? = nil, _ since: Millis, _ until: Millis? = nil) -> StepDetail.Row {
            .init(id: id, text: text, state: state, now: doing, since: now - since * 60_000, until: until.map { now - $0 * 60_000 })
        }
        func step(_ kind: ActivityStep.Kind, _ text: String, _ object: String? = nil, _ since: Millis) -> StepDetail.Row { .init(kind: kind, text: text, object: object, since: now - since * 1000) }
        let helpers = [helper("ademo0011", tx("Trial with real taps", tr: "Gerçek dokunuşlarla deneme"), .done, nil, 82, 48),
                       helper("ademo0012", tx("Code review: screens", tr: "Kod denetimi: ekranlar"), .done, nil, 82, 70),
                       helper("ademo0013", tx("Design review", tr: "Tasarım eleştirisi"), .done, nil, 82, 74),
                       helper("ademo0014", tx("Repair: core", tr: "Düzeltme: çekirdek"), .stopped, nil, 46, 34),
                       helper("ademo0001", tx("Repair: screens", tr: "Düzeltme: ekranlar"), .running, tx("Edited: menu.ts", tr: "Düzenledi: menu.ts"), 21),
                       helper("ademo0015", tx("Repair: core", tr: "Düzeltme: çekirdek"), .running, tx("Run the billing tests", tr: "Fatura testlerini çalıştırır"), 21)]
        let steps = [step(.read, tx("Read", tr: "Okudu"), "menu.ts", 88), step(.search, tx("Searched files", tr: "Dosyalarda aradı"), "openMenu", 80), step(.run, tx("Run the menu tests", tr: "Menü testlerini çalıştırır"), nil, 52), step(.edit, tx("Edited", tr: "Düzenledi"), "menu.ts", 12)]
        return [StepDetail(sessionId: id, toolUse: "bdemo0001", parts: [.init(title: tx("Latest output", tr: "Son çıktı"), text: tx("Scene 5 of 9 is ready\nScene 6 of 9 is ready\nDrawing scene 7, 63 %", tr: "9 sahneden 5'i hazır\n9 sahneden 6'sı hazır\n7. sahne çiziliyor, %63"), language: "text"), .init(title: tx("Command", tr: "Komut"), text: "npm run render -- --music", language: "bash")], isRunning: true, state: .running, since: now - 408_000),
                StepDetail(sessionId: id, toolUse: "wdemo0001", parts: [.init(title: "", text: helpers.map(\.text).joined(separator: "\n"), language: "text", rows: helpers), .init(title: tx("Task", tr: "Görev"), text: tx("Checks the app by tapping and reading, and repairs what it finds", tr: "Uygulamayı dokunarak ve okuyarak denetler, bulunanları düzeltir"), language: "markdown")], isRunning: true, state: .running, since: now - 1_260_000),
                StepDetail(sessionId: id, toolUse: "ademo0001", parts: [.init(title: tx("What it has done", tr: "Yaptıkları"), text: steps.map(\.text).joined(separator: "\n"), language: "text", rows: steps), .init(title: tx("Its last words", tr: "Son yazdığı"), text: tx("The menu closes too early. I'm repairing it in `menu.ts`.", tr: "Menü erken kapanıyor. `menu.ts` içinde düzeltiyorum."), language: "markdown"), .init(title: tx("Task", tr: "Görev"), text: tx("Open every menu with real taps and repair what does not work.", tr: "Her menüyü gerçek dokunuşlarla aç, çalışmayanı düzelt."), language: "markdown")], isRunning: true, state: .running, since: now - 95_000)]
    }
    static let stepPicture = StepDetail(sessionId: id, toolUse: "toolu_demo6", parts: [.init(title: tx("~/Projects/billing-api/screen.png", tr: "~/Projeler/fatura-api/ekran.png"), text: "", language: "image",
        picture: Attachment(id: "00000000-0000-4000-e001-000000000001", number: 1, name: tx("screen.png", tr: "ekran.png"), mime: "image/png", size: 1, width: 720, height: 1280))])
    static let stepDetail = StepDetail(sessionId: id, toolUse: "toolu_demo5", parts: [.init(title: tx("~/Projects/billing-api/src/refund.ts", tr: "~/Projeler/fatura-api/src/iade.ts"), text: tx("  export function canRefund(days: number) {\n-   return days < 7\n+   // Required by law: 14 days\n+   return days <= 14\n  }", tr: "  export function iade(gun: number) {\n-   return gun < 7\n+   // Yasal süre 14 gün\n+   return gun <= 14\n  }"), language: "diff")])
    private static let steps: [ActivityStep] = [
        ActivityStep(id: 1, kind: .search, text: tx("Searched the files", tr: "Dosyalarda aradı"), isDone: true, toolUse: "toolu_demo1"), ActivityStep(id: 2, kind: .read, text: tx("Read a file", tr: "Dosya okudu"), object: tx("invoice.ts", tr: "fatura.ts"), isDone: true, toolUse: "toolu_demo2"),
        ActivityStep(id: 3, kind: .web, text: tx("Searched the web", tr: "İnternette aradı"), object: tx("refund period by law", tr: "iyzico iade süresi"), isDone: true, toolUse: "toolu_demo3"), ActivityStep(id: 4, kind: .read, text: tx("Read a file", tr: "Dosya okudu"), object: tx("refund.ts", tr: "iade.ts"), isDone: true, toolUse: "toolu_demo4"),
        ActivityStep(id: 5, kind: .edit, text: tx("Edited a file", tr: "Dosya düzenledi"), object: tx("refund.ts", tr: "iade.ts"), isDone: true, toolUse: "toolu_demo5"), ActivityStep(id: 6, kind: .read, text: tx("Read a file", tr: "Dosya okudu"), object: tx("screen.png", tr: "ekran.png"), isDone: true, toolUse: "toolu_demo6"),
        ActivityStep(id: 7, kind: .run, text: tx("Run the billing tests", tr: "Fatura testlerini çalıştırır"), isDone: false, toolUse: "toolu_demo7"),
    ]

    @MainActor private static func showAll(in m: AppModel) {
        for (i, name) in ["writing", "working", "model-late", "compacting", "question", "permission", "window", "limit", "background", "silent", "closed", "off", "stopped", "idle"].enumerated() {
            let id = "st-\(name)"
            session(id, name, name, in: m)
            m.store.update { $0.add(ChatMessage(id: "m-\(name)", sessionId: id, author: i % 2 == 0 ? .user : .agent, text: tx("The new version is live.", tr: "Yeni sürüm yayında."), delivery: .delivered, createdAt: .now - Int64(i) * 60_000)); $0.markRead(id) }
        }
        session("st-failed", "failed, writing", "writing", in: m)
        m.store.update { $0.add(ChatMessage(id: "m-failed", sessionId: "st-failed", author: .user, text: tx("Try again tomorrow morning.", tr: "Yarın sabah yeniden dene."), delivery: .failed)) }
    }
}
#endif
