import EraCore
@testable import EraVoice
import Foundation
import Testing
@testable import EraService

/// Every other test here speaks Turkish. These look at the English side of what matters most.
@Suite struct LanguageTests {
    private func english<T>(_ work: () async throws -> T) async rethrows -> T { try await Language.$override.withValue(.en) { try await work() } }

    private func alerts(_ b: Bench) async throws -> [AlertContent] {
        let phone = try #require(try SettingsStore(home: b.home).load().1.pairing).channel(role: .phone)
        return try await b.pusher.sent.filter { $0.kind == .alert }.map { p in
            let v = try EraJSON.decode(JSONValue.self, from: p.payload)
            return try phone.openPush(AlertContent.self, #require(v["era"]?.string), kind: "alert")
        }
    }

    @Test func aPermissionFromTheQuestionToTheYes() async throws {
        try await english {
            let b = try await Bench(risk: .medium)
            var i = b.input(.permission)
            i.toolName = "Bash"; i.toolInput = .object(["command": .string("npm test"), "description": .string("Run the tests")]); i.prompt = nil; i.summary = nil
            let id = try await b.service.createRequest(i, fromPlugin: true)
            let r = try await eventually { await b.link.requests.last { $0.id == id } }
            #expect(r.prompt == "Do you allow it?" && r.summary == "Purpose: Run the tests." && r.detail == "npm test")
            let a = try await eventually { try await alerts(b).first }
            #expect(a.body == "Do you allow it?\nnpm test" && a.yesTitle == "Allow" && a.actionHash == r.actionHash)
            let waiting = Task { try await b.service.wait(id, timeoutMs: 60_000) }
            try await b.settle()
            b.link.phone(.decision(b.phone.decide(r, .allow)))
            #expect(try await waiting.value.outcome?.verdict == .allow)
            #expect(try await eventually { await b.link.receipts.first }.message == "Claude has your answer.")
            #expect(try await eventually { await b.link.requests.last { $0.status == .decided } }.outcome == "You approved")
        }
    }

    /// What cannot be taken back still needs the right yes, and says so.
    @Test func aRiskyPermissionTakesNoSimpleTap() async throws {
        try await english {
            let b = try await Bench(risk: .high)
            let r = try await b.request(.permission)
            b.link.phone(.decision(b.phone.decide(r, .allow)))
            let receipt = try await eventually { await b.link.receipts.first }
            #expect(receipt.result == .rejected && receipt.message == "This can't be undone. Open the chat to approve it.")
            #expect(await b.status(r.id) == .open)
        }
    }

    @Test func callsThatWereMissedOrDeclined() async throws {
        try await english {
            let b = try await Bench()
            let r = try await b.request()
            await b.pass(6)
            _ = try await b.ring()
            await b.pass(41)
            #expect(try await eventually { try await alerts(b).last { $0.kind == .missedCall } }.body.hasPrefix("Missed voice call\n\(r.prompt)"))
            await b.pass(120)
            b.link.phone(.callEnd(CallEnd(callId: try await b.ring(1).callId, reason: .declined)))
            #expect(try await eventually { await b.link.chats.last { $0.author == .system } }.text == "You declined the call. No calls for 30 minutes.")
        }
    }

    // MARK: Notes to the session. The plugin explains them by exactly these words.

    @Test func theSessionReadsWhatTheWordsAre() async throws {
        try await english {
            let b = try await Bench { $0.readVoice = { _, _, _, _ in "Make it blue." } }
            try await b.online()
            func user(_ text: String, quote: Quote? = nil) -> ChatMessage { ChatMessage(sessionId: "s1", author: .user, text: text, quote: quote) }
            b.link.phone(.chat(user("Make this blue.", quote: Quote(messageId: "x", author: .agent, text: "I added the button."))))
            #expect(try await b.inbox().text == "[Reply to your message: “I added the button.”]\n\nMake this blue.")
            b.link.phone(.chat(user("And bigger.", quote: Quote(messageId: "y", author: .user, text: "Make this blue."))))
            #expect(try await b.inbox().text == "[Adding to my earlier message: “Make this blue.”]\n\nAnd bigger.")
            let sound = await b.link.put(Data("m4a".utf8))
            b.link.phone(.chat(ChatMessage(sessionId: "s1", author: .user, text: "", attachments: [EraCore.Attachment(id: sound, number: 1, name: "a.m4a", mime: VoiceNote.mime, size: 3)],
                                           voice: VoiceNote(durationMs: 2_000, levels: [5]))))
            #expect(try await b.inbox().text == "[Voice message, transcribed] Make it blue.")
            let code = try #require(QRCode.modules("test")), picture = await b.link.put(try #require(QRCode.png(code)))
            b.link.phone(.chat(ChatMessage(sessionId: "s1", author: .user, text: "", attachments: [EraCore.Attachment(id: picture, number: 1, name: "a.png", mime: "image/png", size: 9)])))
            #expect(try await b.inbox().text.hasPrefix("[I sent a picture from the phone. Look here: \(b.home.inbox.path)/"))
            await b.service.passAside("Run the tests.", session: "s1", isTalk: true)
            #expect(try await b.inbox().text == "[Said on the phone] Run the tests.")
        }
        await english {
            #expect(PhoneVideo(path: "/v.mp4", seconds: 4, sheets: ["/1.jpg", "/2.jpg"]).words
                == "[I sent a 4-second video from the phone. Frames from the video, in order: /1.jpg, /2.jpg. The video itself: /v.mp4]")
            #expect(PhoneVideo(path: "/v.mp4", seconds: 300, sheets: []).words == "[I sent a 5-minute video from the phone. The video itself: /v.mp4]")
            #expect(PhoneVideo(path: "/v.mp4", seconds: 8, sheets: []).words.hasPrefix("[I sent an 8-second video"))
        }
    }

    /// The tests of the plugin read these texts from its test/notes.ts. `ERA_UPDATE=1` writes that file anew.
    @Test func thePluginIsTestedWithTheseNotes() async throws {
        var all: [String: [String: String]] = [:]
        for l in Language.allCases {
            all[l.rawValue] = try await Language.$override.withValue(l) {
                let b = try await Bench { $0.readVoice = { _, _, _, _ in "OK." } }
                try await b.online()
                func arrives(_ m: ChatMessage) async throws -> String {
                    b.link.phone(.chat(m))
                    return try await b.inbox().text.replacing(try Regex("\(b.home.inbox.path)/[-0-9a-f]+")) { _ in "/phone" }
                }
                func pictures(_ n: Int) async throws -> [EraCore.Attachment] {
                    let code = try #require(QRCode.modules("test")), png = try #require(QRCode.png(code))
                    var out: [EraCore.Attachment] = []
                    for i in 1...n { out.append(EraCore.Attachment(id: await b.link.put(png), number: i, name: "a.png", mime: "image/png", size: 9)) }
                    return out
                }
                func user(_ quoted: ChatMessage.Author? = nil, _ files: [EraCore.Attachment] = [], voice: VoiceNote? = nil) -> ChatMessage {
                    ChatMessage(sessionId: "s1", author: .user, text: voice == nil ? "OK." : "", attachments: files, quote: quoted.map { Quote(messageId: "x", author: $0, text: "Hm.") }, voice: voice)
                }
                let sound = EraCore.Attachment(id: await b.link.put(Data("m4a".utf8)), number: 1, name: "a.m4a", mime: VoiceNote.mime, size: 3)
                return [
                    "said": Service.asideMark + "OK.", "voice": try await arrives(user(nil, [sound], voice: VoiceNote(durationMs: 2_000, levels: [5]))),
                    "reply": try await arrives(user(.agent)), "addition": try await arrives(user(.user)),
                    "picture": try await arrives(user(nil, pictures(1))), "pictures": try await arrives(user(nil, pictures(2))),
                    "video": PhoneVideo(path: "/v.mp4", seconds: 11, sheets: ["/1.jpg", "/2.jpg"]).words, "longVideo": PhoneVideo(path: "/v.mp4", seconds: 300, sheets: []).words,
                    "approved": "OK. " + ApprovalNote.confirmed(["Hm."]), "partly": "OK. " + ApprovalNote.partly, "refused": "OK. " + ApprovalNote.refused(["Hm."]),
                    "guidance": "OK. " + ApprovalNote.text, "undecided": "OK. " + ApprovalNote.undecided, "unclear": "OK. " + ApprovalNote.unclear,
                    "now": ActivityText.now,
                ]
            }
        }
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let text = "/** The texts of the service, written by its test `thePluginIsTestedWithTheseNotes` (core/Tests/EraServiceTests/LanguageTests.swift). */\nexport const NOTES = \(String(decoding: try e.encode(all), as: UTF8.self))\n"
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../plugin/test/notes.ts").standardizedFileURL
        if ProcessInfo.processInfo.environment["ERA_UPDATE"] != nil { try Data(text.utf8).write(to: file) }
        #expect(try String(contentsOf: file, encoding: .utf8) == text, "Run it once with ERA_UPDATE=1, then the tests of the plugin")
    }

    /// The phone may change its language while words wait.
    @Test func whatWasWrittenBeforeAChangeIsKnownInBothLanguages() async throws {
        for (then, now) in [(Language.tr, Language.en), (.en, .tr)] {
            let mark = Language.$override.withValue(then) { Service.asideMark }, waits = Language.$override.withValue(then) { RequestTexts.waits }
            try await Language.$override.withValue(now) {
                let b = try await Bench()
                await b.service.couldNotPass(mark + "Test.", session: "s1")
                let text = try await eventually { await b.link.chats.last { $0.author == .system } }.text
                #expect(text.contains("“Test.”"), "\(text)")
                #expect(RequestTexts.isWaits(waits))
            }
        }
        #expect(RequestTexts.withoutNotes("Test. [Onay yalnızca okunan işlem içindir; x.]") == "Test.")
    }

    /// The words of a note may change. Then nobody may see it as something that the user said.
    @Test func everyNoteStaysHidden() {
        for l in Language.allCases {
            let notes = Language.$override.withValue(l) { [ApprovalNote.text, ApprovalNote.confirmed(["A."]), ApprovalNote.partly, ApprovalNote.refused(["B."]), ApprovalNote.undecided, ApprovalNote.unclear] }
            for n in notes { #expect(RequestTexts.withoutNotes("Test. " + n) == "Test.", "\(n)") }
        }
    }

    @Test func theLineThatSaysWhatClaudeDoes() async {
        await english {
            for words in ["Run the tests", "Find what makes the tests fail", "Building the app", "Look at the 3 newest messages", "Thinking", "Check the \"Save\" button (again)"] {
                #expect(ActivityText.clean("Right now: " + words, tool: "Bash") == "Right now: " + words)
            }
            for words in ["git push origin main", "rm -rf dist", "npm test", "kill 4312", "psql prod", "make install", "Install", "Open secrets.env", "Change the password to hunter2", "Deploy with --force", "Open src/index.ts",
                          "Raise MAX_SIZE", "Try the API key", "Use sk1234567890abcd to log in", "Run git push", "Connect to localhost"] {
                #expect(ActivityText.clean("Right now: " + words, tool: "Bash") == "Running a command", "\(words)")
                #expect(ActivityText.clean(words, tool: nil) == "Working", "\(words)")
            }
            for tool in ["Read", "Edit", "WebFetch", "Agent", "Bash", "x"] { #expect(ActivityText.clean(ActivityText.general(tool), tool: nil) == ActivityText.general(tool)) }
            // From a session that began in Turkish.
            #expect(ActivityText.clean("Şu an: Testleri çalıştırıyor", tool: "Bash") == "Şu an: Testleri çalıştırıyor")
        }
    }

    // MARK: Lists, times, the command

    @Test func attachmentsInAList() async {
        func list(_ mimes: String...) -> String { mimes.map { EraCore.Attachment(id: "a", number: 1, name: "report.pdf", mime: $0, size: 1) }.summary }
        await english {
            #expect(list("image/png") == "Photo" && list("image/png", "image/jpeg") == "2 photos" && list("video/mp4", "video/mp4") == "2 videos")
            #expect(list("audio/mp4") == "Audio" && list("application/pdf") == "report.pdf" && list("application/pdf", "image/png") == "2 files")
        }
        Language.$override.withValue(.tr) { #expect(list("image/png", "image/png") == "2 fotoğraf" && list("audio/mp4", "audio/mp4") == "2 ses kaydı" && list("video/mp4", "video/mp4") == "2 video") }
    }

    @Test func theCommandInEnglish() async throws {
        try await english {
            #expect(CLI.help.contains("Usage: era <command>") && CLI.commandHelp["call"]?.contains("Exit code: 0 approved") == true)
            #expect(throws: EraFailure("Unknown option: --x. For help: era help")) { try Options(["--x"]) }
            #expect(Terminal.ago(0, now: 86_400_000) == "1 day ago" && Terminal.ago(0, now: 200_000_000) == "2 days ago" && Terminal.size(1_620_000_000) == "1.62 GB")
            #expect(Setup.Meter().line(800_000_000, 1_600_000_000) == "████████████░░░░░░░░░░░░ 50%  800 MB / 1.60 GB")
            let b = try await Bench()
            #expect(CLI.text(await b.service.status(), now: b.clock.now).hasPrefix("Service    running\nRelay      connected\nPhone      Test iPhone, connected\nPush       ready"))
        }
    }

    /// Somebody who found this on GitHub: what is missing, and the command that helps.
    @Test func theDoctorNamesTheCommandThatHelps() async throws {
        let home = try tempHome(), claude = home.root.appendingPathComponent("claude")
        try SafeFile.write(Data("#!/bin/sh\nexit 1\n".utf8), to: claude, mode: 0o755)
        var c = EraConfig()
        c.claudePath = claude.path
        try SettingsStore(home: home).save(c)
        let found = await english { await Doctor(home: home).run() }
        func note(_ name: String) -> String { found.first { $0.name == name }?.note ?? "" }
        #expect(note("Service") == "not running. Start it: era install" && note("Relay") == "not set up. Run: era setup" && note("Whisper model") == "missing. Download it: era setup --download-model")
        #expect(note("Phone") == "can't tell while the service isn't running" && note("Claude").hasSuffix("not logged in. Run: claude auth login"))
        #expect(await Language.$override.withValue(.tr) { await Doctor(home: home).run() }.first?.note == "çalışmıyor. Başlat: era install")
    }

    @Test func thePluginLearnsTheLanguage() async throws {
        for l in Language.allCases {
            try await Language.$override.withValue(l) {
                let b = try await Bench()
                let reply = try await b.service.updateSession(id: "s1", cwd: "/tmp", name: nil, enabled: true, online: true)
                #expect(try JSONValue(encoding: reply)["language"] == .string(l.rawValue))
            }
        }
    }

    // MARK: Nothing is forgotten

    /// A Turkish text in the sources stands beside its English one: after `tr:`.
    @Test func everyTurkishTextHasAnEnglishOne() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources").standardizedFileURL
        var found: [String] = [], files = 0
        for folder in ["EraCore", "EraService", "era"] {
            for case let f as URL in try #require(FileManager.default.enumerator(at: sources.appendingPathComponent(folder), includingPropertiesForKeys: nil)) where f.pathExtension == "swift" && !TurkishTexts.isVoice(f.lastPathComponent) {
                files += 1
                found += TurkishTexts.alone(in: try String(contentsOf: f, encoding: .utf8)).filter { !TurkishTexts.isAllowed($0, in: f.lastPathComponent) }.map { "\(f.lastPathComponent): \($0)" }
            }
        }
        #expect(files > 40 && found.isEmpty, "\(found.joined(separator: "\n"))")
    }

    @Test func theSearchFindsWhatIsAlone() {
        #expect(TurkishTexts.alone(in: #"let a = tx("Yes", tr: "Evet, \(b ? "çok" : "az") oldu"), c = "Dosya yok" // "Kapalı""#) == ["Dosya yok"])
        #expect(TurkishTexts.alone(in: #"f(tr: "Açık", "Kapalı"); g("\(tx("Go", tr: "Başla")) now")"#) == ["Kapalı"])
        #expect(TurkishTexts.alone(in: "tx(\"\"\"\n  Hi\n  \"\"\", tr: \"\"\"\n  Şimdi\n  \"\"\"); x = \"\"\"\n Şimdi\n \"\"\"").count == 1)
    }
}

/// String literals that are Turkish and not in an argument called `tr`.
private enum TurkishTexts {
    /// Words that are looked for, not said, and data that keeps its form.
    private static let allowed: [String: [String]] = [
        "Redactor.swift": ["parola|şifre"],
        "SpeechText.swift": ["doç", "örn"],
        "ActivityText.swift": ["İ", "[çğıöşüâîû]", "parola|[sş]ifre"],
        "RequestTexts.swift": ["(Kullanıcının kendi sözleri"],
        "ClaudeDesktop.swift": ["ı"],
        "Terminal.swift": ["evet"], "HandedFile.swift": ["dosya-"], "Service.swift": ["yerel:"],
        "SimulatorReading.swift": ["şifre"], "CLI.swift": ["deneme"], "ProjectMap.swift": ["let|var|val"],
    ]
    /// What the voices are called, and what they say.
    static func isVoice(_ file: String) -> Bool { ["VoiceModel.swift", "VoiceWorker.swift", "VoiceWorkerScript.swift", "Manner.swift"].contains(file) }
    static func isAllowed(_ text: String, in file: String) -> Bool { allowed[file]?.contains { text == $0 || $0.count > 2 && text.contains($0) } == true }

    private static let looks = try! NSRegularExpression(pattern: #"[çğışöüÇĞİŞÖÜ]|\b(yok|var|evet|dosya|sohbet|mesaj|cevap|soru|komut|servis|telefon|bildirim|anahtar|sesli|hata|sonra|yeniden|yerel|deneme)[a-z]*\b"#, options: [.caseInsensitive])
    private static func isTurkish(_ s: String) -> Bool { looks.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }

    static func alone(in source: String) -> [String] {
        let c = Array(source)
        var out: [String] = [], i = 0
        func has(_ s: String) -> Bool { c[i...].starts(with: s) }
        /// Until the parenthesis that closes, or the end of the file.
        func code(_ isTranslated: Bool) {
            var isTr = [isTranslated], word = ""
            while i < c.count {
                if has("//") { while i < c.count, c[i] != "\n" { i += 1 }; continue }
                if has("/*") { while i < c.count, !has("*/") { i += 1 }; i += 2; continue }
                if c[i] == "\"" || c[i] == "#" && (has("#\"") || has("##\"")) { literal(isTr.last!); word = ""; continue }
                switch c[i] {
                case "(", "[", "{": isTr.append(isTr.last!)
                case ")", "]", "}":
                    isTr.removeLast()
                    if isTr.isEmpty { return }
                case ",": isTr[isTr.count - 1] = isTr.count > 1 && isTr[isTr.count - 2]
                case ":" where word == "tr": isTr[isTr.count - 1] = true
                default: break
                }
                if c[i].isLetter || c[i].isNumber { word.append(c[i]) } else { word = "" }
                i += 1
            }
        }
        func literal(_ isTranslated: Bool) {
            var marks = ""
            while c[i] == "#" { marks.append("#"); i += 1 }
            let quote = has("\"\"\"") ? "\"\"\"" : "\"", end = quote + marks, escape = "\\" + marks
            i += quote.count
            var text = ""
            while i < c.count, !has(end) {
                if has(escape + "(") { i += escape.count + 1; code(isTranslated); i += 1; continue }
                if has(escape) { i += escape.count + 1; text.append(" "); continue }
                text.append(c[i]); i += 1
            }
            i += end.count
            if !isTranslated, isTurkish(text) { out.append(text) }
        }
        code(false)
        return out
    }
}
