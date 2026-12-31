import CoreMedia
import EraCore
import Foundation
import VideoToolbox

/// The encoder in the chip brought the whole Mac down on 2026-12-31: a panic in `dart-ave3`, macOS 27.2, while encoders were started and ended
/// again and again. So the pictures are encoded by the processor. That takes about 9 ms for one.
enum SafeEncoder {
    static var only: CFDictionary { [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: false] as CFDictionary }
}

/// H.264 for pictures that are looked at the moment they arrive. Key frames come only when they are asked for, or when the size changes.
final class LiveEncoder {
    struct Frame: Sendable { var units: Data; var sets: [Data] }
    enum Result: Sendable {
        case frame(Frame)
        /// Left out, to stay within the bitrate.
        case dropped
        case failed(OSStatus)
    }

    private static let longSide = 1280
    private var session: VTCompressionSession?
    private var scaler: VTPixelTransferSession?
    private var turner: VTPixelRotationSession?
    /// As the picture stands in memory, and as it goes out when it has to be turned for that.
    private var scaled, turned: CVPixelBufferPool?
    private var shape: [Int] = []
    private var bitrate = 0, fps = 0

    /// What encodes now.
    var name: String? {
        var v: CFTypeRef?
        if let session { VTSessionCopyProperty(session, key: kVTCompressionPropertyKey_EncoderID, allocator: nil, valueOut: &v) }
        return v as? String
    }

    deinit { close() }

    /// Within 1280, both sides even. Small pictures stay as they are.
    static func size(_ width: Int, _ height: Int) -> (width: Int, height: Int) {
        let k = min(1, Double(longSide) / Double(max(width, height, 1)))
        func even(_ n: Int) -> Int { max(2, Int((Double(n) * k / 2).rounded()) * 2) }
        return (even(width), even(height))
    }

    static func pixels(_ format: OSType, _ width: Int, _ height: Int) -> CFDictionary {
        [kCVPixelBufferPixelFormatTypeKey: format, kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
    }

    /// Starting takes a moment, which the first picture need not wait for.
    func warmUp(_ p: LivePicture) {
        if prepare(p) == 0, let session { VTCompressionSessionPrepareToEncodeFrames(session) }
    }

    /// `at`: milliseconds, rising. `done` runs once, on any queue.
    func encode(_ p: LivePicture, isKey: Bool, bitrate: Int, fps: Int, at: UInt64, done: @escaping @Sendable (Result) -> Void) {
        let status = prepare(p)
        guard status == 0, let session else { close(); return done(.failed(status)) }
        if bitrate != self.bitrate { set(kVTCompressionPropertyKey_AverageBitRate, bitrate as CFNumber); self.bitrate = bitrate }
        if fps != self.fps { set(kVTCompressionPropertyKey_ExpectedFrameRate, fps as CFNumber); self.fps = fps }
        guard let image = convert(p) else { close(); return done(.failed(kVTPixelTransferNotSupportedErr)) }
        let s = VTCompressionSessionEncodeFrame(session, imageBuffer: image, presentationTimeStamp: CMTime(value: CMTimeValue(at), timescale: 1000), duration: .invalid,
                                                frameProperties: isKey ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil, infoFlagsOut: nil) { status, _, sample in
            guard status == 0 else { return done(.failed(status)) }
            done(sample.flatMap(Self.frame).map(Result.frame) ?? .dropped)
        }
        // Then nothing calls back.
        guard s == 0 else { close(); return done(.failed(s)) }
        // Left alone it keeps the last pictures to itself, about half a second of them.
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
    }

    /// The next picture starts anew, with a key frame.
    func close() {
        if let session { VTCompressionSessionInvalidate(session) }
        if let scaler { VTPixelTransferSessionInvalidate(scaler) }
        if let turner { VTPixelRotationSessionInvalidate(turner) }
        session = nil; scaler = nil; turner = nil; scaled = nil; turned = nil
        shape = []; bitrate = 0; fps = 0
    }

    private func set(_ key: CFString, _ value: CFTypeRef) { if let session { VTSessionSetProperty(session, key: key, value: value) } }

    private func prepare(_ p: LivePicture) -> OSStatus {
        let from = [CVPixelBufferGetWidth(p.pixels), CVPixelBufferGetHeight(p.pixels), p.turns]
        if from == shape { return 0 }
        close()
        let flat = Self.size(from[0], from[1]), isAcross = p.turns % 2 == 1
        let out = isAcross ? (width: flat.height, height: flat.width) : flat
        var s = VTCompressionSessionCreate(allocator: nil, width: Int32(out.width), height: Int32(out.height), codecType: kCMVideoCodecType_H264,
                                           encoderSpecification: SafeEncoder.only,
                                           imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        guard s == 0 else { return s }
        set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        set(kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_High_AutoLevel)
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, Int32.max as CFNumber)
        let color: [(CFString, CFString, CFString)] = [
            (kVTCompressionPropertyKey_ColorPrimaries, kVTPixelTransferPropertyKey_DestinationColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kVTCompressionPropertyKey_TransferFunction, kVTPixelTransferPropertyKey_DestinationTransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2),
            (kVTCompressionPropertyKey_YCbCrMatrix, kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
        ]
        s = VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &scaler)
        guard s == 0, let scaler else { return s }
        for (a, b, value) in color { set(a, value); VTSessionSetProperty(scaler, key: b, value: value) }
        let format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        CVPixelBufferPoolCreate(nil, nil, Self.pixels(format, flat.width, flat.height), &scaled)
        if p.turns != 0 {
            CVPixelBufferPoolCreate(nil, nil, Self.pixels(format, out.width, out.height), &turned)
            s = VTPixelRotationSessionCreate(nil, &turner)
            guard s == 0, let turner else { return s }
            VTSessionSetProperty(turner, key: kVTPixelRotationPropertyKey_Rotation, value: [kVTRotation_0, kVTRotation_CW90, kVTRotation_180, kVTRotation_CCW90][p.turns % 4])
        }
        shape = from
        return 0
    }

    private func convert(_ p: LivePicture) -> CVPixelBuffer? {
        func empty(_ pool: CVPixelBufferPool?) -> CVPixelBuffer? {
            var b: CVPixelBuffer?
            return pool.flatMap { CVPixelBufferPoolCreatePixelBuffer(nil, $0, &b) == 0 ? b : nil }
        }
        guard let scaler, let small = empty(scaled), VTPixelTransferSessionTransferImage(scaler, from: p.pixels, to: small) == 0 else { return nil }
        guard let turner else { return small }
        guard let upright = empty(turned), VTPixelRotationSessionRotateImage(turner, small, upright) == 0 else { return nil }
        return upright
    }

    private static func frame(_ sample: CMSampleBuffer) -> Frame? {
        guard let block = CMSampleBufferGetDataBuffer(sample), let units = try? block.dataBytes(), !units.isEmpty else { return nil }
        let notes = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        guard notes?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true, let format = CMSampleBufferGetFormatDescription(sample) else { return Frame(units: units, sets: []) }
        let sets = (0..<2).compactMap { i -> Data? in
            var start: UnsafePointer<UInt8>?, count = 0
            guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: i, parameterSetPointerOut: &start, parameterSetSizeOut: &count,
                                                                     parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == 0, let start else { return nil }
            var set = Data(bytes: start, count: count)
            // This encoder does not say that its High profile is the constrained one: whole frames, none out of order. A decoder that does not know may wait for later ones.
            if set.count > 2, set[0] & 31 == 7, set[1] == 100 { set[2] |= 0x0C }
            return set
        }
        return Frame(units: units, sets: sets)
    }
}
