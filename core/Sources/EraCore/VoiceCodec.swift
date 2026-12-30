import AVFAudio
import CryptoKit
import Foundation

/// Speech on its way from the Mac to the phone: 24 kHz mono Opus, 20 ms per packet.
/// Packets are stored one after the other, each behind its length as a little-endian UInt16.
public enum VoiceCodec {
    public static let rate = 24_000.0
    static let frames: AVAudioFrameCount = 480
    public static let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
    static let opus: AVAudioFormat = {
        var d = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: frames,
                                            mBytesPerFrame: 0, mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0)
        return AVAudioFormat(streamDescription: &d)!
    }()

    /// Name of a fixed sentence whose sound comes with the app.
    public static func key(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined() }

    static func split(_ data: Data) -> [Data] {
        var out: [Data] = [], i = data.startIndex
        while i + 2 <= data.endIndex {
            let n = Int(data[i]) | Int(data[i + 1]) << 8
            guard n > 0, i + 2 + n <= data.endIndex else { break }
            out.append(data[(i + 2)..<(i + 2 + n)])
            i += 2 + n
        }
        return out
    }
}

/// One per text; keeps its state from chunk to chunk.
public final class VoiceEncoder {
    private let converter: AVAudioConverter

    public init?() {
        guard let c = AVAudioConverter(from: VoiceCodec.pcm, to: VoiceCodec.opus) else { return nil }
        c.bitRate = 32_000
        converter = c
    }

    /// `samples`: 16-bit little endian. `isLast` also returns what the encoder still holds.
    public func encode(_ samples: Data, isLast: Bool = false) -> Data {
        let n = samples.count / 2
        var input: AVAudioPCMBuffer?
        if n > 0, let b = AVAudioPCMBuffer(pcmFormat: VoiceCodec.pcm, frameCapacity: AVAudioFrameCount(n)) {
            b.frameLength = AVAudioFrameCount(n)
            samples.withUnsafeBytes { raw in
                for i in 0..<n { b.floatChannelData![0][i] = Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / 32768 }
            }
            input = b
        }
        var out = Data()
        while true {
            let packets = AVAudioCompressedBuffer(format: VoiceCodec.opus, packetCapacity: 64, maximumPacketSize: max(converter.maximumOutputPacketSize, 1500))
            nonisolated(unsafe) var next = input
            input = nil
            var error: NSError?
            let status = converter.convert(to: packets, error: &error) { _, s in
                defer { next = nil }
                s.pointee = next != nil ? .haveData : isLast ? .endOfStream : .noDataNow
                return next
            }
            if let d = packets.packetDescriptions {
                for i in 0..<Int(packets.packetCount) {
                    let size = Int(d[i].mDataByteSize)
                    guard size > 0, size <= Int(UInt16.max) else { continue }
                    out.append(contentsOf: [UInt8(size & 0xff), UInt8(size >> 8)])
                    out.append(Data(bytes: packets.data + Int(d[i].mStartOffset), count: size))
                }
            }
            if status != .haveData || packets.packetCount == 0 { return out }
        }
    }
}

public final class VoiceDecoder {
    private let converter: AVAudioConverter

    public init?() {
        guard let c = AVAudioConverter(from: VoiceCodec.opus, to: VoiceCodec.pcm) else { return nil }
        converter = c
    }

    public func decode(_ data: Data) -> AVAudioPCMBuffer? {
        let packets = VoiceCodec.split(data)
        guard !packets.isEmpty else { return nil }
        let input = AVAudioCompressedBuffer(format: VoiceCodec.opus, packetCapacity: AVAudioPacketCount(packets.count), maximumPacketSize: packets.map(\.count).max()!)
        guard let descriptions = input.packetDescriptions,
              let out = AVAudioPCMBuffer(pcmFormat: VoiceCodec.pcm, frameCapacity: AVAudioFrameCount(packets.count + 2) * VoiceCodec.frames) else { return nil }
        var offset = 0
        for (i, p) in packets.enumerated() {
            p.withUnsafeBytes { input.data.advanced(by: offset).copyMemory(from: $0.baseAddress!, byteCount: p.count) }
            descriptions[i] = AudioStreamPacketDescription(mStartOffset: Int64(offset), mVariableFramesInPacket: 0, mDataByteSize: UInt32(p.count))
            offset += p.count
        }
        input.byteLength = UInt32(offset)
        input.packetCount = AVAudioPacketCount(packets.count)
        nonisolated(unsafe) var next: AVAudioCompressedBuffer? = input
        var error: NSError?
        converter.convert(to: out, error: &error) { _, s in
            defer { next = nil }
            s.pointee = next == nil ? .noDataNow : .haveData
            return next
        }
        return error == nil && out.frameLength > 0 ? out : nil
    }
}
