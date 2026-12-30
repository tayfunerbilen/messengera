import EraCore
import Foundation
import MediaPlayer
import Testing
@testable import EraMessenger

private func file(_ name: String, _ mime: String, id: String = UUID().uuidString.lowercased(), size: Int = 1_240_000, ms: Int? = nil, poster: String? = nil) -> EraCore.Attachment {
    EraCore.Attachment(id: id, number: 1, name: name, mime: mime, size: size, durationMs: ms, poster: poster)
}

@Suite struct AttachmentWordsTests {
    let photo = file("a.png", "image/png"), video = file("film.mp4", "video/mp4", ms: 42_000, poster: "p"), sound = file("ezgi.mp3", "audio/mpeg", ms: 74_000), paper = file("rapor.pdf", "application/pdf")

    /// The name comes from the Mac.
    @Test(arguments: [
        ("rapor.pdf", "rapor.pdf"), ("../../gizli.pdf", "gizli.pdf"), ("C:\\Belgeler\\plan.pdf", "plan.pdf"), ("/tmp/", "tmp"), ("..", "Dosya"), ("", "Dosya"), ("  ", "Dosya"),
        ("iki\nsatır\u{0}.pdf", "ikisatır.pdf"), ("fatura\u{202E}fdp.exe", "faturafdp.exe"), ("aile 👨‍👩‍👧.pdf", "aile 👨‍👩‍👧.pdf"),
        ("ekran-kaydi-2026-12-30T09:41:07.mp4", "ekran-kaydi-2026-12-30T09-41-07.mp4"), ("Rapor 12:05:2027.pdf", "Rapor 12-05-2027.pdf"),
    ]) func aTitleHasNoPathAndNoHiddenSigns(name: String, title: String) {
        #expect(file(name, "application/pdf").title == title)
    }

    @Test func aCopyHasTheExtensionThatPlayersLookFor() {
        #expect(file("film", "video/mp4").fileName == "film.mp4")
        #expect(file("film.mov", "video/mp4").fileName == "film.mp4", "the Mac has converted it")
        #expect(file("kayıt.wav", "audio/mp4").fileName == "kayıt.m4a")
        #expect(file("kayıt.m4a", "audio/mp4").fileName == "kayıt.m4a")
        #expect(file("foto.JPG", "image/jpeg").fileName == "foto.JPG")
        #expect(file("Makefile", "application/octet-stream").fileName.hasPrefix("Makefile"))
        #expect(file("betik.swift", "text/plain").fileName == "betik.swift", "a document keeps its own")
        #expect(file(".env", "text/plain").fileName.hasPrefix("Dosya.env"))
        let long = file(String(repeating: "ğ", count: 400) + ".pdf", "application/pdf").fileName
        #expect(long.utf8.count <= 255 && long.hasSuffix(".pdf"))
    }

    @Test func aRowSaysTypeAndSize() {
        #expect(paper.details == "PDF · 1,2 MB")
        #expect(file("indir.zip", "application/zip", size: 48_000).details == "ZIP · 48 kB")
    }

    @Test func everyKindHasItsWordAndItsSign() {
        #expect([photo, video, sound, paper].map(\.word) == ["Fotoğraf", "Video", "Ses kaydı", "Dosya"])
        #expect([photo, video, sound].map(\.symbol) == ["camera.fill", "video.fill", "music.note"])
        #expect(file("a.xlsx", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet").symbol == "tablecells.fill")
        #expect(file("a.zip", "application/zip").symbol == "archivebox.fill")
        #expect(file("a.bilinmez", "application/octet-stream").symbol == "doc.fill")
        #expect([photo].symbol == "camera.fill" && [photo, video].symbol == "paperclip" && [paper].symbol == "doc.fill" && [paper, paper].symbol == "doc.on.doc.fill" && [EraCore.Attachment]().symbol == nil)
        #expect([video, video].word == "video" && [video, paper].word == "dosya")
        #expect([photo, video, sound, paper].map(\.picture) == [photo.id, "p", nil, nil])
        #expect(video.text(for: .gone) == "Videonun süresi dolmuş" && sound.text(for: .offline) == "Ses kaydı indirilemedi")
    }

    @Test func voiceOverSaysThePlaceAndTheLength() {
        #expect([photo, video].spoken(0) == "Fotoğraf 1 / 2")
        #expect([photo, video].spoken(1) == "Video 2 / 2, 42 saniye")
        #expect(EraCore.Attachment.spoken(3905) == "1 saat 5 dakika 5 saniye")
        #expect(CallTime.clock(3905) == "1:05:05" && CallTime.clock(74) == "1:14")
    }

    @Test func aMessageWithoutWordsSaysWhatIsInIt() {
        func message(_ text: String, _ files: [EraCore.Attachment], by author: ChatMessage.Author = .agent) -> ChatMessage {
            ChatMessage(id: "1", sessionId: "s", author: author, text: text, attachments: files, createdAt: 1)
        }
        for (files, text, symbol) in [([video], "Video", "video.fill"), ([video, video], "2 video", "video.fill"), ([sound], "Ses kaydı", "music.note"),
                                      ([paper], "rapor.pdf", "doc.fill"), ([paper, paper], "2 dosya", "doc.on.doc.fill"), ([photo, video, paper], "3 dosya", "paperclip")] {
            #expect(message("", files).summary == text)
            let preview = ChatPreview(message("", files))
            #expect(preview.text == text && preview.symbol == symbol && preview.kind == .files(word: files.word))
        }
        #expect(message("", [file("../x/plan.pdf", "application/pdf")]).summary == "plan.pdf")
        #expect(message("**Bitti**", [video]).summary == "Bitti")
        #expect(ChatPreview(message("Bak", [photo], by: .user)).symbol == "camera.fill")
    }
}

@MainActor @Suite struct FileSearchTests {
    @Test func filesAreFoundByTheirNames() async {
        var state = ChatState()
        state.apply(.session(SessionInfo(id: "s", name: "Film", project: "", isEnabled: true, isOnline: true)))
        state.add(ChatMessage(id: "1", sessionId: "s", author: .agent, text: "", attachments: [file("tanitim-senaryosu.pdf", "application/pdf")], createdAt: 1))
        state.add(ChatMessage(id: "2", sessionId: "s", author: .agent, text: "Senaryosu burada", attachments: [file("x.pdf", "application/pdf")], createdAt: 2))
        state.add(ChatMessage(id: "3", sessionId: "s", author: .agent, text: "", attachments: [file("senaryosu.png", "image/png")], createdAt: 3))
        let store = ChatStore(url: nil)
        store.update { [state] in $0 = state }
        let hits = await store.search("senaryosu").messages
        #expect(hits.map(\.id) == ["2", "1"], "the names of pictures are nowhere on the screen")
        #expect(hits.last?.symbol == "doc.richtext.fill" && hits.last?.text.contains("senaryosu.pdf") == true)
        #expect(hits.first?.symbol == nil)
    }
}

@Suite struct FileStoreTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private func names() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)).subtracting(["outgoing"]) }

    @Test func playersGetTheBytesUnderAName() async throws {
        let store = ImageStore(folder: folder) { _ in Data([1, 2, 3]) }, film = file("film.mov", "video/mp4")
        let url = try await store.file(film)
        #expect(url.lastPathComponent == "film.mp4" && url.deletingLastPathComponent().lastPathComponent == film.id)
        #expect(try Data(contentsOf: url) == Data([1, 2, 3]))
        #expect(try await store.file(film) == url)
    }

    @Test func theStillOfAVideoStaysAndWhatBelongsToNothingGoes() async throws {
        let store = ImageStore(folder: folder) { _ in Data([1]) }
        let film = file("film.mp4", "video/mp4", poster: UUID().uuidString.lowercased()), old = file("eski.pdf", "application/pdf")
        await store.prefetch(film.blobs + old.blobs)
        #expect(try names() == Set(film.blobs + old.blobs))
        await store.sweep(keeping: Set(film.blobs))
        #expect(try names().count == 3, "its message may be on its way")
        await store.sweep(keeping: Set(film.blobs), olderThan: -1)
        #expect(try names() == Set(film.blobs))
        await store.remove(film.blobs + ["../outgoing"])
        #expect(try names().isEmpty && FileManager.default.fileExists(atPath: folder.appending(path: "outgoing").path))
    }
}

/// With those of the voice messages, because the sound of the phone is one for all.
extension VoiceMessageTests {
    private func wait(_ isDone: () -> Bool) async throws { for _ in 0..<250 where !isDone() { try await Task.sleep(for: .milliseconds(20)) } }

    private func movie(_ seconds: Double) async throws -> URL {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mp4")
        try await Demo.movie(seconds: seconds).write(to: url)
        return url
    }

    @Test func aVideoGoesOnWhereItWasLeft() async throws {
        SoundSession.isInCall = { false }
        let v = VideoPlayer(), url = try await movie(4)
        v.start("a") { url }
        #expect(v.isLoading("a") && !v.isPlaying)
        try await wait { v.seconds > 0.4 }
        #expect(v.isPlaying && SoundSession.user === v && abs(v.length - 4) < 0.3)
        v.toggle()
        try await wait { !v.isPlaying }
        #expect(!v.isPlaying && v.current == "a")
        await v.seek(to: 2)
        v.stop()
        #expect(v.current == nil && v.player == nil)
        try await wait { SoundSession.user == nil }
        #expect(SoundSession.user == nil)
        v.start("a") { url }
        try await wait { v.player != nil }
        #expect(v.seconds > 1.9)
        // A voice message takes the sound.
        let voice = VoicePlayer(), sound = Wav.encode([Int16](repeating: 0, count: 5 * Wav.rate)[...])
        voice.toggle("b") { sound }
        try await wait { v.current == nil && voice.isPlaying("b") }
        #expect(v.current == nil && voice.isPlaying("b"))
        voice.stop()
    }

    @Test func aVideoThatEndsStartsAnewTheNextTime() async throws {
        SoundSession.isInCall = { false }
        let v = VideoPlayer(), url = try await movie(1)
        v.start("a") { url }
        try await wait { v.player != nil }
        try await wait { v.current == nil }
        #expect(v.current == nil && v.failed == nil)
        v.start("a") { url }
        try await wait { v.player != nil }
        #expect(v.seconds < 0.8)
        v.stop()
    }

    @Test func aVideoThatCannotBeShownSaysWhy() async throws {
        SoundSession.isInCall = { false }
        let v = VideoPlayer(), broken = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mp4")
        v.start("a") { throw ImageStore.Failure.gone }
        try await wait { v.failed != nil }
        #expect(v.failed?.id == "a" && v.failed?.why == .gone && v.current == nil)
        try Data([1, 2, 3]).write(to: broken)
        v.start("b") { broken }
        #expect(v.failed == nil)
        try await wait { v.failed != nil }
        #expect(v.failed?.id == "b" && v.failed?.why == .unreadable && v.current == nil)
    }

    @Test func noVideoDuringACall() async throws {
        let v = VideoPlayer(), gate = Gate(), url = try await movie(1)
        SoundSession.isInCall = { true }
        defer { SoundSession.isInCall = { false } }
        v.start("a") { url }
        #expect(v.current == nil)
        // The call comes while it is loading.
        SoundSession.isInCall = { false }
        v.start("a") { await gate.wait(); return url }
        SoundSession.isInCall = { true }
        await gate.open()
        try await wait { v.current == nil }
        #expect(v.current == nil && v.player == nil && v.failed == nil)
    }

    @Test func aCallEndsTheVideo() async throws {
        SoundSession.isInCall = { false }
        var state = ChatState()
        state.apply(.session(SessionInfo(id: "s", name: "Film", project: "", isEnabled: true, isOnline: true)))
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, demo: state, permissions: Permissions(microphone: .granted)), url = try await movie(4)
        m.video.start("a") { url }
        try await wait { m.video.player != nil }
        #expect(m.video.isPlaying)
        m.call("s")
        #expect(m.calls.call != nil && m.video.current == nil)
        m.calls.hangUp()
    }

    // MARK: Sounds that Claude sent

    private nonisolated static let sound = Wav.encode([Int16](repeating: 0, count: 20 * Wav.rate)[...])

    @Test func aSongGoesOnBehindTheLockAndASpokenMessageDoesNot() async throws {
        SoundSession.isInCall = { false }
        var state = ChatState()
        for id in ["s", "t"] { state.apply(.session(SessionInfo(id: id, name: id, project: "", isEnabled: true, isOnline: true))) }
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, demo: state), p = m.player
        m.becameActive()
        m.chat = "s"
        p.toggle("song", title: "ezgi.mp3") { Self.sound }
        try await wait { SoundSession.user === p && p.isPlaying("song") && MPNowPlayingInfoCenter.default().nowPlayingInfo != nil }
        #expect(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == "ezgi.mp3")
        m.enteredBackground()
        #expect(p.isPlaying("song"))
        m.becameActive()
        #expect(p.isPlaying("song"), "coming back is no reason to stop either")
        m.chat = "t"
        #expect(p.playing == nil && MPNowPlayingInfoCenter.default().nowPlayingInfo == nil)

        p.toggle("song", title: "ezgi.mp3") { Self.sound }
        try await wait { p.isPlaying("song") }
        p.toggle("song", title: "ezgi.mp3") { Self.sound }
        m.enteredBackground()
        #expect(p.playing == nil, "it stood still already")
        m.becameActive()

        p.toggle("words") { Self.sound }
        try await wait { SoundSession.user === p && p.isPlaying("words") }
        #expect(MPNowPlayingInfoCenter.default().nowPlayingInfo == nil)
        m.enteredBackground()
        #expect(p.playing == nil)
    }

    @Test func aSpeedForSpeechDoesNotChangeMusic() {
        let p = VoicePlayer()
        p.nextRate("words", isFile: false)
        #expect(p.rate("others", isFile: false) == 1.5 && p.rate("song", isFile: true) == 1)
        p.nextRate("song", isFile: true)
        p.nextRate("song", isFile: true)
        #expect(p.rate("song", isFile: true) == 2 && p.rate("song 2", isFile: true) == 1 && p.rate("words", isFile: false) == 1.5)
        for _ in 0..<2 { p.nextRate("words", isFile: false) }
    }

    @Test func onlyTheViewerTurnsAndNeverBelowACall() {
        let m = AppModel(audio: ScriptedAudio(), useCallKit: false, demo: ChatState())
        #expect(!m.canTurn)
        m.isViewerOpen = true
        #expect(m.canTurn)
        m.calls.show(CallMachine.Active(ring: CallRing(callId: "c", requestId: "", sessionId: "s", callerName: "s", hasImages: false, expiresAt: .max), uuid: UUID()), levels: [], route: .earpiece)
        m.isCallShown = true
        #expect(!m.canTurn)
        m.isCallShown = false
        #expect(m.canTurn)
    }
}
