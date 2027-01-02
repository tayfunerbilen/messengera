import ActivityKit
import EraCore
import UIKit

#if DEBUG
/// `-demo <screen>` fills the app with sample data and opens one screen, without a relay. For screenshots.
///
/// Screens: chats, chats-all, mac-offline, search-all, search-none, loading, empty, thread, long, high, question, form, stopped, answered, viewer, calls, call, call-connecting, call-images, call-high,
/// call-ringing, call-speaking, call-thinking, call-muted, call-reconnecting, call-ended, call-broken, call-busy, call-unreachable,
/// call-trouble, call-next, call-choices, call-images-choices, call-images-high, call-headphones, call-car, in-call-chat, calls-info, calls-empty, new-call, no-microphone, new-chat, new-chat-one, new-chat-project, new-chat-typed, new-chat-projects, new-chat-model, new-chat-loading, new-chat-opening, new-chat-mac, new-chat-failed, typing, unread, reply, reply-question, pinned, draft, offline, failed-message, pairing, pairing-busy, pairing-failed, paste, paste-wrong, scanner,
/// scanner-wrong, settings, settings-off, settings-refused, mac, mac-away, mac-remove, voice, voice-phone, better-voice, manner, search, refused,
/// those of LiveDemo, those of ComposerDemo, info, info-edit, info-emoji, info-crop, info-pins, info-photos, info-calls, info-files, info-all-files (InfoDemo), those of FilesDemo,
/// card, card-asking, card-many (then leave the app),
/// pairing-refused, the chats of `ThreadDemo`, the states of `StatusDemo`, and the shared parts of `PartsDemo`: parts, parts-<section>.
enum Demo {
    static func usage(isHigh: Bool) -> UsageReport {
        let hour: Millis = 3_600_000, now = Millis.now
        return UsageReport(accounts: [
            AccountUsage(id: tx("work@example.com", tr: "ayse@demirtasarim.example"), plan: "Claude Max", limits: [
                UsageLimit(id: "seven_day", percent: isHigh ? 93 : 47.8, resetsAt: now + (isHigh ? 52 : 82) * hour), UsageLimit(id: "five_hour", percent: 23, resetsAt: now + 2 * hour + 1_260_000),
                UsageLimit(id: "seven_day:Fable", percent: 4, resetsAt: now + (isHigh ? 52 : 82) * hour, model: "Fable")], at: now, isAsked: true),
            AccountUsage(id: tx("alex@example.com", tr: "ayse@ornek.com"), plan: nil, limits: [UsageLimit(id: "seven_day", percent: isHigh ? 78 : 12.4, resetsAt: now + 130 * hour), UsageLimit(id: "five_hour", percent: 61, resetsAt: now - hour)], at: now - 14 * 60_000),
            AccountUsage(id: tx("studio@example.com", tr: "atolye@ornek.com"), limits: [], at: 0)
        ])
    }
    static let models = ModelOptions(models: [
        ModelChoice(id: "opus", name: "Opus 5.6", model: "claude-opus-5-6", efforts: ["low", "medium", "high", "xhigh", "max"]),
        ModelChoice(id: "fable", name: "Fable 5.2", model: "claude-fable-5-2", efforts: ["low", "medium", "high", "xhigh", "max"]),
        ModelChoice(id: "sonnet", name: "Sonnet 5.6", model: "claude-sonnet-5-6", efforts: ["low", "medium", "high", "xhigh", "max"]),
        ModelChoice(id: "haiku", name: "Haiku 5.5", model: "claude-haiku-5-5", efforts: ["low", "medium", "high"]),
        ModelChoice(id: "claude-opus-4-6", name: "Opus 4.6", model: "claude-opus-4-6", efforts: ["low", "medium", "high", "max"], isOlder: true)
    ], best: "claude-opus-5-6", effort: "medium", hasUltracode: true)
    static let screen: String? = {
        guard let i = CommandLine.arguments.firstIndex(of: "-demo") else { return nil }
        let next = CommandLine.arguments.dropFirst(i + 1).first
        return next.flatMap { $0.hasPrefix("-") ? nil : $0 } ?? "chats"
    }()
    static var isOff: Bool { screen == nil }
    /// What stands in the search field of the list.
    static var search: String? { ["search": tx("november", tr: "kasım"), "search-all": tx("report", tr: "rapor"), "search-none": tx("budget", tr: "bütçe")][screen ?? ""] }
    static var macVoices: [MacVoice]? {
        guard !isOff else { return nil }
        guard !["voice-phone", "better-voice"].contains(screen) else { return [] }
        // As in `VoiceModel` of the service, so that a tap plays the recording.
        return Language.current == .tr ? (1...8).map { MacVoice(id: "\($0 % 2 == 1 ? "female" : "male")-0\(($0 + 1) / 2)", name: "Yazgı \($0)", isFemale: $0 % 2 == 1) }
            : ["Harper", "Easton", "Hadley", "Miles", "Everly", "Preston", "Tilly (British)", "Toby (British)"].enumerated().map { i, name in
                MacVoice(id: "en-phonon-\(name.prefix { $0 != " " }.lowercased())", name: name, isFemale: i % 2 == 0, language: .en)
            }
    }
    static var voices: [VoiceOption]? {
        isOff ? nil : [VoiceOption(id: "cem", name: tx("Ava", tr: "Cem"), quality: .enhanced), VoiceOption(id: "yelda", name: tx("Samantha", tr: "Yelda"), quality: .standard)]
    }

    private static let site = "s-site-6", invoice = "s-fatura", cargo = "s-kargo-2", blog = "s-blog", report = "s-rapor-3", photos = "s-katalog-4", done = "s-yedek-1"
    private static let shots = (1...3).map { n in
        Attachment(id: "00000000-0000-4000-8000-00000000000\(n)", number: n, name: tx("homepage-\(["minimal", "picture", "dark"][n - 1]).png", tr: "ana-sayfa-\(["sade", "gorsel", "koyu"][n - 1]).png"),
                   mime: "image/png", size: 240_000, width: 1200, height: 900)
    }

    /// The card on the lock screen, as if the Mac had begun it.
    private static func showCard(_ screen: String) {
        let name = tx("Delivery app", tr: "Teslimat"), since = Millis.now - 757_000
        let card = switch screen {
        case "card-asking": WorkCard(at: .now, sessionId: cargo, name: name, since: since, isAsking: true)
        case "card-many": WorkCard(at: .now, sessionId: cargo, name: name, since: since - 3_600_000, others: 2)
        default: WorkCard(at: .now, sessionId: cargo, name: name, since: since, jobs: 3)
        }
        Task {
            await WorkCards().endAll()
            do { _ = try Activity.request(attributes: WorkAttributes(), content: .init(state: .init(sample: card), staleDate: nil)) } catch { Log.app.error("card: \(error)") }
        }
    }

    @MainActor static func modelFromLaunchArguments() -> AppModel? {
        guard let screen else { return nil }
        let (state, requests) = content(), isRefused = screen.hasSuffix("refused") && !screen.hasPrefix("failure-")
        let link = connection(of: screen)
        let m = AppModel(useCallKit: false, demo: screen == "empty" ? ChatState(macName: state.macName) : screen == "loading" ? ChatState() : state, demoImages: { try await blob($0) },
                         permissions: Permissions(microphone: isRefused || screen == "settings-off" ? .denied : .granted, notifications: screen == "settings-off" ? .denied : .granted), demoStatus: link?.status ?? (isRefused ? .refused : ["offline", "call-connecting", "loading"].contains(screen) ? .connecting : .connected), demoIsMacOnline: link?.isMacOnline ?? !["mac-offline", "mac-away"].contains(screen), demoHasNetwork: link?.hasNetwork ?? true, liveLine: liveLine)
        let pairing = Pairing(config: RelayConfig(relay: "https://relay.example", room: "demo", token: "", rootKey: ""), macName: "MacBook Pro")
        let isPairing = ["pairing", "paste", "scanner"].contains { screen.hasPrefix($0) } && screen != "pairing-refused"
        m.demo(pairing: isPairing ? nil : pairing, callRequest: nil)

        func call(_ r: EraRequest, _ phase: CallMachine.Phase, _ expects: CallSay.Expects = .reply, from caller: EraRequest? = nil, route: AudioRoute = .earpiece, notice: String? = nil, _ change: (inout CallMachine.Active) -> Void = { _ in }) {
            let caller = caller ?? r
            let ring = CallRing(callId: "demo", requestId: caller.id, sessionId: caller.sessionId, callerName: caller.sessionName, hasImages: r.attachments.contains { $0.kind == .image }, expiresAt: .now + 30_000)
            var a = CallMachine.Active(ring: ring, uuid: UUID())
            a.phase = phase
            a.answeredAt = .now - 49_000
            if phase == .connecting { a.isOutgoing = true } else {
                a.connectedAt = .now - 47_000
                a.say = CallSay(callId: "demo", requestId: r.id, turn: 2, text: r.prompt, expects: expects)
            }
            a.notice = notice
            change(&a)
            m.demo(pairing: pairing, callRequest: r.id)
            let levels = (0..<LevelMeter.count).map { i in Float(0.15 + 0.75 * abs(sin(Double(i) * 0.7) * cos(Double(i) * 0.23))) }
            m.calls.show(a, levels: levels, route: route)
            m.isCallShown = true
        }
        let form = requests["r-form"]!, design = requests["r-design"]!, high = requests["r-high"]!
        if screen.hasPrefix("card") { showCard(screen) }
        switch screen {
        case "thread", "viewer": m.chat = site
        case "long": m.chat = done
        case "high": m.chat = invoice
        case "question": m.chat = cargo
        case "form", "failed-message": m.chat = blog
        case "stopped": m.chat = report
        case "answered", "offline":
            m.chat = site
            m.store.update { $0.decided(design.decision(.choice(design.choices[1]), now: .now - 90_000)) }
            if screen == "offline" { m.chat = nil }
        case "settings":
            m.starts.demo(screen)
            m.showDemoUsage(usage(isHigh: false))
        case _ where screen.hasPrefix("new-chat"):
            m.starts.demo(screen)
            m.chat = AppModel.newChat
            if screen == "new-chat-typed" { m.store.update { $0.setDraft(tx("Add a seven-day forecast to the home screen. Call me if anything is unclear.", tr: "Teslimat gecikince müşteriye haber versin. Bir şey belirsizse beni ara."), in: AppModel.newChat) } }
        case "chats-all": m.showEveryRow()
        case "archive", "archive-row":
            m.showEveryRow()
            for id in ["d-old", "d-failed", "d-photo"] { m.setArchived(true, chat: id) }
        case "calls", "new-call", "calls-info", "calls-empty":
            m.tab = .calls
            if screen == "calls-empty" { m.store.update { s in s.removeCalls(Set(s.calls.map(\.id))) } }
        case _ where screen.hasPrefix("info-project"): m.chat = site
        case "info", "info-tuning", "info-edit", "info-emoji", "info-crop", "info-pins", "info-photos", "info-calls", "info-files", "info-all-files":
            m.chat = site
            if screen != "info-files" { for id in ["m1", "m2", "m4"] { m.setPinned(true, message: id, in: site) } }
            if ["info-pins", "info-photos"].contains(screen) { InfoDemo.fill(m, site) }
            if screen == "info" { m.store.update { if var i = $0.sessions[site] { i.isInBackground = true; $0.apply(.session(i)) } } }
            if ["info", "info-tuning"].contains(screen) {
                m.showDemoModels()
                m.store.update {
                    guard var i = $0.sessions[site] else { return }
                    i.tuning = Tuning(model: "claude-opus-5-6", effort: "medium", ultracode: false)
                    if screen == "info-tuning" { i.nextTuning = Tuning(model: "sonnet", ultracode: true) }
                    $0.apply(.session(i))
                }
                if screen == "info-tuning" { act(site, "working", in: m) }
            }
            if screen.hasSuffix("files") { fillFiles(m, site) }
            if screen == "info-calls" { m.mute(site, until: .distantFuture) }
        case "git", "git-long", "git-clean", "git-idle", "git-list", "info-git", "info-git-changes", "info-git-file":
            let long = screen == "git-long"
            let git = GitState(branch: long ? tx("feature/homepage-new-design", tr: "ozellik/ana-sayfa-yeni-tasarim") : "main", files: 4, added: 42, removed: 7, unpushed: 2, page: tx("https://github.com/acme/website", tr: "https://github.com/demir/ana-sayfa"), changes: [
                GitChange(path: tx("src/pages/Home.tsx", tr: "src/pages/AnaSayfa.tsx"), kind: .changed, added: 21, removed: 5), GitChange(path: tx("src/components/Hero.tsx", tr: "src/components/Afis.tsx"), kind: .new, added: 18),
                GitChange(path: tx("src/styles/colors.css", tr: "src/styles/renkler.css"), kind: .changed, added: 3, removed: 1), GitChange(path: "README.md", kind: .changed, removed: 1)])
            m.store.setGit(screen == "git-clean" ? GitState(branch: "main", unpushed: 0) : git, of: site)
            if screen == "info-git-file" { m.showDemoGit(site, tx("src/pages/refund.ts", tr: "src/pages/iade.ts")) }
            if ["git", "git-list", "git-long"].contains(screen) { act(site, "working", in: m) }
            if screen == "git-list" { act(invoice, "steps", in: m) } else { m.chat = site }
        case "settings-off", "settings-refused", "mac", "mac-away", "mac-remove", "voice", "voice-phone", "better-voice", "manner": m.tab = .settings
        case "usage", "usage-high":
            m.tab = .settings
            m.showDemoUsage(usage(isHigh: screen == "usage-high"))
        case "typing", "typing-list":
            m.store.update { $0.apply(.session(SessionInfo(id: done, name: tx("Backup script", tr: "Yedekleme betiği"), project: tx("backups", tr: "yedek"), isEnabled: true, isOnline: true))) }
            act(done, "writing", in: m)
            if screen == "typing" { m.chat = done }
        case "unread":
            m.store.update { s in
                for (i, t) in [tx("It now writes to the external drive too.", tr: "Harici diske yazmayı da ekledim."), tx("The first backup took 42 seconds.", tr: "İlk yedek 42 saniye sürdü."), tx("On weekends it runs by itself.", tr: "Hafta sonları kendisi çalışacak.")].enumerated() {
                    s.add(ChatMessage(id: "u\(i)", sessionId: done, author: .agent, text: t, createdAt: .now - Int64(9 - i) * 60_000))
                }
            }
            m.chat = done
        case "reply": m.chat = done; m.store.state.message("m12", in: done).map(m.reply)
        case "reply-question": m.chat = invoice; m.store.state.message("m6", in: invoice).map(m.reply)
        case "pinned":
            for id in ["m1", "m2", "m4"] { m.setPinned(true, message: id, in: site) }
            m.setPinned(true, chat: site)
            m.mute(done, until: .distantFuture)
            m.chat = site
        case "draft": m.store.update { $0.setDraft(tx("Run it every night instead of on weekends", tr: "Hafta sonu yerine her gece çalışsın"), in: done) }
        case "composer-text", "composer-quote-photos", "composer-problem", "recording", "recording-locked", "recording-stopped", "recording-quote", "voice-note", "photos", "photos-single", "viewer-caption":
            compose(screen, m, in: done)
        case "files-video", "files-tall", "files-short", "files-sound", "files-document", "files-markdown", "files-mix", "files-many", "files-states", "files-question", "files-list", "viewer-video": openFiles(screen, in: m)
        case "no-microphone": m.needsMicrophone = true
        case "call": call(form, .listening)
        case "call-connecting", "call-ringing": call(form, .connecting)
        case "call-working":
            call(form, .listening)
            m.store.state.sessions[form.sessionId].map { var i = $0; i.isOnline = true; m.store.receive(.session(i)) }
            act(form.sessionId, "steps", in: m)
        case "call-speaking", "call-talk": call(form, .speaking)
        case "call-thinking": call(form, .waiting) { $0.isThinking = true }
        case "call-muted": call(form, .listening) { $0.isMuted = true }
        case "call-reconnecting": call(form, .waiting) { $0.isMacSilent = true }
        case "call-ended", "call-broken", "call-busy", "call-unreachable":
            let ring = CallRing(callId: "demo", requestId: form.id, sessionId: form.sessionId, callerName: form.sessionName, hasImages: false, expiresAt: .max)
            let (reason, seconds): (CallEnd.Reason, Int?) = switch screen {
            case "call-ended": (.finished, 47)
            case "call-broken": (.failed, 47)
            case "call-busy": (.busy, nil)
            default: (.failed, nil)
            }
            EndedCall(CallMachine.Summary(ring: ring, reason: reason, wasAnswered: true, isOutgoing: true, seconds: seconds)).map(m.calls.show)
            m.isCallShown = true
        case "call-images": call(design, .listening, route: .speaker)
        case "call-next": call(form, .screen, .screenApproval, from: requests["r-stopped"])
        case "call-high": call(high, .screen, .screenApproval)
        case "call-trouble": call(form, .screen, notice: tx("The question has changed. Read it again before you answer.", tr: "Soru değişti. Yeniden okuyup cevapla."))
        case "call-choices", "call-images-choices":
            var question = design
            if screen == "call-choices" { question.attachments = [] } else { question.choices.removeLast() }
            question.actionHash = question.computeActionHash()
            m.store.update { $0.apply(.request(question)) }
            call(question, .speaking)
        case "call-images-high":
            var question = high
            question.attachments = shots
            question.actionHash = question.computeActionHash()
            m.store.update { $0.apply(.request(question)) }
            call(question, .screen, .screenApproval)
        case "call-headphones": call(form, .listening, route: .external("AirPods Pro"))
        case "call-car": call(form, .speaking, route: .external(tx("Car", tr: "Araba"), isCar: true))
        case _ where screen.hasPrefix("call-live"):
            var question = design
            if screen == "call-live-question" {
                question.attachments = []
                question.actionHash = question.computeActionHash()
                m.store.update { $0.apply(.request(question)) }
            } else {
                question = form
                question.sessionName = tx("Delivery app", tr: "Teslimat uygulaması")
                let name = question.sessionName
                m.store.update { if var i = $0.sessions[form.sessionId] { i.name = name; i.isOnline = true; $0.apply(.session(i)) } }
            }
            func live(_ number: Int, _ state: CallLive.State) -> CallLive {
                CallLive(callId: "demo", number: number, state: state, stream: "demo", source: LiveSource(kind: .simulator, name: tx("Deliveries", tr: "Teslimatlar")))
            }
            let isVoice = ["call-live-off", "call-live-switch", "call-live-offer"].contains(screen)
            call(question, screen.hasSuffix("thinking") ? .waiting : screen.hasSuffix("speaking") ? .speaking : .listening, route: isVoice ? .earpiece : .speaker) {
                if screen.hasSuffix("thinking") { $0.isThinking = true }
                if screen.contains("muted") { $0.isMuted = true }
                if !["call-live-switch", "call-live-offer"].contains(screen) { $0.live = live(1, isVoice ? .off : .on) }
            }
            if let state = ["call-live-waiting": CallWork.State.waiting, "call-live-working": .working, "call-live-working-full": .working, "call-live-done": .done][screen] {
                // It counts only once the call is there.
                Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    if state != .done { act(form.sessionId, "steps", in: m) }
                    m.calls.receive(.callWork(CallWork(callId: "demo", number: 1, state: state)))
                }
            }
            if screen == "call-live-switch" {
                Task {
                    for (n, state) in [CallLive.State.on, .off].enumerated() {
                        try? await Task.sleep(for: .seconds(4))
                        m.calls.receive(.callLive(live(n + 1, state)))
                    }
                }
            }
            if screen == "call-live-offer" {
                Task {
                    try? await Task.sleep(for: .seconds(4))
                    m.calls.receive(.callLive(live(1, .off)))
                    try? await Task.sleep(for: .seconds(4))
                    m.calls.showLive(true)
                    try? await Task.sleep(for: .seconds(4))
                    m.calls.receive(.callLive(live(2, .on)))
                }
            }
        case "in-call-chat":
            call(form, .listening)
            m.showChatDuringCall()
        default: if !showStatus(screen, in: m) { openThread(screen, in: m) }
        }
        if screen == "settings" { m.tab = .settings }
        return m
    }

    private static func blob(_ id: String) async throws -> Data {
        if let file = try await file(id) { return file }
        return id.hasPrefix(voiceId) ? try sound(seconds: 12) : DemoPicture.png(for: id)
    }

    /// The third one is dark.
    static func picture(_ number: Int = 3) -> UIImage? { UIImage(data: DemoPicture.png(for: "\(number)")) }

    private static func content() -> (ChatState, [String: EraRequest]) {
        let now = Millis.now, minute: Int64 = 60_000, hour = 60 * minute
        var s = ChatState()
        s.macName = "MacBook Pro"
        let sessions = [
            SessionInfo(id: site, name: tx("Homepage redesign", tr: "Ana sayfa yenileme"), project: tx("acme-website", tr: "demir-tasarim-web"), isEnabled: true, isOnline: true, lastActivityAt: now),
            SessionInfo(id: invoice, name: tx("Billing migration", tr: "Fatura servisi geçişi"), project: tx("billing-api", tr: "fatura-api"), isEnabled: true, isOnline: true, lastActivityAt: now),
            SessionInfo(id: cargo, name: tx("Weather alerts", tr: "Kargo takip botu"), project: tx("weather-app", tr: "kargo-bot"), isEnabled: true, isOnline: true, lastActivityAt: now),
            SessionInfo(id: blog, name: tx("Conference sign-ups", tr: "Başvuru formları"), project: tx("form-helper", tr: "basvuru-otomasyonu"), isEnabled: true, isOnline: false, lastActivityAt: now),
            SessionInfo(id: report, name: tx("Monthly report", tr: "Aylık rapor"), project: tx("report-tool", tr: "rapor-araci"), isEnabled: true, isOnline: true, lastActivityAt: now),
            SessionInfo(id: photos, name: tx("Product photos", tr: "Katalog fotoğrafları"), project: tx("shop-catalog", tr: "katalog"), isEnabled: true, isOnline: false, lastActivityAt: now),
            SessionInfo(id: done, name: tx("Backup script", tr: "Yedekleme betiği"), project: tx("backups", tr: "yedek"), isEnabled: true, isOnline: false, lastActivityAt: now),
        ]
        let design = EraRequest(id: "r-design", sessionId: site, sessionName: sessions[0].name, kind: .call, risk: .low, title: tx("Pick a homepage draft", tr: "Ana sayfa taslağını seç"),
            summary: tx("I made three drafts.", tr: "Üç taslak hazırladım."), prompt: tx("Which draft should I go with?", tr: "Hangi taslakla devam edeyim?"),
            choices: [Choice(id: "1", label: tx("1. Minimal", tr: "1. Sade"), detail: tx("Lots of space, small picture", tr: "Bol boşluk, küçük görsel")), Choice(id: "2", label: tx("2. Big picture", tr: "2. Büyük görselli"), detail: tx("Full-width cover", tr: "Tam genişlikte kapak")), Choice(id: "3", label: tx("3. Dark theme", tr: "3. Koyu tema"), detail: tx("Dark background, light text", tr: "Koyu zemin, açık yazı"))],
            attachments: shots, createdAt: now - 3 * minute, expiresAt: now + 24 * hour)
        let high = EraRequest(id: "r-high", sessionId: invoice, sessionName: sessions[1].name, kind: .permission, risk: .high, title: tx("Delete a table from the live database", tr: "Canlı veritabanından tablo silinecek"),
            summary: tx("Nothing uses the old invoice table anymore.", tr: "Eski fatura tablosu artık kullanılmıyor."), prompt: tx("There's a backup. Can I delete the old table?", tr: "Yedek alındı. Eski tabloyu silmeme izin veriyor musun?"),
            detail: "psql \"$PROD_DATABASE_URL\" \\\n  -c \"DROP TABLE invoices_legacy;\"", toolName: "Bash", createdAt: now - 8 * minute, expiresAt: now + 24 * hour)
        let question = EraRequest(id: "r-question", sessionId: cargo, sessionName: sessions[2].name, kind: .question, risk: .low, title: tx("Two things for you to decide", tr: "İki konuda kararın gerekiyor"),
            summary: "", prompt: tx("How often should I check the forecast?\nWhich alerts should go out?", tr: "Kargo durumu ne sıklıkla kontrol edilsin?\nHangi durumlarda bildirim gitsin?"),
            questions: [
                Question(id: tx("How often should I check the forecast?", tr: "Kargo durumu ne sıklıkla kontrol edilsin?"), header: tx("How often", tr: "Sıklık"), choices: [Choice(id: "a", label: tx("Every 15 minutes", tr: "15 dakikada bir"), detail: tx("Fresher, but more requests", tr: "Daha güncel, daha çok istek")), Choice(id: "b", label: tx("Once an hour", tr: "Saatte bir"), detail: tx("Enough for most days", tr: "Çoğu durum için yeterli"))]),
                Question(id: tx("Which alerts should go out?", tr: "Hangi durumlarda bildirim gitsin?"), header: tx("Alerts", tr: "Bildirimler"), choices: [Choice(id: "c", label: tx("Heavy rain", tr: "Dağıtıma çıktı")), Choice(id: "d", label: tx("Strong wind", tr: "Teslim edildi")), Choice(id: "e", label: tx("Frost", tr: "Teslim edilemedi"))], allowsMultiple: true),
            ], createdAt: now - 21 * minute, expiresAt: now + 24 * hour)
        let form = EraRequest(id: "r-form", sessionId: blog, sessionName: sessions[3].name, kind: .call, risk: .medium, title: tx("Send the sign-up form", tr: "Başvuru formu gönderilecek"),
            summary: tx("The form is filled in.", tr: "Formu doldurdum."), prompt: tx("Should I send the form with these details?", tr: "Formu bu bilgilerle göndereyim mi?"),
            detail: tx("To: signup@example.com\nCompany: Acme\nContact: Alex Morgan\nBooth: 130 sq ft, corner", tr: "Alıcı: basvuru@ornekfuar.example\nŞirket: Demir Tasarım\nİletişim: Ayşe Demir\nStant: 12 m², köşe"), yesLabel: tx("Yes, send it", tr: "Evet, gönder"), createdAt: now - 52 * minute, expiresAt: now + 23 * hour)
        let stopped = EraRequest(id: "r-stopped", sessionId: report, sessionName: sessions[4].name, kind: .stopped, risk: .low, title: tx("Waiting for your answer", tr: "Cevabını bekliyor"),
            summary: tx("Three days are missing in November.", tr: "Kasım verisinde üç gün eksik."), prompt: tx("Should I estimate the missing days or leave them blank?", tr: "Eksik günleri tahminle doldurayım mı, yoksa boş mu bırakayım?"), createdAt: now - 75 * minute, expiresAt: now + 23 * hour)
        var plan = EraRequest(id: "r-plan", sessionId: site, sessionName: sessions[0].name, kind: .plan, risk: .medium, title: tx("Homepage redesign plan", tr: "Ana sayfa yenileme planı"), summary: "", prompt: tx("Should I start with this plan?", tr: "Bu planla başlayayım mı?"),
            detail: tx("1. Measure the current page\n2. Make three drafts\n3. Build the one you pick\n4. Check it on phones", tr: "1. Mevcut sayfayı ölç\n2. Üç taslak hazırla\n3. Seçilen taslağı uygula\n4. Mobil görünümü kontrol et"), createdAt: now - 26 * hour, expiresAt: now - 2 * hour)
        plan.status = .applied
        plan.outcome = tx("You approved the plan", tr: "Planı onayladın")

        var messages = [
            ChatMessage(id: "m1", sessionId: site, author: .agent, text: tx("I put together a four-step plan for the homepage.", tr: "Ana sayfa için dört adımlık bir plan hazırladım."), requestId: "r-plan", createdAt: now - 26 * hour),
            ChatMessage(id: "m2", sessionId: site, author: .user, text: tx("Yes, go ahead. Pay extra attention to how it looks on phones.", tr: "Evet onaylıyorum, mobil görünüme özellikle dikkat et."), requestId: "r-plan", isSpoken: true, createdAt: now - 26 * hour + 2 * minute),
            ChatMessage(id: "m4", sessionId: site, author: .agent, text: tx("Three drafts are ready. The first is **minimal**, the second has a big picture, the third is dark.", tr: "Üç taslak hazırladım. Birincisi **sade**, ikincisi büyük görselli, üçüncüsü koyu temalı."), requestId: "r-design", createdAt: now - 3 * minute),
            ChatMessage(id: "m5", sessionId: invoice, author: .user, text: tx("Don't touch any table before there's a backup.", tr: "Yedeği almadan hiçbir tabloya dokunma."), createdAt: now - 40 * minute),
            ChatMessage(id: "m6", sessionId: invoice, author: .agent, text: tx("The backup is done and I tested restoring it: 48,210 records, no differences. Next step is deleting the old `invoices_legacy` table.", tr: "Yedek tamamlandı ve geri yükleme denendi: 48.210 kayıt, fark yok. Sıradaki adım eski `invoices_legacy` tablosunu silmek."), requestId: "r-high", createdAt: now - 8 * minute),
            ChatMessage(id: "m7", sessionId: cargo, author: .agent, text: tx("Before I start on the alerts, there are two settings to pick.\n\n", tr: "Botu yazmaya başlamadan önce iki ayarı seçmen gerekiyor.\n\n") + question.prompt, requestId: "r-question", createdAt: now - 21 * minute),
            ChatMessage(id: "m8", sessionId: blog, author: .agent, text: tx("I filled in the conference sign-up form.\n\nShould I send the form with these details?", tr: "Fuar başvuru formunu doldurdum.\n\nFormu bu bilgilerle göndereyim mi?"), requestId: "r-form", createdAt: now - 52 * minute),
            ChatMessage(id: "m9", sessionId: blog, author: .user, text: tx("Did you double-check the booth size too?", tr: "Stant ölçüsünü de teyit ettin mi?"), delivery: screen == "failed-message" ? .failed : .queued, createdAt: now - 12 * minute),
            ChatMessage(id: "m11", sessionId: photos, author: .agent, text: "", attachments: shots, createdAt: now - 30 * hour),
            ChatMessage(id: "m12", sessionId: done, author: .agent, text: tx("The backup script is ready and the tests pass.", tr: "Yedek betiği hazır, testler geçti."), createdAt: now - 3 * 24 * hour - minute),
            ChatMessage(id: "m13", sessionId: done, author: .user, text: tx("Thanks, that's it for today.", tr: "Teşekkürler, bugünlük bu kadar."), createdAt: now - 3 * 24 * hour),
            ChatMessage(id: "m10", sessionId: report, author: .agent, text: tx("The report is ready, but three days are missing in November. Should I estimate the missing days or leave them blank?", tr: "Rapor hazır, yalnız kasım verisinde üç gün eksik. Eksik günleri tahminle doldurayım mı, yoksa boş mu bırakayım?"), requestId: "r-stopped", createdAt: now - 75 * minute),
        ]
        var requests = [design, high, question, form, stopped, plan]
        if screen == "long" {
            let said = [tx("The script is ready, trying it now.", tr: "Betik hazır, şimdi deniyorum."), tx("The first run took 42 seconds. Most files haven't changed, so the second one will be much faster.", tr: "İlk deneme 42 saniye sürdü. Dosyaların çoğu değişmediği için ikincisi çok daha hızlı olacak."), tx("Great", tr: "Süper"), tx("Should it write to the external drive too?", tr: "Harici diske de yazsın mı?"), tx("Yes, but only on weekends.", tr: "Evet, ama yalnızca hafta sonları."), tx("Okay.", tr: "Tamam.")]
            messages += (0..<90).map { i in
                ChatMessage(id: "l\(i)", sessionId: done, author: [2, 4].contains(i % 6) ? .user : .agent, text: said[i % 6], createdAt: now - Int64(120 - i) * 20 * minute)
            }
            messages.append(ChatMessage(id: "l-photo", sessionId: done, author: .agent, text: tx("And this is what the report page looks like.", tr: "Rapor sayfası da böyle görünüyor."), attachments: [shots[0]], createdAt: now - 9 * hour))
            requests.append(EraRequest(id: "r-permission", sessionId: done, sessionName: sessions[6].name, kind: .permission, risk: .medium, title: tx("Wants to run a command", tr: "Terminalde komut çalıştırmak istiyor"),
                summary: tx("Why: sync the backups to the external drive.", tr: "Amacı: Yedekleri harici diske eşitlemek."), prompt: tx("Do you allow it?", tr: "İzin veriyor musun?"),
                detail: tx("rsync -a --delete --exclude node_modules \\\n  ~/Projects/ \\\n  /Volumes/Backup/Projects/ \\\n  --log-file=/tmp/backup.log\necho done", tr: "rsync -a --delete --exclude node_modules \\\n  ~/Projeler/ \\\n  /Volumes/Yedek/Projeler/ \\\n  --log-file=/tmp/yedek.log\necho bitti"), toolName: "Bash", createdAt: now - 2 * minute, expiresAt: now + 24 * hour))
        }
        s.apply(.snapshot(Snapshot(macName: s.macName, sessions: sessions, requests: requests, messages: messages)), now: now)
        func called(_ id: String, _ r: EraRequest, _ ago: Int64, _ result: CallRecord.Result, seconds: Int? = nil, isOutgoing: Bool = false) {
            s.add(CallRecord(id: id, requestId: r.id, sessionId: r.sessionId, name: r.sessionName, at: now - ago, isOutgoing: isOutgoing, result: result, seconds: seconds))
        }
        called("c1", plan, 26 * hour + 1 * minute, .answered, seconds: 134)
        called("c2", stopped, 5 * 24 * hour, .answered, seconds: 48, isOutgoing: true)
        called("c3", question, 20 * minute, .missed)
        called("c4", question, 18 * minute, .missed)
        called("c5", high, 7 * minute, .dismissed)
        s.markRead(cargo)
        s.markRead(done)
        s.markRead(blog)
        s.markRead(report)
        return (s, Dictionary(uniqueKeysWithValues: requests.map { ($0.id, $0) }))
    }
}

/// Simple drawings that look like web page drafts.
private enum DemoPicture {
    static func png(for id: String) -> Data {
        let n = Int(String(id.last ?? "1")) ?? 1
        let ink: UIColor = n == 3 ? .white : UIColor(white: 0.13, alpha: 1)
        let paper = [UIColor(red: 0.97, green: 0.96, blue: 0.93, alpha: 1), .white, UIColor(red: 0.09, green: 0.11, blue: 0.14, alpha: 1)][n - 1]
        let accent = [UIColor(red: 0.77, green: 0.36, blue: 0.20, alpha: 1), UIColor(red: 0.16, green: 0.36, blue: 0.33, alpha: 1), UIColor(red: 0.93, green: 0.76, blue: 0.40, alpha: 1)][n - 1]
        let size = CGSize(width: 1200, height: 900)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).pngData { c in
            func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: UIColor, _ r: CGFloat = 0) {
                color.setFill()
                UIBezierPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r).fill()
            }
            func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: UIColor, _ weight: UIFont.Weight = .bold) {
                (s as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
            }
            box(0, 0, 1200, 900, paper)
            text(tx("Acme", tr: "Demir Tasarım"), 60, 44, 30, ink)
            for (i, t) in [tx("Work", tr: "İşler"), tx("Studio", tr: "Stüdyo"), tx("Contact", tr: "İletişim")].enumerated() { text(t, 820 + CGFloat(i) * 120, 48, 24, ink.withAlphaComponent(0.7), .regular) }
            let art = n == 2 ? CGRect(x: 0, y: 120, width: 1200, height: 470) : n == 1 ? CGRect(x: 700, y: 180, width: 440, height: 440) : CGRect(x: 640, y: 150, width: 500, height: 540)
            c.cgContext.saveGState()
            UIBezierPath(roundedRect: art, cornerRadius: n == 2 ? 0 : 24).addClip()
            box(art.minX, art.minY, art.width, art.height, accent)
            box(art.minX, art.midY, art.width * 0.62, art.height, accent.withAlphaComponent(0.5).blended(0.25))
            UIColor.white.withAlphaComponent(0.85).setFill()
            UIBezierPath(ovalIn: CGRect(x: art.maxX - art.height * 0.55, y: art.minY + art.height * 0.14, width: art.height * 0.36, height: art.height * 0.36)).fill()
            c.cgContext.restoreGState()
            let title = n == 2 ? CGPoint(x: 70, y: 630) : CGPoint(x: 60, y: 260)
            text(tx("Spaces that", tr: "Mekânı sade"), title.x, title.y, 74, ink)
            text(tx("feel like you", tr: "anlatan işler"), title.x, title.y + 82, 74, ink)
            if n != 2 {
                for i in 0..<3 { box(60, 460 + CGFloat(i) * 32, [480, 440, 300][i], 14, ink.withAlphaComponent(0.22), 7) }
            }
            box(n == 2 ? 880 : 60, n == 2 ? 690 : 600, 230, 70, accent, 35)
            text(tx("See our work", tr: "Projeleri gör"), n == 2 ? 922 : 102, n == 2 ? 709 : 619, 25, n == 3 ? .black : .white, .semibold)
        }
    }
}

private extension UIColor {
    func blended(_ amount: CGFloat) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return UIColor(red: r * (1 - amount), green: g * (1 - amount), blue: b * (1 - amount), alpha: 1)
    }
}
#else
enum Demo {
    static let isOff = true
    static var macVoices: [MacVoice]? { nil }
    static let voices: [VoiceOption]? = nil
}
#endif
