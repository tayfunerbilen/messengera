import AVFoundation
import EraCore
import EraVoice
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import EraService

/// Short sounds and videos, made when they are needed.
private struct Studio {
    let home: EraHome
    let dir: URL
    init(home: EraHome? = nil) throws { self.home = try home ?? tempHome(); dir = try tempHome().root }

    func file(_ name: String) -> URL { dir.appendingPathComponent(name) }
    @discardableResult
    func write(_ name: String, _ data: Data = Data("merhaba".utf8)) throws -> URL { try data.write(to: file(name)); return file(name) }

    @discardableResult
    func ffmpeg(_ name: String, _ args: String...) async throws -> URL {
        let made = await Tools.run(try #require(Tools.ffmpeg()), ["-nostdin", "-v", "error", "-y"] + args + [file(name).path], timeout: 60)
        #expect(made.status == 0, "\(String(decoding: made.err, as: UTF8.self))")
        return file(name)
    }
    static let picture = "testsrc2=s=320x180:r=25", tone = "sine=f=440:r=44100"
    @discardableResult
    func video(_ name: String, seconds: Double = 1, _ more: String...) async throws -> URL {
        let made = await Tools.run(try #require(Tools.ffmpeg()), ["-nostdin", "-v", "error", "-y", "-f", "lavfi", "-i", Self.picture, "-f", "lavfi", "-i", Self.tone, "-t", "\(seconds)"]
            + (more.isEmpty ? ["-pix_fmt", "yuv420p"] : more) + [file(name).path], timeout: 60)
        #expect(made.status == 0, "\(String(decoding: made.err, as: UTF8.self))")
        return file(name)
    }
    /// 16-bit mono WAV: silence, then a tone.
    @discardableResult
    func wave(_ name: String, seconds: Double = 2) throws -> URL {
        let rate = 16_000.0, format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let out = try AVAudioFile(forWriting: file(name), settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16])
        let n = AVAudioFrameCount(rate * seconds), b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n)!
        b.frameLength = n
        for i in 0..<Int(n) { b.floatChannelData![0][i] = i < Int(n) / 2 ? 0 : 0.5 * sin(Float(i) * 0.2) }
        try out.write(from: b)
        return file(name)
    }
    func gif(_ name: String, frames: Int, width: Int = 101, height: Int = 60) throws {
        let d = CGImageDestinationCreateWithURL(file(name) as CFURL, UTType.gif.identifier as CFString, frames, nil)!
        for i in 0..<frames {
            let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.setFillColor(red: 0.9, green: 0.2, blue: 0.1, alpha: 1); c.fill(CGRect(x: i * 5, y: 0, width: 20, height: height))
            CGImageDestinationAddImage(d, c.makeImage()!, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.2]] as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(d))
    }

    func take(_ names: String..., ffmpeg: String? = Tools.ffmpeg()) async throws -> (files: [LocalFile], refused: [RefusedFile]) {
        try await Attachments.take(paths: names, cwd: dir.path, home: home, ffmpeg: ffmpeg)
    }
    func one(_ name: String) async throws -> LocalFile {
        let (files, refused) = try await take(name)
        #expect(refused.isEmpty, "\(refused)")
        return try #require(files.first)
    }
    func data(_ f: String) throws -> Data { try Data(contentsOf: home.files.appendingPathComponent(f)) }
    /// The prepared file under a name that AVFoundation accepts.
    func open(_ f: LocalFile) async throws -> MediaSource {
        let copy = file("\(UUID().uuidString).\((f.name as NSString).pathExtension)")
        try data(f.file).write(to: copy)
        return try #require(await MediaSource(copy))
    }
    var isTidy: Bool { (try? FileManager.default.contentsOfDirectory(atPath: home.temp.path).isEmpty) ?? false }
}

/// The index stands before the content, so a player can start at once.
private func startsFast(_ d: Data) -> Bool {
    guard let index = d.range(of: Data("moov".utf8)), let content = d.range(of: Data("mdat".utf8)) else { return false }
    return index.lowerBound < content.lowerBound
}

private let hasFFmpeg = Tools.ffmpeg() != nil

@Suite struct SoundFileTests {
    @Test func aWaveBecomesAACWithItsWaveform() async throws {
        let s = try Studio()
        try s.wave("kayıt.wav")
        let f = try await s.one("kayıt.wav")
        #expect(f.name == "kayıt.m4a" && f.mime == "audio/mp4" && f.posterFile == nil && f.width == nil)
        #expect(abs((f.durationMs ?? 0) - 2_000) < 150)
        let levels = try #require(f.levels)
        #expect((1...60).contains(levels.count) && levels.allSatisfy((0...100).contains) && levels.first == 0 && (levels.last ?? 0) > 80, "\(levels)")
        #expect(try startsFast(s.data(f.file)) && s.isTidy)
        #expect(LocalFile(file: "", number: 1, name: f.name, mime: f.mime, size: 1, levels: levels, blobId: "b").attachment?.kind == .audio)
    }

    @Test(.enabled(if: hasFFmpeg)) func mp3AndM4aGoAsTheyAre() async throws {
        let s = try Studio()
        for (name, mime) in [("a.mp3", "audio/mpeg"), ("b.m4a", "audio/mp4")] {
            let made = try await s.ffmpeg(name, "-f", "lavfi", "-i", Studio.tone, "-t", "2")
            let f = try await s.one(name)
            #expect(f.name == name && f.mime == mime && abs((f.durationMs ?? 0) - 2_000) < 150 && f.levels?.isEmpty == false)
            #expect(try s.data(f.file) == Data(contentsOf: made))
        }
    }

    @Test(.enabled(if: hasFFmpeg)) func theOthersBecomeAAC() async throws {
        let s = try Studio()
        for (name, codec) in [("a.ogg", "libopus"), ("b.opus", "libopus"), ("c.flac", "flac"), ("d.aiff", "pcm_s16be"), ("e.aac", "aac"), ("f.m4a", "alac"), ("g.webm", "libopus"), ("h.wma", "wmav2")] {
            try await s.ffmpeg(name, "-f", "lavfi", "-i", Studio.tone, "-t", "1", "-c:a", codec)
            let f = try await s.one(name)
            #expect(f.name == (name as NSString).deletingPathExtension + ".m4a" && f.mime == "audio/mp4" && abs((f.durationMs ?? 0) - 1_000) < 200, "\(name)")
            #expect(try await s.open(f).passableSound == .m4a, "\(name)")
        }
        #expect(s.isTidy)
    }

    @Test func whatOnlyCallsItselfASoundIsRefused() async throws {
        let s = try Studio()
        let text = Data(String(repeating: "Bu bir ses değil. ", count: 500).utf8)
        try s.write("sahte.mp3", text)
        try s.write("sahte.m4a", text)
        try s.write("sahte.mp4", text)
        try s.write("etiket.mp3", Data("ID3".utf8) + text)
        let (files, refused) = try await s.take("sahte.mp3", "sahte.m4a", "sahte.mp4", "etiket.mp3")
        #expect(files.isEmpty && refused.map(\.file) == ["sahte.mp3", "sahte.m4a", "sahte.mp4", "etiket.mp3"], "\(files)")
        #expect(refused.allSatisfy { $0.reason.contains("açılamadı") })
        // The same without ffmpeg, which might have known better.
        #expect(try await s.take("sahte.mp3", ffmpeg: nil).refused.first?.reason.contains("brew install ffmpeg") == true)
    }

    @Test func everyPlanOfTheEncoderWorks() async throws {
        let s = try Studio()
        let source = try #require(await MediaSource(s.wave("a.wav", seconds: 1)))
        let desk = Media.Desk(folder: s.dir, end: .now + 60, limit: Attachments.maxOutput)
        for plan in SoundPlan.all {
            let out = desk.file("m4a")
            try await Transcoder.run(source, to: out, video: nil, sound: plan, desk: desk)
            #expect(Media.size(out) > 0, "\(plan)")
        }
        #expect(SoundPlan(bitrate: 140_000, channels: 1)?.bitrate == 96_000 && SoundPlan(bitrate: 10_000, channels: 2) == nil)
        // An hour and three quarters still fit.
        #expect(SoundPlan(bitrate: Int(Double(Attachments.maxOutput) * 8 * 0.95 / Media.maxSoundSeconds), channels: 2) != nil)
    }

    @Test func aLargeSoundIsMadeToFit() async throws {
        let s = try Studio()
        let long = try s.wave("uzun.wav", seconds: 40), limit = 150_000
        let made = try await Media.prepare(long, isVideo: false, mustEncode: false, home: s.home, ffmpeg: nil, limit: limit)
        #expect(made.data.count <= limit && abs((made.durationMs ?? 0) - 40_000) < 300)
    }
}

@Suite(.enabled(if: hasFFmpeg)) struct VideoFileTests {
    @Test func aFittingVideoKeepsItsPicture() async throws {
        let s = try Studio()
        // Without faststart, as ffmpeg and many programs write it.
        let source = try await s.video("tanıtım.mp4", seconds: 2)
        #expect(try !startsFast(Data(contentsOf: source)))
        let f = try await s.one("tanıtım.mp4")
        #expect(f.name == "tanıtım.mp4" && f.mime == "video/mp4" && f.width == 320 && f.height == 180 && abs((f.durationMs ?? 0) - 2_000) < 100 && f.levels == nil)
        #expect(try startsFast(s.data(f.file)))
        #expect(abs(f.size - Media.size(source)) < 4_000)
        let poster = try s.data(#require(f.posterFile))
        #expect(poster.starts(with: [0xFF, 0xD8]))
        let made = try await s.open(f)
        #expect(made.isVideoForPhone && made.sounds.count == 1)
        #expect(s.isTidy)
    }

    @Test func aTurnedVideoStandsUpright() async throws {
        let s = try Studio()
        try await s.video("düz.mov", seconds: 1)
        try await s.ffmpeg("dik.mov", "-display_rotation", "90", "-i", s.file("düz.mov").path, "-c", "copy")
        let f = try await s.one("dik.mov")
        #expect(f.name == "dik.mp4" && f.width == 180 && f.height == 320)
        let poster = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(try s.data(#require(f.posterFile)) as CFData, nil)!, 0, nil)!
        #expect(poster.width < poster.height)
        // Also when it has to be encoded: then the picture itself is turned.
        let small = try await Media.prepare(s.file("dik.mov"), isVideo: true, mustEncode: true, home: s.home, ffmpeg: nil)
        #expect(small.width == 180 && small.height == 320)
        try s.write("sonuç.mp4", small.data)
        #expect(try #require(await MediaSource(s.file("sonuç.mp4"))).transform == .identity)
    }

    @Test func aTooLargeVideoShrinks() async throws {
        let s = try Studio()
        let big = try await s.ffmpeg("büyük.mp4", "-f", "lavfi", "-i", "testsrc2=s=1920x1080:r=30,noise=alls=60:allf=t", "-f", "lavfi", "-i", Studio.tone, "-t", "6", "-pix_fmt", "yuv420p",
                                     "-c:v", "h264_videotoolbox", "-b:v", "40M")
        #expect(Media.size(big) > Attachments.maxOutput)
        let f = try await s.one("büyük.mp4")
        #expect(f.size <= Attachments.maxOutput && f.size > Attachments.maxOutput / 3 && abs((f.durationMs ?? 0) - 6_000) < 150)
        let made = try await s.open(f)
        #expect(made.isVideoForPhone && made.sounds.count == 1 && (f.width ?? 0) <= 1920)
        #expect(try startsFast(s.data(f.file)))
        // With much less room it gets a smaller picture and still fits.
        let tiny = try await Media.prepare(big, isVideo: true, mustEncode: false, home: s.home, ffmpeg: nil, limit: 250_000)
        #expect(tiny.data.count <= 250_000 && (tiny.width ?? 0) < 1000)
        #expect(abs(Double(tiny.width ?? 0) / Double(tiny.height ?? 1) - 16.0 / 9) < 0.05)
    }

    @Test func aRecordingWithStillPartsKeepsItsPace() async throws {
        let s = try Studio()
        // Moves for one second of every ten, and has no frames in between.
        try await s.ffmpeg("ekran.mov", "-f", "lavfi", "-i", "testsrc2=s=1280x720:r=30,noise=alls=40:allf=t", "-t", "21", "-vf", "select='lt(mod(t,10),1)'", "-fps_mode", "vfr", "-pix_fmt", "yuv420p",
                           "-c:v", "h264_videotoolbox", "-b:v", "30M")
        let made = try await Media.prepare(s.file("ekran.mov"), isVideo: true, mustEncode: false, home: s.home, ffmpeg: nil, limit: 2_500_000)
        #expect(made.data.count <= 2_500_000)
        let out = try s.write("sonuç.mp4", made.data)
        let times = await Tools.run(try #require(Tools.find("ffprobe", configured: nil)), ["-v", "error", "-select_streams", "v", "-show_entries", "packet=pts_time", "-of", "csv=p=0", out.path], timeout: 20)
        let moving = String(decoding: times.out, as: UTF8.self).split(whereSeparator: { ",\n".contains($0) }).compactMap { Double($0) }.filter { $0 < 0.95 }
        #expect(moving.count >= 22, "\(moving.sorted())")
    }

    @Test func aTransportStreamIsAVideo() async throws {
        let s = try Studio()
        for (name, more) in [("kanal.ts", []), ("kamera.mts", ["-mpegts_m2ts_mode", "1"]), ("kamera.m2ts", ["-mpegts_m2ts_mode", "1"])] {
            let video = try await s.video("a.mp4")
            let made = await Tools.run(Tools.ffmpeg()!, ["-nostdin", "-v", "error", "-i", video.path, "-c", "copy", "-f", "mpegts"] + more + [s.file(name).path], timeout: 20)
            #expect(made.status == 0)
            let f = try await s.one(name)
            #expect(f.mime == "video/mp4" && f.width == 320 && f.posterFile != nil, "\(name)")
        }
        // TypeScript has the same endings.
        for name in ["kod.ts", "modül.mts"] {
            try s.write(name, Data(String(repeating: "export const x = 1\n", count: 100).utf8))
            #expect(try await s.one(name).mime == "text/plain", "\(name)")
        }
    }

    @Test func webmAndOldContainersGoThroughFFmpeg() async throws {
        let s = try Studio()
        try await s.video("ekran.webm", seconds: 1, "-c:v", "libvpx-vp9", "-deadline", "realtime", "-c:a", "libopus")
        try await s.video("film.mkv", seconds: 1, "-pix_fmt", "yuv420p", "-c:v", "libx264", "-c:a", "aac")
        try await s.video("eski.avi", seconds: 1, "-c:v", "mpeg4", "-c:a", "mp3")
        // What a Mac plays and an iPhone may not: another tag, more colour than usual, an uncompressed sound.
        try await s.video("hev1.mp4", seconds: 1, "-pix_fmt", "yuv420p", "-c:v", "libx265", "-x265-params", "log-level=error", "-tag:v", "hev1", "-c:a", "aac")
        try await s.video("renk.mp4", seconds: 1, "-pix_fmt", "yuv444p", "-c:v", "libx264")
        try await s.video("ham.mov", seconds: 1, "-pix_fmt", "yuv420p", "-c:v", "libx264", "-c:a", "pcm_s16le")
        for name in ["ekran.webm", "film.mkv", "eski.avi", "hev1.mp4", "renk.mp4", "ham.mov"] {
            let f = try await s.one(name)
            #expect(f.name == (name as NSString).deletingPathExtension + ".mp4" && f.mime == "video/mp4" && f.width == 320 && f.height == 180 && f.posterFile != nil, "\(name)")
            #expect(abs((f.durationMs ?? 0) - 1_000) < 150, "\(name) \(f.durationMs ?? 0)")
            let made = try await s.open(f)
            #expect(made.isVideoForPhone && made.sounds.count == 1, "\(name)")
        }
        let refused = try await s.take("ekran.webm", ffmpeg: nil).refused
        #expect(refused.first?.reason.contains("ffmpeg") == true)
        #expect(s.isTidy)
    }

    @Test func aPlaylistCannotReachOtherFiles() async throws {
        let s = try Studio()
        let other = try await s.video("özel.ts", seconds: 1, "-pix_fmt", "yuv420p")
        for name in ["liste.mp4", "liste.webm", "liste.mp3"] {
            try s.write(name, Data("#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:1,\nfile://\(other.path)\n#EXT-X-ENDLIST\n".utf8))
            #expect(try await s.take(name).files.isEmpty, "\(name)")
        }
        try s.write("liste.mkv", Data("ffconcat version 1.0\nfile '\(other.path)'\n".utf8))
        #expect(try await s.take("liste.mkv").files.isEmpty)
    }

    @Test func whatIsTooLongSaysSo() async throws {
        let s = try Studio()
        let long = Double(Media.maxVideoSeconds) + 60
        let video = try await s.ffmpeg("uzun.mp4", "-f", "lavfi", "-i", "testsrc2=s=64x48:r=1", "-t", "\(long)", "-pix_fmt", "yuv420p", "-c:v", "libx264", "-preset", "ultrafast")
        // As long as it fits, the length does not matter.
        #expect(try await s.one("uzun.mp4").durationMs ?? 0 > 900_000)
        do {
            _ = try await Media.prepare(video, isVideo: true, mustEncode: false, home: s.home, ffmpeg: nil, limit: 100_000)
            Issue.record("a long video was taken")
        } catch let e as Attachments.Refusal { #expect(e.reason.contains("15 dakika")) }
        // Not cut in silence either.
        try await s.ffmpeg("uzun.webm", "-f", "lavfi", "-i", "color=s=64x48:r=1", "-t", "\(long)", "-c:v", "libvpx", "-deadline", "realtime")
        #expect(try await s.take("uzun.webm").refused.first?.reason.contains("15 dakika") == true)
    }

    @Test func soundOfAVideoWithoutPicture() async throws {
        let s = try Studio()
        try await s.ffmpeg("ses.mp4", "-f", "lavfi", "-i", Studio.tone, "-t", "1", "-c:a", "aac")
        let f = try await s.one("ses.mp4")
        #expect(f.name == "ses.m4a" && f.mime == "audio/mp4" && f.levels != nil)
    }

    @Test func aStoppedServiceEndsTheConversion() async throws {
        let s = try Studio()
        try await s.video("ekran.webm", seconds: 20, "-c:v", "libvpx", "-deadline", "realtime", "-c:a", "libopus")
        let home = s.home, dir = s.dir.path
        let work = Task.detached { try await Attachments.take(paths: ["ekran.webm"], cwd: dir, home: home) }
        try await Task.sleep(for: .milliseconds(150))
        work.cancel()
        await #expect(throws: CancellationError.self) { try await work.value }
        #expect(s.isTidy)
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.files.path).isEmpty)
    }
}

@Suite struct OtherFileTests {
    @Test func aMovingGIFBecomesAVideo() async throws {
        let s = try Studio()
        try s.gif("dönen.gif", frames: 10)
        try s.gif("duran.gif", frames: 1)
        let f = try await s.one("dönen.gif")
        #expect(f.name == "dönen.mp4" && f.mime == "video/mp4" && f.posterFile != nil && abs((f.durationMs ?? 0) - 2_000) < 100, "\(f)")
        #expect((100...102).contains(f.width ?? 0) && f.height == 60)
        #expect(try await s.open(f).sounds.isEmpty)
        #expect(try await s.one("duran.gif").mime == "image/png")
    }

    @Test func otherFilesKeepTheirContentAndGetATypeOfTheirOwn() async throws {
        let s = try Studio()
        for (name, mime) in [("a.zip", "application/zip"), ("program", "application/octet-stream"), ("veri.bilinmez", "application/octet-stream"), ("logo.svg", "image/svg+xml"),
                             ("kod.ts", "text/plain"), ("rapor.pdf", "application/pdf")] {
            try s.write(name)
            let f = try await s.one(name)
            #expect(f.name == name && f.mime == mime && f.size == 7, "\(name) \(f.mime)")
        }
        // Nothing that the phone would try to play or draw.
        for ext in ["m3u", "m3u8", "mid", "midi", "pls", "svg", "ts", "zip"] {
            #expect(Attachment(id: "", number: 1, name: "", mime: Attachments.mime(ext), size: 1).kind == .file, "\(ext)")
        }
        try s.write("büyük.zip", Data(count: Attachments.maxOutput + 1))
        #expect(try await s.take("büyük.zip").refused == [RefusedFile(file: "büyük.zip", reason: "Dosya çok büyük; en fazla 14 MB gönderilebilir.")])
    }

    @Test(.enabled(if: hasFFmpeg)) func mediaInHiddenFoldersIsWrittenAnew() async throws {
        let s = try Studio()
        let source = try await s.ffmpeg("a.mp3", "-f", "lavfi", "-i", Studio.tone, "-t", "1")
        let video = try await s.video("a.mp4")
        #expect(try await Media.prepare(source, isVideo: false, mustEncode: true, home: s.home, ffmpeg: nil).mime == "audio/mp4")
        #expect(try await Media.prepare(video, isVideo: true, mustEncode: true, home: s.home, ffmpeg: nil).data != Data(contentsOf: video))
        // A key behind the sound does not slip through.
        try s.write("ek.mp3", Data(contentsOf: source) + Data("-----BEGIN RSA PRIVATE KEY-----".utf8))
        #expect(try await s.take("ek.mp3").refused.first?.reason == Attachments.Refusal.secret.reason)
    }
}

/// `era plugin files`: from the session to the phone.
@Suite struct HandedOverTests {
    private func call(_ b: Bench, _ files: [String], session: String = "s1", text: String? = nil, isHere: Bool? = nil) async throws -> Service.FilesReply {
        var args: [String: JSONValue] = ["sessionId": .string(session), "cwd": .string("/tmp"),
                                         "files": try JSONValue(encoding: HandedFile.hand(files, cwd: "/tmp", home: b.home, isStrict: false))]
        args["text"] = text.map { .string($0) }
        args["isHere"] = isHere.map { .bool($0) }
        return try await b.service.handle(SocketCommand(cmd: "plugin.files", args: .object(args))).body.decode(Service.FilesReply.self)
    }
    private func message(_ b: Bench, _ id: String) async throws -> ChatMessage { try await eventually("message \(id)") { await b.link.chats.last { $0.id == id } } }
    private func error(_ work: () async throws -> Void) async -> String? { do { try await work(); return nil } catch { return (error as? EraFailure)?.message } }
    private func bench(_ adjust: (inout Dependencies) -> Void = { _ in }) async throws -> (Bench, Studio) {
        let b = try await Bench(adjust: adjust)
        try await b.online()
        return (b, try Studio(home: b.home))
    }

    @Test(.enabled(if: hasFFmpeg)) func aMixedListWithOneRefusal() async throws {
        let (b, s) = try await bench()
        let video = try await s.video("tanıtım.mp4").path, sound = try s.wave("ses.wav").path, note = try s.write("not.txt").path, key = try s.write("anahtar.pem").path
        let r = try await call(b, [video, key, sound, note], text: " İşte dosyalar. ")
        #expect(r.refused == [RefusedFile(file: "anahtar.pem", reason: "Gizli bilgi içerebileceği için gönderilmez.")])
        let m = try await message(b, #require(r.messageIds.first))
        #expect(r.messageIds.count == 1 && m.author == .agent && m.text == "İşte dosyalar." && m.attachments.map(\.kind) == [.video, .audio, .file] && m.attachments.map(\.number) == [1, 2, 3])
        let film = m.attachments[0]
        #expect(film.width == 320 && film.height == 180 && film.durationMs != nil && m.attachments[1].levels != nil)
        #expect(await b.link.blobs[film.id]?.count == film.size)
        #expect(await b.link.blobs[try #require(film.poster)]?.starts(with: [0xFF, 0xD8]) == true)
        #expect(await b.link.blobs[m.attachments[2].id] == Data("merhaba".utf8))
        // Nothing stays on the Mac, posters included.
        #expect(try await eventually { try FileManager.default.contentsOfDirectory(atPath: b.home.files.path).isEmpty ? true : nil })
    }

    @Test func moreThanTenMakeSeveralMessages() async throws {
        let (b, s) = try await bench()
        let files = try (1...23).map { try s.write("\($0).txt").path }
        let r = try await call(b, files, text: "Hepsi", isHere: true)
        #expect(r.messageIds.count == 3 && r.refused.isEmpty)
        var all: [ChatMessage] = []
        for id in r.messageIds { all.append(try await message(b, id)) }
        #expect(all.map(\.text) == ["Hepsi", "", ""] && all.map(\.attachments.count) == [10, 10, 3])
        #expect(all.flatMap(\.attachments).map(\.name) == (1...23).map { "\($0).txt" } && all[1].attachments.map(\.number) == Array(1...10))
        #expect(all[0].createdAt < all[1].createdAt && all[1].createdAt < all[2].createdAt)
        // One sound for all of them.
        let alerts = try await eventually { let a = await b.pusher.sent; return a.count == 3 ? a : nil }
        #expect(try alerts.filter { try hasSound($0) }.map(\.collapseId) == [r.messageIds[0]])
    }

    private func hasSound(_ p: Push) throws -> Bool { try EraJSON.decode(JSONValue.self, from: p.payload)["aps"]?["sound"] != nil }

    @Test func theSoundDependsOnWhereTheUserReads() async throws {
        let (b, s) = try await bench()
        let note = try s.write("rapor.pdf").path
        func alert(_ n: Int) async throws -> Push { try await eventually("alert \(n)") { let a = await b.pusher.sent; return a.count > n ? a[n] : nil } }
        _ = try await call(b, [note])
        #expect(try await !hasSound(alert(0)))
        // The quiet one does not count as something heard.
        _ = try await call(b, [note], isHere: true)
        #expect(try await hasSound(alert(1)))
        _ = try await b.service.reply(sessionId: "s1", cwd: "/tmp", text: "Bitti.")
        #expect(try await !hasSound(alert(2)))
        let phone = try #require(try SettingsStore(home: b.home).load().1.pairing).channel(role: .phone)
        let box = try await EraJSON.decode(JSONValue.self, from: alert(1).payload)["era"]!.string!
        let shown = try phone.openPush(AlertContent.self, box, kind: "alert")
        #expect(shown.body == "rapor.pdf" && shown.kind == .message)
    }

    @Test func itIsRefusedAsAWhole() async throws {
        let (b, s) = try await bench()
        let note = try s.write("not.txt").path, key = try s.write("a.key").path
        #expect(await error { _ = try await call(b, [key, "/yok.pdf"]) } == "a.key: Gizli bilgi içerebileceği için gönderilmez. yok.pdf: Dosya bulunamadı.")
        #expect(await error { _ = try await call(b, []) } != nil)
        #expect(await error { _ = try await call(b, [note], session: "unknown") } == "Bu sohbette aramalar kapalı.")
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp", name: nil, enabled: false, online: true)
        #expect(await error { _ = try await call(b, [note]) } == "Bu sohbette aramalar kapalı.")
        let alone = try await Bench(paired: false)
        try await alone.online()
        #expect(await error { _ = try await call(alone, [note]) }?.contains("telefon yok") == true)
        #expect(await b.link.chats.isEmpty)
    }

    @Test(.enabled(if: hasFFmpeg)) func callsSwitchedOffDuringAConversion() async throws {
        let (b, s) = try await bench()
        let video = try await s.video("ekran.webm", seconds: 8, "-c:v", "libvpx", "-deadline", "realtime", "-c:a", "libopus").path
        async let sent = error { _ = try await call(b, [video]) }
        try await Task.sleep(for: .milliseconds(30))
        // The service answers meanwhile.
        _ = try await b.service.updateSession(id: "s1", cwd: "/tmp", name: nil, enabled: false, online: true)
        #expect(await sent == "Bu sohbette aramalar kapatıldı.")
        #expect(await b.link.chats.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: b.home.files.path).isEmpty)
    }

    @Test(.enabled(if: hasFFmpeg)) func aCallNobodyWaitsForAnyMore() async throws {
        let (b, s) = try await bench()
        let film = try await s.video("film.webm", seconds: 20, "-c:v", "libvpx", "-deadline", "realtime", "-c:a", "libopus").path
        try s.gif("a.gif", frames: 5)
        let gif = s.file("a.gif").path, service = b.service
        func ask(_ file: String) -> Task<Void, any Error> {
            Task {
                let files = try JSONValue(encoding: HandedFile.hand([file], cwd: "/tmp", home: b.home, isStrict: true))
                let args = JSONValue.object(["sessionId": .string("s1"), "cwd": .string("/tmp"), "kind": .string("call"), "summary": .string("Hazır."), "prompt": .string("Beğendin mi?"), "files": files])
                _ = try await service.handle(SocketCommand(cmd: "plugin.request", args: args))
            }
        }
        let first = ask(film)
        try await Task.sleep(for: .milliseconds(100))
        // One waits in the line, and an animated picture does not have to.
        let second = ask(film)
        try await ask(gif).value
        #expect(await b.service.state.requests.count == 1)
        first.cancel(); second.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        await #expect(throws: CancellationError.self) { try await second.value }
        #expect(await b.service.state.requests.count == 1 && s.isTidy)
        // The id did not reach the client.
        let args = JSONValue.object(["sessionId": .string("s1"), "cwd": .string("/tmp"), "kind": .string("call"), "summary": .string("Hazır."), "prompt": .string("Gördün mü?")])
        let reply = try await service.handle(SocketCommand(cmd: "plugin.request", args: args))
        await reply.finished?(false)
        #expect(await b.service.state.requests.last?.request.status == .cancelled)
    }

    @Test(.enabled(if: hasFFmpeg)) func aCallAskedForTwice() async throws {
        let (b, s) = try await bench()
        let film = try await s.video("film.webm", seconds: 8, "-c:v", "libvpx", "-deadline", "realtime", "-c:a", "libopus").path, service = b.service
        func ask(_ id: String) -> Task<String?, any Error> {
            Task {
                let files = try JSONValue(encoding: HandedFile.hand([film], cwd: "/tmp", home: b.home, isStrict: true))
                let args = JSONValue.object(["sessionId": .string("s1"), "cwd": .string("/tmp"), "kind": .string("call"), "summary": .string("Hazır."), "prompt": .string("Beğendin mi?"),
                                             "files": files, "requestId": .string(id)])
                return try await service.handle(SocketCommand(cmd: "plugin.request", args: args)).body["requestId"]?.string
            }
        }
        // The first one gave up, the second still waits for the same request.
        let first = ask("request-1"), second = ask("request-1")
        try await Task.sleep(for: .milliseconds(150))
        first.cancel()
        #expect(try await second.value == "request-1")
        #expect(await b.service.state.requests.map(\.request.status) == [.open])
        let alone = ask("request-2")
        try await Task.sleep(for: .milliseconds(150))
        alone.cancel()
        await #expect(throws: CancellationError.self) { try await alone.value }
        #expect(await b.service.state.requests.count == 1)
    }

    @Test(.enabled(if: hasFFmpeg)) func anOutageOfTheRelay() async throws {
        let (b, s) = try await bench()
        let video = try await s.video("a.mp4").path
        // The video, then its poster: both are tried again.
        await b.link.failUploads([RelayError.offline, RelayError.http(500)])
        let first = try await message(b, #require(await call(b, [video]).messageIds.first))
        #expect(first.attachments.first?.poster != nil)
        // A relay that refuses only the poster does not cost the video, and nobody is told.
        await b.link.refuse { $0.starts(with: [0xFF, 0xD8]) }
        let second = try await message(b, #require(await call(b, [video]).messageIds.first))
        #expect(second.attachments.count == 1 && second.attachments[0].poster == nil)
        #expect(await !b.link.chats.contains { $0.author == .system })
        // When nothing is left there is no empty bubble, only the line that says so.
        await b.link.refuse { _ in true }
        let third = try #require(await call(b, [video]).messageIds.first)
        #expect(try await eventually { await b.link.chats.last { $0.author == .system } }.text == "Bir dosya gönderilemedi; Mac'te bakabilirsin.")
        #expect(await !b.link.chats.contains { $0.id == third })
        #expect(try FileManager.default.contentsOfDirectory(atPath: b.home.files.path).isEmpty)
    }

    @Test(.enabled(if: hasFFmpeg)) func aPosterIsUploadedAfterARestart() async throws {
        let home = try tempHome(), s = try Studio(home: home)
        let video = try await s.video("a.mp4").path
        let a = try await Bench(home: home, adjust: { $0.uploadRetry = 60 })
        try await a.online()
        await a.link.refuse(RelayError.offline) { $0.starts(with: [0xFF, 0xD8]) }
        let id = try #require(await call(a, [video]).messageIds.first)
        _ = try await eventually { await a.service.state.messages.first { $0.message.id == id }?.files.first?.blobId }
        #expect(await a.link.chats.isEmpty)
        let b = try await Bench(home: home, paired: false)
        let m = try await message(b, id)
        #expect(await b.link.blobs[try #require(m.attachments.first?.poster)] != nil)
    }

    @Test(.enabled(if: hasFFmpeg)) func aCallWithAVideoHasNoPictures() async throws {
        let (b, s) = try await bench()
        let video = try await s.video("a.mp4").path
        let r = try await b.request(images: [video])
        #expect(r.attachments.map(\.kind) == [.video])
        await b.pass(6)
        #expect(try await !b.ring().hasImages)
    }

    @Test func messagesFromTheCommandLineTakeAnyFile() async throws {
        let (b, s) = try await bench()
        let args = try JSONValue(encoding: Service.MessageArgs(sessionId: "s1", cwd: s.dir.path, text: "", files: HandedFile.hand([s.write("a.zip").lastPathComponent], cwd: s.dir.path, home: b.home, isStrict: true)))
        let id = try #require(try await b.service.handle(SocketCommand(cmd: "message", args: args)).body["messageId"]?.string)
        #expect(try await message(b, id).attachments.map(\.name) == ["a.zip"])
    }
}
