import AVFoundation
import EraCore
import Foundation
import ImageIO

/// Makes sounds and videos small enough for the relay and playable on every iPhone with iOS 17.
/// What fits already is not encoded again. AVFoundation does the work; ffmpeg only helps with what it cannot read.
enum Media {
    typealias Refusal = Attachments.Refusal

    /// Longer ones cannot be made to fit and still be worth watching or hearing.
    static let maxVideoSeconds = VideoMaker.maxSeconds, maxSoundSeconds = 105 * 60.0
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

    typealias Desk = MediaDesk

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
        guard let ffmpeg else { throw needsFFmpeg(tx("The video", tr: "Video")) }
        let found = await ffmpeg.probe(url)
        guard let codec = found.video else {
            if found.sound != nil { return nil }
            throw Refusal(tx("The video couldn't be opened. The file may be damaged.", tr: "Video açılamadı; dosya bozuk olabilir."))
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
            throw Refusal(tx("The video couldn't be opened. The file may be damaged.", tr: "Video açılamadı; dosya bozuk olabilir."))
        }
        // It was cut there.
        guard source.seconds <= maxVideoSeconds + 0.5 else { throw tooLongVideo }
        do { return try await finish(source, name: url, desk: desk) } catch is Transcoder.Failure { throw Refusal(tx("The video couldn't be converted.", tr: "Video dönüştürülemedi.")) }
    }

    private static var tooLongVideo: Refusal { VideoMaker.tooLong }
    private static func needsFFmpeg(_ what: String) -> Refusal {
        Refusal(tx("\(what) couldn't be opened. If it isn't damaged, this format needs ffmpeg on the Mac: brew install ffmpeg.",
                   tr: "\(what) açılamadı. Bozuk değilse bu türü çevirmek için Mac'te ffmpeg kurulu olmalı: brew install ffmpeg."))
    }

    private static func finish(_ source: MediaSource, name url: URL, mustEncode: Bool = false, desk: Desk) async throws -> Prepared {
        let result = try await VideoMaker.make(source, mustEncode: mustEncode, desk: desk)
        guard let made = await MediaSource(result), let shown = made.shown else { throw Transcoder.Failure() }
        return Prepared(data: try Attachments.untouched(result), name: named(url, "mp4"), mime: "video/mp4", width: Int(shown.width.rounded()), height: Int(shown.height.rounded()),
                        durationMs: Int(made.seconds * 1000), poster: await made.still(maxPixels: maxPosterPixels).flatMap(Pictures.jpeg))
    }

    // MARK: Sound

    private static func sound(_ url: URL, mustEncode: Bool, desk: Desk, ffmpeg: FFmpeg?) async throws -> Prepared {
        if let source = await MediaSource(url), !source.sounds.isEmpty {
            if !mustEncode, size(url) <= desk.limit, let type = source.passableSound, let made = try await heard(source, name: url, type: type, desk: desk) { return made }
            do { return try await shrink(source, name: url, desk: desk) } catch is Transcoder.Failure {}
        }
        try desk.check()
        guard let ffmpeg else { throw needsFFmpeg(tx("The recording", tr: "Ses")) }
        guard let file = await ffmpeg.encodeSound(url), let source = await MediaSource(file), !source.sounds.isEmpty else {
            try desk.check()
            throw Refusal(tx("The recording couldn't be opened. The file may be damaged.", tr: "Ses açılamadı; dosya bozuk olabilir."))
        }
        guard source.seconds <= maxSoundSeconds + 0.5 else { throw tooLongSound }
        if size(file) <= desk.limit, let made = try await heard(source, name: url, type: .m4a, desk: desk) { return made }
        do { return try await shrink(source, name: url, desk: desk) } catch is Transcoder.Failure { throw Refusal(tx("The recording couldn't be converted.", tr: "Ses dönüştürülemedi.")) }
    }

    private static var tooLongSound: Refusal { Refusal(tx("The recording is too long. To fit into 14 MB it can be 1 hour 45 minutes at most.", tr: "Ses çok uzun; 14 MB'a sığması için en fazla 1 saat 45 dakika olabilir.")) }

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
        throw Refusal(tx("The recording couldn't be made to fit into 14 MB.", tr: "Ses 14 MB'a sığdırılamadı."))
    }

    /// Listens to all of it: for the waveform, for the exact length, and to be sure that it is a sound. Nil when it is not.
    private static func heard(_ source: MediaSource, name url: URL, type: MediaSource.SoundType, desk: Desk) async throws -> Prepared? {
        guard let loudness = try await Transcoder.measure(source, desk: desk) else { return nil }
        return Prepared(data: try Attachments.untouched(source.url), name: named(url, type == .mp3 ? "mp3" : "m4a"), mime: type == .mp3 ? "audio/mpeg" : "audio/mp4",
                        durationMs: Int(loudness.seconds * 1000), levels: loudness.levels)
    }

    // MARK: Helpers

    static func size(_ url: URL) -> Int { VideoMaker.size(url) }
    private static func named(_ url: URL, _ ext: String) -> String {
        url.pathExtension.lowercased() == ext ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent + "." + ext
    }
}
