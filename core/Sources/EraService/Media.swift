import AVFoundation
import EraCore
import Foundation
import ImageIO

/// Makes sounds and videos small enough for the relay and playable on every iPhone with iOS 17.
/// What fits already is not encoded again. AVFoundation does the work; ffmpeg only helps with what it cannot read.
enum Media {
    typealias Refusal = Attachments.Refusal

    /// Longer ones cannot be made to fit and still be worth watching or hearing.
    static let maxVideoSeconds = 15 * 60.0, maxSoundSeconds = 105 * 60.0
    static let maxPosterPixels = 1280
    /// For one file.
    private static let maxWork: TimeInterval = 15 * 60

    /// Conversions keep the whole Mac busy, so they run one after the other. Everything else does not wait for them.
    private actor Line {
        private var isBusy = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func enter() async {
            if isBusy { await withCheckedContinuation { waiting.append($0) } } else { isBusy = true }
        }
        func leave() { if waiting.isEmpty { isBusy = false } else { waiting.removeFirst().resume() } }
    }
    private static let line = Line()

    /// A folder of its own for each file, which is gone afterwards.
    struct Desk: Sendable {
        let folder: URL, end: Date, limit: Int
        func file(_ ext: String) -> URL { folder.appendingPathComponent("\(UUID().uuidString).\(ext)") }
        func check() throws {
            try Task.checkCancellation()
            guard end.timeIntervalSinceNow > 0 else { throw Refusal("Dönüştürmesi çok uzun sürdü.") }
        }
    }

    private static func atDesk<T: Sendable>(_ home: EraHome, limit: Int, queues: Bool = true, _ work: (Desk) async throws -> T) async throws -> T {
        if queues { await line.enter() }
        let folder = home.temp.appendingPathComponent(UUID().uuidString)
        let done: Result<T, any Error>
        do {
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            done = .success(try await work(Desk(folder: folder, end: Date(timeIntervalSinceNow: maxWork), limit: limit)))
        } catch { done = .failure(error) }
        try? FileManager.default.removeItem(at: folder)
        if queues { await line.leave() }
        return try done.get()
    }

    /// - Parameter mustEncode: nothing of the original file may go along, see `Attachments.check`.
    static func prepare(_ url: URL, isVideo: Bool, mustEncode: Bool, home: EraHome, ffmpeg: String?, limit: Int = Attachments.maxOutput) async throws -> Prepared {
        try await atDesk(home, limit: limit) { desk in
            let tool = ffmpeg.map { FFmpeg(path: $0, desk: desk) }
            // A video without a picture is a sound: recorders in browsers write those.
            if isVideo, let made = try await video(url, mustEncode: mustEncode, desk: desk, ffmpeg: tool) { return made }
            return try await sound(url, mustEncode: mustEncode, desk: desk, ffmpeg: tool)
        }
    }

    /// Nil when it cannot become a video; then its first picture has to do. It is little work, so a call does not wait behind a film for it.
    static func prepare(animation: CGImageSource, of url: URL, home: EraHome, limit: Int = Attachments.maxOutput) async throws -> Prepared? {
        nonisolated(unsafe) let animation = animation
        return try await atDesk(home, limit: limit, queues: false) { desk in
            let file = desk.file("mp4")
            guard try await Transcoder.write(animation: animation, to: file, desk: desk), let source = await MediaSource(file) else { return nil }
            return try await finish(source, name: url, desk: desk)
        }
    }

    // MARK: Video

    /// Nil when there is no picture in it.
    private static func video(_ url: URL, mustEncode: Bool, desk: Desk, ffmpeg: FFmpeg?) async throws -> Prepared? {
        if let source = await MediaSource(url) {
            if source.video == nil, !source.sounds.isEmpty { return nil }
            if source.canDecodeVideo {
                do { return try await finish(source, name: url, mustEncode: mustEncode, desk: desk) } catch is Transcoder.Failure {}
            }
        }
        try desk.check()
        guard let ffmpeg else { throw needsFFmpeg("Video") }
        let found = await ffmpeg.probe(url)
        guard let codec = found.video else {
            if found.sound != nil { return nil }
            throw Refusal("Video açılamadı; dosya bozuk olabilir.")
        }
        // Copying loses nothing and takes a moment.
        let canCopy = !mustEncode && (codec.hasPrefix("h264") || codec.hasPrefix("hevc")) && !["yuv422", "yuv444", "yuvj444"].contains(where: codec.contains)
            && !(codec.hasPrefix("h264") && codec.contains("yuv420p10"))
        if let s = found.seconds, s > maxVideoSeconds, !canCopy || size(url) > desk.limit { throw tooLongVideo }
        if canCopy, let copy = await ffmpeg.copyVideo(url, isHEVC: codec.hasPrefix("hevc"), copiesSound: found.sound?.hasPrefix("aac") ?? true),
           let source = await MediaSource(copy), source.canDecodeVideo, source.isVideoForPhone {
            do { return try await finish(source, name: url, desk: desk) } catch is Transcoder.Failure {}
        }
        try desk.check()
        guard let made = await ffmpeg.encodeVideo(url), let source = await MediaSource(made), source.canDecodeVideo else {
            try desk.check()
            throw Refusal("Video açılamadı; dosya bozuk olabilir.")
        }
        // It was cut there.
        guard source.seconds <= maxVideoSeconds + 0.5 else { throw tooLongVideo }
        do { return try await finish(source, name: url, desk: desk) } catch is Transcoder.Failure { throw Refusal("Video dönüştürülemedi.") }
    }

    private static var tooLongVideo: Refusal { Refusal("Video çok uzun; 14 MB'a sığması için en fazla 15 dakika olabilir.") }
    private static func needsFFmpeg(_ what: String) -> Refusal {
        Refusal("\(what) açılamadı. Bozuk değilse bu türü çevirmek için Mac'te ffmpeg kurulu olmalı: brew install ffmpeg.")
    }

    private static func finish(_ source: MediaSource, name url: URL, mustEncode: Bool = false, desk: Desk) async throws -> Prepared {
        var result = desk.file("mp4")
        var isDone = false
        if !mustEncode, source.isVideoForPhone, size(source.url) <= desk.limit { isDone = await Transcoder.remux(source.asset, to: result) && size(result) <= desk.limit }
        if !isDone {
            guard source.seconds <= maxVideoSeconds + 0.5 || size(source.url) <= desk.limit else { throw tooLongVideo }
            // The encoder only aims at a bitrate.
            var share = 1.0
            for _ in 0..<4 where !isDone {
                result = desk.file("mp4")
                guard let plan = VideoPlan(source, limit: desk.limit, share: share) else { throw tooLongVideo }
                try await Transcoder.run(source, to: result, video: plan, sound: plan.sound, desk: desk)
                let made = size(result)
                isDone = made <= desk.limit
                share *= min(0.85, 0.92 * Double(desk.limit) / Double(max(made, 1)))
            }
        }
        guard isDone else { throw Refusal("Video 14 MB'a sığdırılamadı.") }
        guard let made = await MediaSource(result), let shown = made.shown else { throw Transcoder.Failure() }
        return Prepared(data: try Attachments.untouched(result), name: named(url, "mp4"), mime: "video/mp4", width: Int(shown.width.rounded()), height: Int(shown.height.rounded()),
                        durationMs: Int(made.seconds * 1000), poster: await made.poster(maxPixels: maxPosterPixels))
    }

    // MARK: Sound

    private static func sound(_ url: URL, mustEncode: Bool, desk: Desk, ffmpeg: FFmpeg?) async throws -> Prepared {
        if let source = await MediaSource(url), !source.sounds.isEmpty {
            if !mustEncode, size(url) <= desk.limit, let type = source.passableSound, let made = try await heard(source, name: url, type: type, desk: desk) { return made }
            do { return try await shrink(source, name: url, desk: desk) } catch is Transcoder.Failure {}
        }
        try desk.check()
        guard let ffmpeg else { throw needsFFmpeg("Ses") }
        guard let file = await ffmpeg.encodeSound(url), let source = await MediaSource(file), !source.sounds.isEmpty else {
            try desk.check()
            throw Refusal("Ses açılamadı; dosya bozuk olabilir.")
        }
        guard source.seconds <= maxSoundSeconds + 0.5 else { throw tooLongSound }
        if size(file) <= desk.limit, let made = try await heard(source, name: url, type: .m4a, desk: desk) { return made }
        do { return try await shrink(source, name: url, desk: desk) } catch is Transcoder.Failure { throw Refusal("Ses dönüştürülemedi.") }
    }

    private static var tooLongSound: Refusal { Refusal("Ses çok uzun; 14 MB'a sığması için en fazla 1 saat 45 dakika olabilir.") }

    private static func shrink(_ source: MediaSource, name url: URL, desk: Desk) async throws -> Prepared {
        guard source.seconds <= maxSoundSeconds + 0.5 else { throw tooLongSound }
        var bitrate = Double(desk.limit) * 8 * 0.95 / max(source.seconds, 1)
        for _ in 0..<4 {
            guard let plan = SoundPlan(bitrate: Int(bitrate), channels: source.channels) else { break }
            let file = desk.file("m4a")
            try await Transcoder.run(source, to: file, video: nil, sound: plan, desk: desk)
            if size(file) <= desk.limit {
                guard let made = await MediaSource(file), let result = try await heard(made, name: url, type: .m4a, desk: desk) else { throw Transcoder.Failure() }
                return result
            }
            bitrate = Double(plan.bitrate) * 0.95
        }
        throw Refusal("Ses 14 MB'a sığdırılamadı.")
    }

    /// Listens to all of it: for the waveform, for the exact length, and to be sure that it is a sound. Nil when it is not.
    private static func heard(_ source: MediaSource, name url: URL, type: MediaSource.SoundType, desk: Desk) async throws -> Prepared? {
        guard let loudness = try await Transcoder.measure(source, desk: desk) else { return nil }
        return Prepared(data: try Attachments.untouched(source.url), name: named(url, type == .mp3 ? "mp3" : "m4a"), mime: type == .mp3 ? "audio/mpeg" : "audio/mp4",
                        durationMs: Int(loudness.seconds * 1000), levels: loudness.levels)
    }

    // MARK: Helpers

    static func size(_ url: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0 }
    private static func named(_ url: URL, _ ext: String) -> String {
        url.pathExtension.lowercased() == ext ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent + "." + ext
    }
}

/// A file that AVFoundation can open, with what has to be known about it.
struct MediaSource: @unchecked Sendable {
    enum SoundType { case mp3, m4a }
    let url: URL
    let asset: AVURLAsset
    let seconds: Double
    private(set) var video: AVAssetTrack?
    /// What a player would play: a film may hold other languages that are switched off.
    private(set) var sounds: [AVAssetTrack] = []
    private(set) var canDecodeVideo = false
    /// H.264 or HEVC that every iPhone shows, with AAC or without sound.
    private(set) var isVideoForPhone = false
    private(set) var transform = CGAffineTransform.identity
    private(set) var natural = CGSize.zero
    /// While something moves. A screen recording has no frames for the time in which nothing does, so its average is much lower.
    private(set) var frameRate = 30.0
    private(set) var averageRate = 30.0
    private(set) var channels = 2
    private var soundFormats: [FourCharCode] = []

    init?(_ url: URL) async {
        self.url = url
        // A QuickTime file may name other files as the place of its content.
        asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true,
                                               AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
        guard let duration = try? await asset.load(.duration), duration.seconds.isFinite, duration.seconds > 0,
              let videos = try? await asset.loadTracks(withMediaType: .video), let sounds = try? await asset.loadTracks(withMediaType: .audio),
              !videos.isEmpty || !sounds.isEmpty else { return nil }
        seconds = duration.seconds
        for t in sounds where (try? await t.load(.isEnabled)) != false { self.sounds.append(t) }
        if self.sounds.isEmpty { self.sounds = Array(sounds.prefix(1)) }
        for t in self.sounds {
            for f in (try? await t.load(.formatDescriptions)) ?? [] {
                soundFormats.append(f.mediaSubType.rawValue)
                if let d = f.audioStreamBasicDescription { channels = max(1, Int(d.mChannelsPerFrame)) }
            }
        }
        guard let v = videos.first, let (size, transform, rate, shortest, formats, isDecodable) = try? await v.load(.naturalSize, .preferredTransform, .nominalFrameRate, .minFrameDuration, .formatDescriptions, .isDecodable),
              size.width > 0, size.height > 0 else { return }
        video = v
        natural = size
        self.transform = transform
        if rate > 0 { averageRate = Double(rate) }
        frameRate = shortest.isNumeric && shortest.seconds > 0 ? max(averageRate, 1 / shortest.seconds) : averageRate
        canDecodeVideo = isDecodable
        let aac: Set = [kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2]
        isVideoForPhone = isDecodable && formats.count == 1 && Self.isForPhone(formats[0]) && max(size.width, size.height) <= 4096 && soundFormats.allSatisfy(aac.contains)
    }

    /// The Mac also decodes profiles that an iPhone does not.
    private static func isForPhone(_ f: CMFormatDescription) -> Bool {
        let atoms = CMFormatDescriptionGetExtension(f, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any]
        func profile(_ atom: String) -> UInt8? { (atoms?[atom] as? Data).flatMap { $0.count > 1 ? $0[$0.startIndex + 1] : nil } }
        switch f.mediaSubType {
        case .h264: return profile("avcC").map([66, 77, 88, 100].contains) ?? false
        case .hevc: return profile("hvcC").map { [1, 2].contains($0 & 0x1F) } ?? false
        default: return false
        }
    }

    /// The size on the screen.
    var shown: CGSize? {
        guard video != nil else { return nil }
        let box = CGRect(origin: .zero, size: natural).applying(transform)
        return CGSize(width: abs(box.width), height: abs(box.height))
    }

    /// Set when the file can go as it is. The name says nothing, so the first bytes have to fit the content.
    var passableSound: SoundType? {
        guard soundFormats.count == 1, video == nil, let h = try? FileHandle(forReadingFrom: url), let d = try? h.read(upToCount: 12), d.count == 12 else { return nil }
        try? h.close()
        let b = [UInt8](d)
        switch soundFormats[0] {
        case kAudioFormatMPEGLayer3: return b.starts(with: Array("ID3".utf8)) || b[0] == 0xFF && b[1] & 0xE6 == 0xE2 ? .mp3 : nil
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: return Array(b[4..<8]) == Array("ftyp".utf8) ? .m4a : nil
        default: return nil
        }
    }

    /// A moment after the start, because many videos begin black.
    func poster(maxPixels: Int) async -> Data? {
        let g = AVAssetImageGenerator(asset: asset)
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: maxPixels, height: maxPixels)
        for at in [min(1, seconds / 3), 0] {
            if let (image, _) = try? await g.image(at: CMTime(seconds: at, preferredTimescale: 600)) { return Pictures.jpeg(image) }
        }
        return nil
    }
}

struct SoundPlan: Equatable {
    var bitrate: Int, rate: Double, channels: Int
    /// Combinations that the AAC encoder takes; another one would stop the program.
    static let all = [SoundPlan(bitrate: 160_000, rate: 44_100, channels: 2), SoundPlan(bitrate: 128_000, rate: 44_100, channels: 2), SoundPlan(bitrate: 96_000, rate: 44_100, channels: 1),
                      SoundPlan(bitrate: 64_000, rate: 44_100, channels: 1), SoundPlan(bitrate: 48_000, rate: 32_000, channels: 1), SoundPlan(bitrate: 32_000, rate: 24_000, channels: 1),
                      SoundPlan(bitrate: 24_000, rate: 22_050, channels: 1), SoundPlan(bitrate: 16_000, rate: 16_000, channels: 1)]

    init(bitrate: Int, rate: Double, channels: Int) { self.bitrate = bitrate; self.rate = rate; self.channels = channels }
    /// The best one that needs no more than this.
    init?(bitrate: Int, channels: Int) {
        guard let best = Self.all.first(where: { $0.bitrate <= bitrate && $0.channels <= channels }) else { return nil }
        self = best
    }
}

struct VideoPlan {
    var width: Int, height: Int, frameRate: Double, bitrate: Int, codec: AVVideoCodecType
    var sound: SoundPlan?

    init(width: Int, height: Int, frameRate: Double, bitrate: Int, codec: AVVideoCodecType) {
        self.width = width; self.height = height; self.frameRate = frameRate; self.bitrate = bitrate; self.codec = codec
    }

    /// A small sharp picture is better than a large one that is all blocks: the bitrate decides the size.
    init?(_ s: MediaSource, limit: Int, share: Double) {
        guard let shown = s.shown else { return nil }
        let total = Double(limit) * 8 * 0.95 * share / max(s.seconds, 1)
        if !s.sounds.isEmpty { sound = SoundPlan(bitrate: total > 1_500_000 ? 128_000 : total > 400_000 ? 64_000 : 32_000, channels: s.channels) }
        let budget = total - Double(sound?.bitrate ?? 0)
        guard budget > 20_000 else { return nil }
        frameRate = min(max(s.frameRate, 5), budget > 700_000 ? 30 : budget > 250_000 ? 24 : 15)
        // HEVC needs a third less, H.264 plays everywhere the user may pass it on to.
        let isLean = budget < 1_500_000 && min(shown.width, shown.height) >= 200
        codec = isLean ? .hevc : .h264
        // Frames in which nothing moves cost next to nothing.
        let pixels = budget / (min(max(s.averageRate, 5), frameRate) * (isLean ? 0.045 : 0.07))
        let scale = min(1, (pixels / (shown.width * shown.height)).squareRoot(), 1920 / max(shown.width, shown.height))
        func even(_ x: Double) -> Int { max(16, Int((x * scale / 2).rounded()) * 2) }
        width = even(shown.width); height = even(shown.height)
        bitrate = Int(min(budget, max(100_000, Double(width * height) * frameRate * 0.2)))
    }
}
