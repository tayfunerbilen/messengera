#if DEBUG
import AVFoundation
import EraCore
import UIKit

/// What Claude hands over: files-video, files-tall, files-short, files-sound, files-document, files-markdown, files-mix, files-many, files-states, files-question, files-list, viewer-video,
/// info-files, info-all-files.
extension Demo {
    private static let place = "s-video", minute: Millis = 60_000
    private static let video = "00000000-0000-4000-a000-00000000000", document = "00000000-0000-4000-b000-00000000000", missing = "00000000-0000-4000-c000-00000000000", song = "00000000-0000-4000-d000-00000000000"

    private static func clip(_ n: Int, seconds: Int = 42, isTall: Bool = false) -> Attachment {
        Attachment(id: video + "\(n)", number: n, name: tx("intro-animation.mp4", tr: "acilis-animasyonu.mp4"), mime: "video/mp4", size: 2_400_000, width: isTall ? 1080 : 1920, height: isTall ? 1920 : 1080, durationMs: seconds * 1000,
                   poster: "00000000-0000-4000-e00\(isTall ? 1 : 0)-00000000000\(n)")
    }
    private static func sound(_ n: Int, _ name: String, seconds: Int) -> Attachment {
        Attachment(id: song + "\(n)", number: n, name: name, mime: "audio/mpeg", size: seconds * 16_000, durationMs: seconds * 1000,
                   levels: (0..<60).map { 20 + Int(75 * abs(sin(Double($0 * n) * 0.31) * cos(Double($0) * 0.11))) })
    }
    private static func paper(_ n: Int, _ name: String, _ mime: String = "application/pdf", size: Int = 1_240_000) -> Attachment {
        Attachment(id: document + "\(n)", number: n, name: name, mime: mime, size: size)
    }
    private static func photo(_ n: Int) -> Attachment {
        Attachment(id: "00000000-0000-4000-8000-00000000000\(n)", number: n, name: tx("draft-\(n).png", tr: "taslak-\(n).png"), mime: "image/png", size: 240_000, width: 1200, height: 900)
    }

    @MainActor static func openFiles(_ screen: String, in m: AppModel) {
        let now = Millis.now
        var n = 0
        func say(_ text: String, _ files: [Attachment] = [], by author: ChatMessage.Author = .agent, ago: Millis) {
            n += 1
            m.store.update { $0.add(ChatMessage(id: "f\(n)", sessionId: place, author: author, text: text, attachments: files, createdAt: now - ago * minute)) }
        }
        m.store.update { $0.apply(.session(SessionInfo(id: place, name: tx("Launch video", tr: "Tanıtım filmi"), project: tx("launch-video", tr: "tanitim"), isEnabled: true, isOnline: true, lastActivityAt: now))) }
        say(tx("Send me the intro when it's done.", tr: "Açılış bölümünü bitirince bana yolla."), by: .user, ago: 14)
        switch screen {
        case "files-video":
            say("", [clip(1)], ago: 6)
            say(tx("The vertical one for phones is ready too.", tr: "Telefon için dikey olanı da hazır."), [clip(2, isTall: true)], ago: 2)
        case "files-tall":
            say("", [clip(2, isTall: true)], ago: 6)
            say("", [clip(1), clip(3)], ago: 2)
        case "files-short":
            say(tx("Look.", tr: "Bak."), [photo(1), clip(1)], ago: 6)
            say(tx("Ready.", tr: "Hazır."), [photo(3), clip(3), sound(1, tx("melody.mp3", tr: "ezgi.mp3"), seconds: 74)], ago: 4)
            say(tx("And this one is vertical.", tr: "Bu da dikey."), [clip(2, isTall: true)], ago: 2)
        case "files-sound":
            say("", [sound(1, tx("intro-music.mp3", tr: "acilis-muzigi.mp3"), seconds: 74)], ago: 6)
            say(tx("The second take is a little calmer, with a shorter ending.", tr: "İkinci deneme biraz daha sakin, sonu da kısaldı."), [sound(2, tx("intro-music-calm-version-2.mp3", tr: "acilis-muzigi-sakin-surum-2.mp3"), seconds: 68)], ago: 4)
            say("", [sound(3, tx("meeting-recording.m4a", tr: "toplanti-kaydi.m4a"), seconds: 3_905)], ago: 1)
            m.player.seek(song + "2", to: 0.4, of: 68)
        case "files-document":
            say("", [paper(1, tx("video-script.pdf", tr: "tanitim-senaryosu.pdf"))], ago: 6)
            say(tx("The budget sheet and the contract.", tr: "Bütçe tablosu ve sözleşme."), [paper(2, tx("budget-2027.xlsx", tr: "butce-2027.xlsx"), "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", size: 48_210), paper(3, tx("production-contract-final-signed-copy.docx", tr: "yapim-sozlesmesi-son-hali-imzali-kopya.docx"), "application/vnd.openxmlformats-officedocument.wordprocessingml.document", size: 312_000)], ago: 2)
        case "files-markdown":
            say(tx("The plan is ready.", tr: "Plan hazır."), [paper(UserDefaults.standard.string(forKey: "demoFile") == nil ? 9 : 8, "plan.md", "text/markdown", size: 2_100)], ago: 2)
        case "files-mix":
            say(tx("It's all here: two stills, the video, the music and the script. If you like the music, I'll turn it down a little and add it to the video.", tr: "Hepsi burada: iki kare, film, müzik ve senaryo. Müziği beğenirsen sesi biraz kısıp filme ekleyeceğim."),
                [photo(1), clip(1), photo(3), sound(1, tx("intro-music.mp3", tr: "acilis-muzigi.mp3"), seconds: 74), paper(1, tx("video-script.pdf", tr: "tanitim-senaryosu.pdf"))], ago: 2)
        case "files-many":
            say("", [clip(1), clip(2), clip(3), photo(1), photo(2), photo(3)], ago: 5)
            say("", [sound(1, tx("intro-music.mp3", tr: "acilis-muzigi.mp3"), seconds: 74), paper(1, tx("video-script.pdf", tr: "tanitim-senaryosu.pdf")), paper(4, tx("sources.zip", tr: "kaynaklar.zip"), "application/zip", size: 8_700_000)], ago: 2)
        case "files-states":
            func lost(_ k: Int, _ a: Attachment) -> Attachment { var a = a; a.id = missing + "\(k)"; a.poster = a.poster == nil ? nil : a.id; return a }
            say("", [lost(1, paper(1, tx("expired.pdf", tr: "suresi-dolan.pdf"))), lost(2, paper(2, tx("not-downloaded.pdf", tr: "indirilemeyen.pdf"))), lost(3, paper(3, tx("on-its-way.pdf", tr: "yolda.pdf")))], ago: 8)
            say("", [lost(4, sound(1, tx("expired.mp3", tr: "suresi-dolan.mp3"), seconds: 30)), lost(5, sound(2, tx("not-downloaded.mp3", tr: "indirilemeyen.mp3"), seconds: 30))], ago: 5)
            say("", [lost(7, clip(1)), lost(8, clip(2))], ago: 2)
        case "files-question":
            m.store.update { $0.apply(.request(EraRequest(id: "f-r", sessionId: place, sessionName: tx("Launch video", tr: "Tanıtım filmi"), kind: .call, risk: .medium, title: tx("Publish the video", tr: "Film yayınlanacak"), summary: tx("The video and the press release are ready.", tr: "Filmi ve basın metnini hazırladım."),
                prompt: tx("Should I publish them?", tr: "Bunları yayına alayım mı?"), attachments: [clip(1), paper(1, tx("press-release.pdf", tr: "basin-metni.pdf"))], yesLabel: tx("Yes, publish", tr: "Evet, yayınla"), createdAt: now - minute, expiresAt: now + 600 * minute))) }
        case "files-list":
            // One of each in the list of chats.
            for (i, files) in [[clip(1)], [sound(1, "a.mp3", seconds: 9)], [paper(1, tx("video-script.pdf", tr: "tanitim-senaryosu.pdf"))], [photo(1), clip(1)], [clip(1), clip(2)]].enumerated() {
                m.store.update {
                    $0.apply(.session(SessionInfo(id: "f-\(i)", name: [tx("Video", tr: "Film"), tx("Music", tr: "Müzik"), tx("Script", tr: "Senaryo"), tx("Mixed", tr: "Karışık"), tx("Videos", tr: "Videolar")][i], project: "", isEnabled: true, isOnline: true, lastActivityAt: now)))
                    $0.add(ChatMessage(id: "fl\(i)", sessionId: "f-\(i)", author: .agent, text: "", attachments: files, createdAt: now - Int64(i) * 1000))
                }
            }
            return
        case "viewer-video": say(tx("The intro animation. The titles come in at the two-second mark.", tr: "Açılış animasyonu. Yazılar ikinci saniyede geliyor."), [photo(1), clip(1)], ago: 2)
        default: break
        }
        m.store.update { $0.markRead(place) }
        m.chat = place
    }

    /// Enough for the page behind "Read more".
    @MainActor static func fillFiles(_ m: AppModel, _ chat: String) {
        let all: [[Attachment]] = [[paper(4, tx("sources.zip", tr: "kaynaklar.zip"), "application/zip", size: 8_700_000)], [sound(3, tx("meeting-recording.m4a", tr: "toplanti-kaydi.m4a"), seconds: 3_905)], [clip(2, isTall: true), photo(2)], [paper(2, tx("budget-2027.xlsx", tr: "butce-2027.xlsx"), size: 48_210)], [clip(1), paper(3, tx("notes.md", tr: "notlar.md"), "text/markdown", size: 3_100)],
                                   [sound(1, tx("intro-music.mp3", tr: "acilis-muzigi.mp3"), seconds: 74)], [paper(1, tx("video-script.pdf", tr: "tanitim-senaryosu.pdf"))]]
        m.store.update { s in
            for (i, files) in all.enumerated() { s.add(ChatMessage(id: "k\(i)", sessionId: chat, author: .agent, text: "", attachments: files, createdAt: .now - Int64(all.count - i) * 9 * 3_600_000)) }
        }
    }

    /// Nil: it is a picture or a voice message.
    static func file(_ id: String) async throws -> Data? {
        if id.hasPrefix(video) { return try await movie(seconds: 42, isTall: id.hasSuffix("2")) }
        if id.hasPrefix(song) { return try sound(seconds: 74) }
        if id.hasPrefix("00000000-0000-4000-e001") { return still(of: 2, size: CGSize(width: 720, height: 1280)).jpegData(compressionQuality: 0.8) }
        if id.hasPrefix("00000000-0000-4000-e000") { return still(of: 0, size: CGSize(width: 1280, height: 720)).jpegData(compressionQuality: 0.8) }
        // `-demoFile <path>`: a file of this Mac instead of the sample.
        if id == document + "8" { return UserDefaults.standard.string(forKey: "demoFile").flatMap { FileManager.default.contents(atPath: $0) } }
        if id == document + "9" { return Data(markdown.utf8) }
        if id.hasPrefix(document) {
            return UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { c in
                c.beginPage()
                (tx("Launch video script", tr: "Tanıtım filmi senaryosu") as NSString).draw(at: CGPoint(x: 60, y: 60), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 26)])
                (tx("Scene 1: An empty desk. The light slowly comes up.", tr: "1. sahne: Boş bir masa. Işık yavaşça açılır.") as NSString).draw(at: CGPoint(x: 60, y: 120), withAttributes: [.font: UIFont.systemFont(ofSize: 14)])
            }
        }
        guard id.hasPrefix(missing) else { return nil }
        if ["1", "4", "7"].contains(id.suffix(1)) { throw RelayError.http(404) }
        if id.hasSuffix("3") { try await Task.sleep(for: .seconds(600)) }
        throw RelayError.offline
    }

    private static var markdown: String {
        tx("""
        # Launch plan

        The video goes online **on Friday**. Everything marked *open* still needs an answer.
        See [the steps](#steps) or [the website](https://example.com).

        ## Steps

        1. **Cut the intro.** It is two seconds too long.
           - Keep the sun
           - Leave out the `fade-in`
        2. Turn the music down.

        - [x] Script
        - [ ] Press release

        ## Who does what

        | Task | Who | Days |
        |---|:-:|--:|
        | Cut and colours | Ada | 2 |
        | Music, quieter under the voice and without the long ending | Can | 1 |
        | Subtitles |  | 3 |

        > If Friday is too early, Monday works as well.

        ```swift
        let launch = Launch(day: .friday, isPublic: true) // everybody sees it from nine in the morning
        ```
        """, tr: """
        # Yayın planı

        Film **cuma günü** yayına giriyor. *Açık* yazan her şey hâlâ cevap bekliyor.
        [Adımlara](#adımlar) ya da [siteye](https://example.com) bak.

        ## Adımlar

        1. **Açılışı kısalt.** İki saniye fazla uzun.
           - Güneş kalsın
           - `fade-in` çıksın
        2. Müziği kıs.

        - [x] Senaryo
        - [ ] Basın metni

        ## Kim ne yapıyor

        | İş | Kim | Gün |
        |---|:-:|--:|
        | Kurgu ve renk | Ada | 2 |
        | Müzik, konuşmanın altında daha kısık ve uzun bitiş olmadan | Can | 1 |
        | Altyazı |  | 3 |

        > Cuma erken gelirse pazartesi de olur.

        ```swift
        let launch = Launch(day: .friday, isPublic: true) // sabah dokuzdan itibaren herkes görür
        ```
        """)
    }

    static var stepStill: Data? { still(of: 2, size: CGSize(width: 108, height: 108)).jpegData(compressionQuality: 0.6) }

    /// One moment of the film: a sun that rises over hills.
    private static func still(of second: Double, size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { c in
            let (w, h) = (size.width, size.height), side = min(w, h)
            UIColor(red: 0.96, green: 0.62 + 0.02 * second, blue: 0.38 + 0.03 * second, alpha: 1).setFill()
            c.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 1, green: 0.93, blue: 0.72, alpha: 1).setFill()
            c.cgContext.fillEllipse(in: CGRect(x: w / 2 - side * 0.16, y: h * (0.52 - 0.04 * second), width: side * 0.32, height: side * 0.32))
            for (i, color) in [UIColor(red: 0.55, green: 0.30, blue: 0.36, alpha: 1), UIColor(red: 0.27, green: 0.17, blue: 0.29, alpha: 1)].enumerated() {
                let top = h * (0.66 + 0.12 * Double(i)), path = UIBezierPath()
                path.move(to: CGPoint(x: 0, y: h))
                for x in stride(from: 0, through: w, by: 8) { path.addLine(to: CGPoint(x: x, y: top + sin(x / w * 6 + Double(i) * 2) * h * 0.05)) }
                path.addLine(to: CGPoint(x: w, y: h))
                color.setFill()
                path.fill()
            }
            let words = tx("A new day", tr: "Yeni bir gün") as NSString, font: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: side * 0.09, weight: .bold), .foregroundColor: UIColor.white]
            words.draw(at: CGPoint(x: (w - words.size(withAttributes: font).width) / 2, y: h * 0.2), withAttributes: font)
        }
    }

    /// With a quiet sound of its own.
    static func movie(seconds: Double, isTall: Bool = false) async throws -> Data {
        let size = isTall ? CGSize(width: 360, height: 640) : CGSize(width: 640, height: 360), rate = 10.0
        let folder = URL.temporaryDirectory.appending(path: "movie-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let silent = folder.appending(path: "silent.mp4"), voice = folder.appending(path: "voice.m4a"), whole = folder.appending(path: "whole.mp4")
        let writer = try AVAssetWriter(outputURL: silent, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height])
        let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for i in 0..<Int(seconds * rate) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            guard let pool = frames.pixelBufferPool, let image = still(of: 8 * Double(i) / rate / seconds, size: size).cgImage else { throw CocoaError(.fileWriteUnknown) }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
            guard let buffer = made else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferLockBaseAddress(buffer, [])
            CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?.draw(image, in: CGRect(origin: .zero, size: size))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            frames.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(rate)))
        }
        input.markAsFinished()
        await writer.finishWriting()

        try sound(seconds: seconds).write(to: voice)
        let both = AVMutableComposition()
        for (url, type) in [(silent, AVMediaType.video), (voice, .audio)] {
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTracks(withMediaType: type).first else { continue }
            try both.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)?.insertTimeRange(CMTimeRange(start: .zero, duration: try await asset.load(.duration)), of: track, at: .zero)
        }
        guard let export = AVAssetExportSession(asset: both, presetName: AVAssetExportPresetPassthrough) else { throw CocoaError(.fileWriteUnknown) }
        export.outputURL = whole
        export.outputFileType = .mp4
        export.shouldOptimizeForNetworkUse = true
        await export.export()
        return try Data(contentsOf: whole)
    }
}
#endif
