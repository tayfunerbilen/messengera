import AVFoundation
import Foundation

/// A reason in the language of the user, without the name of the file.
public struct MediaRefusal: Error, Equatable {
    public var reason: String
    public init(_ reason: String) { self.reason = reason }
}

package final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    package init() {}
    package func set() { lock.lock(); on = true; lock.unlock() }
    package var isSet: Bool { lock.lock(); defer { lock.unlock() }; return on }
}

/// A folder of its own for each file, which is gone afterwards.
public struct MediaDesk: Sendable {
    package let folder: URL, end: Date, limit: Int
    /// - Parameter limit: bytes of the result.
    public init(folder: URL, end: Date, limit: Int) { self.folder = folder; self.end = end; self.limit = limit }
    package func file(_ ext: String) -> URL { folder.appendingPathComponent("\(UUID().uuidString).\(ext)") }
    package func check() throws {
        try Task.checkCancellation()
        guard end.timeIntervalSinceNow > 0 else { throw MediaRefusal(tx("Converting it took too long.", tr: "Dönüştürmesi çok uzun sürdü.")) }
    }
}

/// Makes a video small enough for the relay and playable on every iPhone with iOS 17. The phone does it with what it sends, the Mac with what it sends.
public enum VideoMaker {
    /// Longer ones cannot be made to fit and still be worth watching.
    public static let maxSeconds = 15 * 60.0
    public static var tooLong: MediaRefusal {
        MediaRefusal(tx("The video is too long. To fit into 14 MB it can be 15 minutes at most.", tr: "Video çok uzun; 14 MB'a sığması için en fazla 15 dakika olabilir."))
    }

    /// What fits already is not encoded again. Throws `Transcoder.Failure` when AVFoundation cannot do it.
    public static func make(_ source: MediaSource, mustEncode: Bool = false, desk: MediaDesk) async throws -> URL {
        var result = desk.file("mp4")
        if !mustEncode, source.isVideoForPhone, size(source.url) <= desk.limit, await Transcoder.remux(source.asset, to: result), size(result) <= desk.limit { return result }
        guard source.seconds <= maxSeconds + 0.5 || size(source.url) <= desk.limit else { throw tooLong }
        // The encoder only aims at a bitrate.
        var share = 1.0
        for _ in 0..<4 {
            result = desk.file("mp4")
            guard let plan = VideoPlan(source, limit: desk.limit, share: share) else { throw tooLong }
            try await Transcoder.run(source, to: result, video: plan, sound: plan.sound, desk: desk)
            let made = size(result)
            if made <= desk.limit { return result }
            share *= min(0.85, 0.92 * Double(desk.limit) / Double(max(made, 1)))
        }
        throw MediaRefusal(tx("The video couldn't be made to fit into 14 MB.", tr: "Video 14 MB'a sığdırılamadı."))
    }

    package static func size(_ url: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0 }
}

/// A file that AVFoundation can open, with what has to be known about it.
public struct MediaSource: @unchecked Sendable {
    package enum SoundType { case mp3, m4a }
    package let url: URL
    package let asset: AVURLAsset
    public let seconds: Double
    public private(set) var video: AVAssetTrack?
    /// What a player would play: a film may hold other languages that are switched off.
    package private(set) var sounds: [AVAssetTrack] = []
    public private(set) var canDecodeVideo = false
    /// H.264 or HEVC that every iPhone shows, with AAC or without sound.
    package private(set) var isVideoForPhone = false
    package private(set) var transform = CGAffineTransform.identity
    package private(set) var natural = CGSize.zero
    /// While something moves. A screen recording has no frames for the time in which nothing does, so its average is much lower.
    package private(set) var frameRate = 30.0
    package private(set) var averageRate = 30.0
    package private(set) var channels = 2
    private var soundFormats: [FourCharCode] = []

    public init?(_ url: URL) async {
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
        case .h264: return profile("avcC").map { [66, 77, 88, 100].contains($0) } ?? false
        case .hevc: return profile("hvcC").map { [1, 2].contains($0 & 0x1F) } ?? false
        default: return false
        }
    }

    /// The size on the screen.
    public var shown: CGSize? {
        guard video != nil else { return nil }
        let box = CGRect(origin: .zero, size: natural).applying(transform)
        return CGSize(width: abs(box.width), height: abs(box.height))
    }

    /// Set when the file can go as it is. The name says nothing, so the first bytes have to fit the content.
    package var passableSound: SoundType? {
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
    public func still(maxPixels: Int) async -> CGImage? {
        for at in [min(1, seconds / 3), 0] { if let image = await still(at: at, maxPixels: maxPixels) { return image } }
        return nil
    }

    package func still(at time: Double, maxPixels: Int) async -> CGImage? {
        let g = AVAssetImageGenerator(asset: asset)
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: maxPixels, height: maxPixels)
        g.requestedTimeToleranceBefore = CMTime(seconds: 0.1, preferredTimescale: 600)
        g.requestedTimeToleranceAfter = g.requestedTimeToleranceBefore
        return try? await g.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
    }
}

package struct SoundPlan: Equatable {
    package var bitrate: Int, rate: Double, channels: Int
    /// Combinations that the AAC encoder takes; another one would stop the program.
    package static let all = [SoundPlan(bitrate: 160_000, rate: 44_100, channels: 2), SoundPlan(bitrate: 128_000, rate: 44_100, channels: 2), SoundPlan(bitrate: 96_000, rate: 44_100, channels: 1),
                      SoundPlan(bitrate: 64_000, rate: 44_100, channels: 1), SoundPlan(bitrate: 48_000, rate: 32_000, channels: 1), SoundPlan(bitrate: 32_000, rate: 24_000, channels: 1),
                      SoundPlan(bitrate: 24_000, rate: 22_050, channels: 1), SoundPlan(bitrate: 16_000, rate: 16_000, channels: 1)]

    package init(bitrate: Int, rate: Double, channels: Int) { self.bitrate = bitrate; self.rate = rate; self.channels = channels }
    /// The best one that needs no more than this.
    package init?(bitrate: Int, channels: Int) {
        guard let best = Self.all.first(where: { $0.bitrate <= bitrate && $0.channels <= channels }) else { return nil }
        self = best
    }
}

package struct VideoPlan {
    package var width: Int, height: Int, frameRate: Double, bitrate: Int, codec: AVVideoCodecType
    package var sound: SoundPlan?

    package init(width: Int, height: Int, frameRate: Double, bitrate: Int, codec: AVVideoCodecType) {
        self.width = width; self.height = height; self.frameRate = frameRate; self.bitrate = bitrate; self.codec = codec
    }

    /// A small sharp picture is better than a large one that is all blocks: the bitrate decides the size.
    package init?(_ s: MediaSource, limit: Int, share: Double) {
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
