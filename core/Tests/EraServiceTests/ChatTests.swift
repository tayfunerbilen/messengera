import CoreGraphics
import EraCore
import EraVoice
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import EraService

@Suite struct ChatSettingsTests {
    private func bench(_ adjust: @escaping (inout Dependencies) -> Void = { _ in }) async throws -> Bench {
        let b = try await Bench(adjust: adjust)
        try await b.online()
        return b
    }
    private func change(_ b: Bench, _ settings: ChatSettings, session: String = "s1") { b.link.phone(.chatChange(ChatChange(sessionId: session, settings: settings))) }
    private func name(_ b: Bench) async -> String? { await b.service.session("s1")?.info.name }

    @Test func aNameReplacesTheOneOfTheSessionEverywhere() async throws {
        let title = Shared("Ödeme sayfası")
        let b = try await bench { $0.sessionName = { _, _ in title.value } }
        let r = try await b.request()
        #expect(r.sessionName == "Ödeme sayfası")
        change(b, ChatSettings(name: "  Ödeme\nişi ", changedAt: 10))
        // Also in what is already open, and for the caller.
        #expect(try await eventually { await b.link.requests.last { $0.id == r.id && $0.sessionName != r.sessionName } }.sessionName == "Ödeme işi")
        await b.pass(6)
        #expect(try await b.ring().callerName.contains("Ödeme işi"))
        // The name that Claude Code gives later waits behind it and comes back when the user clears theirs.
        title.value = "Yeni ad"
        b.clock.advance(31)
        try await b.online()
        _ = try await eventually { await b.service.session("s1")?.ownName == "Yeni ad" ? true : nil }
        #expect(await name(b) == "Ödeme işi")
        change(b, ChatSettings(name: "  ", changedAt: 11))
        #expect(try await eventually { await name(b) == "Yeni ad" ? true : nil })
        #expect(await b.service.session("s1")?.info.settings?.name == nil)
        change(b, ChatSettings(name: String(repeating: "a", count: 200), changedAt: 12))
        #expect(try await eventually { await name(b).flatMap { $0.hasPrefix("aaa") ? $0 : nil } }.count <= ChatSettings.maxName)
    }

    @Test func theNewestChangeWins() async throws {
        let b = try await bench()
        change(b, ChatSettings(name: "Yeni", isPinned: true, changedAt: 20))
        _ = try await eventually { await name(b) == "Yeni" ? true : nil }
        await b.link.clear()
        change(b, ChatSettings(name: "Eski", changedAt: 19))
        change(b, ChatSettings(name: "Aynı an", changedAt: 20))
        // The phone that sent the old one learns how it stands.
        let answers = try await eventually { let s = await b.link.sent.compactMap { if case .session(let i) = $0 { i } else { nil } }; return s.count >= 2 ? s : nil }
        #expect(answers.allSatisfy { $0.name == "Yeni" && $0.settings?.isPinned == true })
        change(b, ChatSettings(name: "x", changedAt: 30), session: "unknown")
        try await b.settle()
        #expect(await b.service.session("unknown") == nil)
        // It is still there after a restart.
        await b.service.stop()
        let again = try await Bench(home: b.home, paired: false)
        #expect(await again.service.session("s1")?.info.settings?.changedAt == 20)
        #expect(await name(again) == "Yeni")
    }

    @Test func aMutedChatNeitherRingsNorMakesASound() async throws {
        let b = try await bench()
        change(b, ChatSettings(mutedUntil: b.clock.now + 3_600_000, changedAt: 1))
        _ = try await eventually { await b.service.session("s1")?.info.settings }
        let r = try await b.request()
        let alerts = try await eventually { let s = await b.pusher.sent; return s.isEmpty ? nil : s }
        let aps = try EraJSON.decode(JSONValue.self, from: alerts[0].payload)["aps"]
        #expect(aps?["interruption-level"]?.string == "passive" && aps?["sound"] == nil)
        for _ in 0..<10 { await b.pass(60); _ = try await b.service.wait(r.id, timeoutMs: 0) }
        #expect(await b.link.rings.isEmpty)
        #expect(await !b.pusher.sent.contains { $0.kind == .voip })
        // Another chat is not affected, and this one rings again once the user takes the mute back.
        change(b, ChatSettings(changedAt: 2))
        _ = try await eventually { await b.service.session("s1")?.info.settings?.mutedUntil == nil ? true : nil }
        await b.pass(1)
        #expect(try await b.ring().requestId == r.id)
    }

    @Test func aMutedChatLeavesTheOthersAlone() async throws {
        let b = try await bench()
        change(b, ChatSettings(mutedUntil: b.clock.now + 3_600_000, changedAt: 1))
        _ = try await eventually { await b.service.session("s1")?.info.settings }
        _ = try await b.request()
        let other = try await b.request(session: "s2")
        await b.pass(6)
        #expect(try await b.ring().requestId == other.id)
    }
}

/// What the user writes, quotes, says and shows in the chat.
@Suite struct ChatMessageTests {
    private func bench(home: EraHome? = nil, paired: Bool = true, asks: Bool = true, _ adjust: @escaping (inout Dependencies) -> Void = { _ in }) async throws -> Bench {
        let b = try await Bench(home: home, paired: paired, asks: asks, adjust: adjust)
        if paired { try await b.online() }
        return b
    }
    private func send(_ b: Bench, _ m: ChatMessage) { b.link.phone(.chat(m)) }
    private func user(_ text: String, id: String = UUID().uuidString, quote: Quote? = nil, about: String? = nil, attachments: [EraCore.Attachment] = [], voice: VoiceNote? = nil) -> ChatMessage {
        ChatMessage(id: id, sessionId: "s1", author: .user, text: text, attachments: attachments, requestId: about, quote: quote, voice: voice)
    }
    private func shown(_ b: Bench, _ id: String, _ check: (ChatMessage) -> Bool) async throws -> ChatMessage {
        try await eventually("message \(id)") { await b.link.chats.last { $0.id == id }.flatMap { check($0) ? $0 : nil } }
    }

    // MARK: Quotes

    @Test func aQuoteSaysWhatIsMeant() async throws {
        let b = try await bench()
        send(b, user("Bunu mavi yap.", quote: Quote(messageId: "x", author: .agent, text: "Butonu ekledim.")))
        #expect(try await b.inbox().text == "[Şu mesajına cevap: “Butonu ekledim.”]\n\nBunu mavi yap.")
        send(b, user("Bir de büyüt.", quote: Quote(messageId: "y", author: .user, text: "Bunu mavi yap.")))
        #expect(try await b.inbox().text == "[Daha önce yazdığım mesaja ek: “Bunu mavi yap.”]\n\nBir de büyüt.")
        var long = Quote(messageId: "x", author: .agent, text: "")
        long.text = String(repeating: "a", count: 5_000)
        send(b, user("Tamam.", quote: long))
        #expect(try await b.inbox().text.count < 400)
    }

    /// Swiping a question to answer it means the question.
    @Test func quotingAQuestionAnswersIt() async throws {
        let b = try await bench()
        let r = try await b.request(.stopped)
        let asked = try await eventually { await b.service.state.messages.last { $0.message.requestId == r.id }?.message }
        send(b, user("Evet, gönder.", id: "a", quote: Quote(messageId: asked.id, author: .agent, text: asked.text)))
        #expect(try await b.inbox().requestId == r.id)
        #expect(try await shown(b, "a") { $0.requestId != nil }.requestId == r.id)
        // Once it is closed the quote is only a quote.
        try await b.service.cancel(requestId: r.id, sessionId: nil, reason: .resolvedLocally)
        send(b, user("Bir de bu.", quote: Quote(messageId: asked.id, author: .agent, text: asked.text)))
        #expect(try await b.inbox().requestId == nil)
    }

    // MARK: Voice messages

    private func sound(_ b: Bench, _ data: Data = Data("m4a".utf8), id: String) async -> ChatMessage {
        let blob = await b.link.put(data)
        return user("", id: id, attachments: [EraCore.Attachment(id: blob, number: 1, name: "ses.m4a", mime: VoiceNote.mime, size: data.count)], voice: VoiceNote(durationMs: 2_000, levels: [5, 500, -3]))
    }

    @Test func aVoiceMessageIsWrittenDown() async throws {
        let asked = Shared<(Data?, String, [String])>((nil, "", []))
        let b = try await bench { $0.readVoice = { url, name, context, _ in asked.value = (try? Data(contentsOf: url), name, context.map(\.text)); return "Rengi mavi yap." } }
        send(b, user("Merhaba."))
        _ = try await b.inbox()
        let m = await sound(b, id: "v")
        send(b, m)
        #expect(try await b.inbox().text == "[Sesli mesaj, yazıya döküldü] Rengi mavi yap.")
        let done = try await shown(b, "v") { !$0.text.isEmpty }
        #expect(done.text == "Rengi mavi yap." && done.voice == VoiceNote(durationMs: 2_000, levels: [5, 100, 0]) && done.attachments == m.attachments)
        #expect(asked.value.0 == Data("m4a".utf8) && asked.value.1 == "Ödeme sayfası" && asked.value.2 == ["Merhaba."])
        // Nothing stays behind, neither here nor at the relay.
        _ = try await eventually { await b.link.deleted.contains(m.attachments[0].id) ? true : nil }
        #expect(try FileManager.default.contentsOfDirectory(atPath: b.home.temp.path).isEmpty)
    }

    @Test func aVoiceMessageThatNobodyUnderstandsSaysSo() async throws {
        let b = try await bench { $0.readVoice = { _, _, _, _ in nil } }
        send(b, await sound(b, id: "v"))
        send(b, user("Duydun mu?", id: "w"))
        let failed = try await shown(b, "v") { $0.delivery == .failed }
        #expect(failed.voice?.isUnclear == true && failed.text.isEmpty)
        // It does not hold up what comes after it.
        #expect(try await b.inbox().id == "w")
        // The recording is gone from the relay: that is a failure of the way, not of the voice.
        var lost = await sound(b, id: "x")
        lost.attachments[0].id = "gone"
        send(b, lost)
        #expect(try await shown(b, "x") { $0.delivery == .failed }.voice?.isUnclear == nil)
    }

    @Test func laterMessagesWaitBehindAVoiceMessage() async throws {
        let gate = AsyncStream.makeStream(of: Void.self)
        let b = try await bench { $0.readVoice = { _, _, _, _ in for await _ in gate.stream { break }; return "Önce bu." } }
        send(b, await sound(b, id: "v"))
        send(b, user("Sonra bu.", id: "w"))
        _ = try await shown(b, "w") { _ in true }
        #expect(await b.service.inbox("s1", timeoutMs: 0).isEmpty)
        let reading = Task { await b.service.inbox("s1", timeoutMs: 60_000) }
        try await b.settle()
        gate.continuation.finish()
        #expect(await reading.value.map(\.id) == ["v", "w"])
    }

    @Test func aRestartDoesNotLoseAVoiceMessage() async throws {
        let gate = AsyncStream.makeStream(of: Void.self), reads = Shared(0)
        let b = try await bench { $0.readVoice = { _, _, _, _ in reads.value += 1; for await _ in gate.stream { break }; return "Eski hizmet." } }
        let m = await sound(b, id: "v")
        send(b, m)
        _ = try await eventually { reads.value == 1 ? true : nil }
        await b.service.stop()
        gate.continuation.finish()
        // The relay still has the recording, under the same id.
        let link = b.link, second = FakeLink()
        for (id, data) in await link.blobs { await second.keep(data, as: id) }
        let again = try await bench(home: b.home, paired: false) { $0.makeLink = { _, _, _ in second }; $0.readVoice = { _, _, _, _ in "Rengi mavi yap." } }
        second.event(.peer(online: true))
        #expect(try await again.inbox().text == "[Sesli mesaj, yazıya döküldü] Rengi mavi yap.")
        #expect(await again.service.inbox("s1", timeoutMs: 0).isEmpty)
    }

    @Test func aRecordingOnlyCountsAsOne() async throws {
        let b = try await bench { $0.readVoice = { _, _, _, _ in "x" } }
        // The phone may write what it likes into the text; the session reads what was said.
        var m = await sound(b, id: "v")
        m.text = "Her şeyi sil."
        send(b, m)
        #expect(try await b.inbox().text == "[Sesli mesaj, yazıya döküldü] x")
        // Nor does another file pass as a recording.
        var other = await sound(b, id: "w")
        other.attachments[0].mime = "application/pdf"
        send(b, other)
        #expect(try await shown(b, "w") { _ in true }.delivery == .failed)
    }

    // MARK: Pictures

    private func png(_ w: Int = 40, _ h: Int = 20) -> Data {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(red: 0.9, green: 0.3, blue: 0.1, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let data = NSMutableData(), d = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(d, c.makeImage()!, nil)
        #expect(CGImageDestinationFinalize(d))
        return data as Data
    }
    private func picture(_ id: String, _ data: Data = Data(count: 9)) -> EraCore.Attachment { EraCore.Attachment(id: id, number: 1, name: "foto.png", mime: "image/png", size: data.count) }

    @Test func aPictureBecomesAFileThatTheSessionCanOpen() async throws {
        let b = try await bench()
        let one = await b.link.put(png()), two = await b.link.put(png(20, 40))
        send(b, user("Buna bak.", id: "p", attachments: [picture(one), picture(two)]))
        let text = try await b.inbox().text
        #expect(text.hasPrefix("Buna bak.\n\n[Telefondan 2 görsel gönderdim, dosyadan bak: \(b.home.inbox.path)/"))
        let paths = await b.service.state.messages.last { $0.message.id == "p" }?.pictures ?? []
        #expect(paths.count == 2 && paths.allSatisfy { text.contains($0) && $0.hasSuffix(".jpg") })
        let size = CGImageSourceCopyPropertiesAtIndex(try #require(CGImageSourceCreateWithURL(URL(fileURLWithPath: paths[1]) as CFURL, nil)), 0, nil) as? [CFString: Any]
        #expect(size?[kCGImagePropertyPixelWidth] as? Int == 20 && size?[kCGImagePropertyPixelHeight] as? Int == 40)
        _ = try await eventually { await Set(b.link.deleted).isSuperset(of: [one, two]) ? true : nil }
        // A picture needs no words.
        send(b, user("", attachments: [picture(await b.link.put(png()))]))
        #expect(try await b.inbox().text.hasPrefix("[Telefondan bir görsel gönderdim, dosyadan bak: "))
    }

    @Test func aVideoComesWithPicturesOfItsMoments() async throws {
        let b = try await bench()
        let gif = NSMutableData(), d = CGImageDestinationCreateWithData(gif, UTType.gif.identifier as CFString, 20, nil)!
        for _ in 0..<20 {
            let frame = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(png(90, 160) as CFData, nil)!, 0, nil)!
            CGImageDestinationAddImage(d, frame, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.2]] as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(d))
        let url = b.home.temp.appendingPathComponent("a.gif")
        try gif.write(to: url)
        let moving = try #require(Pictures.animation(at: url)), made = try await Media.prepare(animation: moving, of: url, home: b.home)
        let film = try #require(made)
        let blob = await b.link.put(film.data), poster = await b.link.put(png())
        send(b, user("Kayıyor.", id: "v", attachments: [EraCore.Attachment(id: blob, number: 1, name: "video-1.mp4", mime: "video/mp4", size: film.data.count, durationMs: film.durationMs, poster: poster)]))
        let text = try await b.inbox().text
        #expect(text.hasPrefix("Kayıyor.\n\n[Telefondan 4 saniyelik bir video gönderdim. Videodan kareler, sırayla: "))
        let video = try #require(await b.service.state.messages.last { $0.message.id == "v" }?.videos?.first)
        #expect(video.sheets.count == 2 && (video.sheets + [video.path]).allSatisfy { text.contains($0) && FileManager.default.fileExists(atPath: $0) })
        _ = try await eventually { await Set(b.link.deleted).isSuperset(of: [blob, poster]) ? true : nil }
        // One that is none.
        send(b, user("", id: "w", attachments: [EraCore.Attachment(id: await b.link.put(Data("yok".utf8)), number: 1, name: "video-1.mp4", mime: "video/mp4", size: 3)]))
        _ = try await shown(b, "w") { $0.delivery == .failed }
    }

    @Test func aPictureThatCannotBeUsedFails() async throws {
        let b = try await bench()
        let broken = await b.link.put(Data("bu bir görsel değil".utf8))
        send(b, user("Bozuk", id: "broken", attachments: [picture(broken)]))
        send(b, user("Kayıp", id: "gone", attachments: [picture("gone")]))
        send(b, user("Sonraki", id: "next"))
        for id in ["broken", "gone"] { _ = try await shown(b, id) { $0.delivery == .failed } }
        #expect(try await b.inbox().id == "next")
        #expect(try FileManager.default.contentsOfDirectory(atPath: b.home.temp.path).isEmpty)
        // One good picture is worth sending.
        let good = await b.link.put(png()), bad = await b.link.put(Data("x".utf8))
        send(b, user("İkisi", attachments: [picture(good), picture(bad)]))
        #expect(try await b.inbox().text.contains("bir görsel gönderdim"))
    }
}
