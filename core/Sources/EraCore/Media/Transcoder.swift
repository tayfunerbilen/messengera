import Accelerate
import AVFoundation
import Foundation
#if os(macOS)
import VideoToolbox
#endif
import ImageIO

/// The loops over samples and frames. They run on threads of their own and end with the task that waits for them.
package enum Transcoder {
    /// AVFoundation could not do it. ffmpeg may.
    package struct Failure: Error { package init() {} }

    private static func onThread<T: Sendable>(_ desk: MediaDesk, _ work: @escaping @Sendable (_ mayGoOn: () -> Bool) throws -> T) async throws -> T {
        let isUnwanted = Flag(), end = desk.end
        let result: Result<T, any Error> = await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                DispatchQueue.global(qos: .utility).async {
                    done.resume(returning: Result { try work { !isUnwanted.isSet && end.timeIntervalSinceNow > 0 } })
                }
            }
        } onCancel: { isUnwanted.set() }
        // A cancelled or late one looks like a failure from the inside.
        try desk.check()
        return try result.get()
    }

    /// The same pictures and sounds in a new mp4 that can start before all of it is there.
    package static func remux(_ asset: AVAsset, to file: URL) async -> Bool {
        guard let e = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough), e.supportedFileTypes.contains(.mp4) else { return false }
        e.outputURL = file
        e.outputFileType = .mp4
        e.shouldOptimizeForNetworkUse = true
        // Drops the place where it was filmed.
        e.metadataItemFilter = .forSharing()
        await e.export()
        return e.status == .completed
    }

    package static func run(_ s: MediaSource, to file: URL, video: VideoPlan?, sound: SoundPlan?, desk: MediaDesk) async throws {
        let duration = try await s.asset.load(.duration)
        try await onThread(desk) { mayGoOn in
            let reader = try AVAssetReader(asset: s.asset), writer = try AVAssetWriter(outputURL: file, fileType: video == nil ? .m4a : .mp4)
            writer.shouldOptimizeForNetworkUse = true
            var lanes: [(AVAssetReaderOutput, AVAssetWriterInput)] = []
            if let video, let track = s.video {
                let out = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
                out.videoComposition = composition(s, track, video, duration)
                lanes.append((out, AVAssetWriterInput(mediaType: .video, outputSettings: settings(video))))
            }
            if let sound, !s.sounds.isEmpty {
                let out = AVAssetReaderAudioMixOutput(audioTracks: s.sounds, audioSettings: pcm(sound.rate, sound.channels))
                lanes.append((out, AVAssetWriterInput(mediaType: .audio, outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sound.rate, AVNumberOfChannelsKey: sound.channels, AVEncoderBitRateKey: sound.bitrate,
                ])))
            }
            guard !lanes.isEmpty else { throw Failure() }
            for (out, input) in lanes {
                out.alwaysCopiesSampleData = false
                input.expectsMediaDataInRealTime = false
                guard reader.canAdd(out), writer.canAdd(input) else { throw Failure() }
                reader.add(out); writer.add(input)
            }
            guard reader.startReading(), writer.startWriting() else { throw Failure() }
            writer.startSession(atSourceTime: .zero)
            var open = Array(lanes.indices)
            while !open.isEmpty, writer.status == .writing, mayGoOn() {
                var isIdle = true
                for i in open where lanes[i].1.isReadyForMoreMediaData {
                    isIdle = false
                    let goesOn = autoreleasepool { lanes[i].0.copyNextSampleBuffer().map { lanes[i].1.append($0) } ?? false }
                    if !goesOn { lanes[i].1.markAsFinished(); open.removeAll { $0 == i } }
                }
                if isIdle { usleep(1_000) }
            }
            guard open.isEmpty, reader.status == .completed, close(writer) else {
                reader.cancelReading()
                if writer.status == .writing { writer.cancelWriting() }
                throw Failure()
            }
        }
    }

    private static func close(_ writer: AVAssetWriter) -> Bool {
        guard writer.status == .writing else { return false }
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        return writer.status == .completed
    }

    /// Turns the picture upright, scales it and brings bright HDR colours into the range of an ordinary video.
    private static func composition(_ s: MediaSource, _ track: AVAssetTrack, _ plan: VideoPlan, _ duration: CMTime) -> AVVideoComposition {
        let box = CGRect(origin: .zero, size: s.natural).applying(s.transform)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        layer.setTransform(s.transform.concatenating(CGAffineTransform(translationX: -box.minX, y: -box.minY))
            .concatenating(CGAffineTransform(scaleX: Double(plan.width) / box.width, y: Double(plan.height) / box.height)), at: .zero)
        let all = AVMutableVideoCompositionInstruction()
        all.timeRange = CMTimeRange(start: .zero, duration: duration)
        all.layerInstructions = [layer]
        let c = AVMutableVideoComposition()
        c.instructions = [all]
        c.renderSize = CGSize(width: plan.width, height: plan.height)
        c.frameDuration = CMTime(seconds: 1 / plan.frameRate, preferredTimescale: 60_000)
        c.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        c.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        c.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        return c
    }

    private static func settings(_ p: VideoPlan) -> [String: Any] {
        var compression: [String: Any] = [AVVideoAverageBitRateKey: p.bitrate, AVVideoMaxKeyFrameIntervalDurationKey: 5, AVVideoExpectedSourceFrameRateKey: Int(p.frameRate.rounded())]
        if p.codec == .h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        var all: [String: Any] = [AVVideoCodecKey: p.codec, AVVideoWidthKey: p.width, AVVideoHeightKey: p.height, AVVideoCompressionPropertiesKey: compression,
                AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]]
        #if os(macOS)
        // The encoder in the chip of a Mac can bring down the whole system, see `SafeEncoder` in the service.
        all[AVVideoEncoderSpecificationKey] = [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: false]
        #endif
        return all
    }

    private static func pcm(_ rate: Double, _ channels: Int) -> [String: Any] {
        [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
         AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
    }

    // MARK: Loudness

    package struct Loudness: Sendable { package var seconds: Double; package var levels: [Int] }
    package static let bars = 48

    /// Decodes everything. Nil when that is not possible, so it is no sound.
    package static func measure(_ s: MediaSource, desk: MediaDesk) async throws -> Loudness? {
        try await onThread(desk) { mayGoOn in
            let rate = 16_000.0, window = 1_600
            guard let reader = try? AVAssetReader(asset: s.asset) else { return nil }
            let out = AVAssetReaderAudioMixOutput(audioTracks: s.sounds, audioSettings: pcm(rate, 1))
            guard reader.canAdd(out) else { return nil }
            reader.add(out)
            guard reader.startReading() else { return nil }
            var rest: [Float] = [], parts: [Float] = [], count = 0
            while mayGoOn(), let b = out.copyNextSampleBuffer() {
                autoreleasepool {
                    guard let block = CMSampleBufferGetDataBuffer(b) else { return }
                    let n = CMBlockBufferGetDataLength(block) / 4, from = rest.count
                    rest.append(contentsOf: repeatElement(0, count: n))
                    rest.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n * 4, destination: $0.baseAddress! + from * 4) }
                    count += n
                    var at = 0
                    while rest.count - at >= window { parts.append(level(rest[at..<at + window])); at += window }
                    rest.removeFirst(at)
                }
            }
            guard reader.status == .completed, count > 0 else { return nil }
            if !rest.isEmpty { parts.append(level(rest[...])) }
            return Loudness(seconds: Double(count) / rate, levels: summary(parts))
        }
    }

    /// From 0 to 1 as the phone measures its own recordings: -50 dB is silence, -8 dB is loud.
    private static func level(_ samples: ArraySlice<Float>) -> Float {
        let rms = samples.withUnsafeBufferPointer { vDSP.rootMeanSquare($0) }
        return min(1, max(0, (20 * log10(max(rms, 1e-7)) + 50) / 42))
    }

    /// Each bar is the loudest of its part.
    package static func summary(_ parts: [Float]) -> [Int] {
        let n = min(bars, parts.count)
        return (0..<n).map { i in Int(((parts[i * parts.count / n..<max(i * parts.count / n + 1, (i + 1) * parts.count / n)].max() ?? 0) * 100).rounded()) }
    }

    // MARK: Animated GIF

    /// False when it cannot be done.
    package static func write(animation source: CGImageSource, to file: URL, desk: MediaDesk) async throws -> Bool {
        nonisolated(unsafe) let source = source
        do {
            return try await onThread(desk) { mayGoOn in
                guard let first = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return false }
                let scale = min(1, 1280 / Double(max(first.width, first.height)))
                func even(_ x: Int) -> Int { max(16, Int((Double(x) * scale / 2).rounded()) * 2) }
                let width = even(first.width), height = even(first.height)
                let plan = VideoPlan(width: width, height: height, frameRate: 30, bitrate: max(200_000, min(8_000_000, width * height * 6)), codec: .h264)
                let writer = try AVAssetWriter(outputURL: file, fileType: .mp4), input = AVAssetWriterInput(mediaType: .video, outputSettings: settings(plan))
                let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
                ])
                guard writer.canAdd(input) else { return false }
                writer.add(input)
                guard writer.startWriting() else { return false }
                writer.startSession(atSourceTime: .zero)
                var time = 0.0
                for i in 0..<CGImageSourceGetCount(source) {
                    let isWritten = autoreleasepool {
                        while !input.isReadyForMoreMediaData, writer.status == .writing, mayGoOn() { usleep(1_000) }
                        guard mayGoOn(), writer.status == .writing, let image = CGImageSourceCreateImageAtIndex(source, i, nil), let pool = frames.pixelBufferPool,
                              let buffer = draw(image, width, height, pool) else { return false }
                        return frames.append(buffer, withPresentationTime: CMTime(seconds: time, preferredTimescale: 6_000))
                    }
                    guard isWritten else { writer.cancelWriting(); return false }
                    time += delay(source, i)
                }
                input.markAsFinished()
                writer.endSession(atSourceTime: CMTime(seconds: time, preferredTimescale: 6_000))
                return close(writer)
            }
        } catch is Failure { return false }
    }

    private static func draw(_ image: CGImage, _ width: Int, _ height: Int, _ pool: CVPixelBufferPool) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let made else { return nil }
        CVPixelBufferLockBaseAddress(made, [])
        defer { CVPixelBufferUnlockBaseAddress(made, []) }
        guard let c = CGContext(data: CVPixelBufferGetBaseAddress(made), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(made),
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        let all = CGRect(x: 0, y: 0, width: width, height: height)
        c.setFillColor(CGColor(gray: 1, alpha: 1))
        c.fill(all)
        c.draw(image, in: all)
        return made
    }

    /// Browsers show a frame without a sensible time for 0.1 s.
    private static func delay(_ source: CGImageSource, _ i: Int) -> Double {
        let gif = (CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any])?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let t = gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? gif?[kCGImagePropertyGIFDelayTime] as? Double ?? 0.1
        return t < 0.011 ? 0.1 : min(t, 10)
    }
}
