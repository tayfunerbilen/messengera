import Foundation

/// Turns what AVFoundation cannot read into mp4 and m4a.
struct FFmpeg: Sendable {
    let path: String
    let desk: Media.Desk

    /// Only containers that hold everything themselves. A playlist (hls, concat, dash …) under the name of a video could make ffmpeg fetch other files and addresses.
    private static let containers = "matroska,webm,avi,asf,flv,live_flv,mpeg,mpegts,mpegvideo,mov,mp4,m4a,3gp,3g2,mj2,h264,hevc,ogg,flac,wav,w64,aiff,caf,mp3,aac,amr,amrnb,amrwb,ac3,eac3,au,ape,wv,rm"

    private func run(_ input: URL, _ args: [String] = [], seconds: TimeInterval? = nil) async -> Tools.Output {
        await Tools.run(path, ["-nostdin", "-hide_banner", "-nostats", "-protocol_whitelist", "file", "-format_whitelist", Self.containers, "-i", "file:" + input.path] + args,
                        timeout: max(1, seconds ?? desk.end.timeIntervalSinceNow))
    }
    private func make(_ input: URL, _ ext: String, _ args: [String]) async -> URL? {
        let out = desk.file(ext)
        let made = await run(input, ["-map_metadata", "-1", "-sn", "-dn"] + args + ["-movflags", "+faststart", "-f", "mp4", "-y", "file:" + out.path])
        return made.status == 0 && Media.size(out) > 0 ? out : nil
    }

    struct Found: Equatable {
        /// What ffmpeg says about the first stream of each kind: "h264 (High), yuv420p(tv), 1280x720 …".
        var video: String?
        var sound: String?
        var seconds: Double?
    }

    func probe(_ url: URL) async -> Found { Self.read(String(decoding: await run(url, seconds: 30).err, as: UTF8.self)) }

    static func read(_ text: String) -> Found {
        var found = Found()
        for line in text.split(separator: "\n") {
            if found.seconds == nil, let m = line.firstMatch(of: /Duration: (\d+):(\d+):([\d.]+)/) {
                found.seconds = Double(m.1)! * 3600 + Double(m.2)! * 60 + (Double(m.3) ?? 0)
            }
            guard line.contains("Stream #0:"), !line.contains("(attached pic)") else { continue }
            if found.video == nil, let r = line.range(of: ": Video: ") { found.video = String(line[r.upperBound...]) }
            if found.sound == nil, let r = line.range(of: ": Audio: ") { found.sound = String(line[r.upperBound...]) }
        }
        return found
    }

    private static let sound = ["-c:a", "aac", "-b:a", "160k", "-ac", "2"]
    /// `V` leaves out covers.
    private static let streams = ["-map", "0:V:0", "-map", "0:a:0?"]

    func copyVideo(_ url: URL, isHEVC: Bool, copiesSound: Bool) async -> URL? {
        await make(url, "mp4", Self.streams + ["-c:v", "copy"] + (isHEVC ? ["-tag:v", "hvc1"] : []) + (copiesSound ? ["-c:a", "copy"] : Self.sound))
    }

    /// In good quality: it may be made smaller afterwards. One second more than allowed shows that it was longer.
    func encodeVideo(_ url: URL) async -> URL? {
        let common = Self.streams + ["-t", "\(Int(Media.maxVideoSeconds) + 1)", "-fpsmax", "60",
                                     "-vf", "scale=w='max(16,trunc(iw*min(1,1920/max(iw,ih))/2)*2)':h='max(16,trunc(ih*min(1,1920/max(iw,ih))/2)*2)',format=yuv420p"] + Self.sound
        // Not every build has x264. Never the encoder in the chip, see `SafeEncoder`.
        for codec in [["-c:v", "libx264", "-preset", "veryfast", "-crf", "20"], ["-c:v", "h264_videotoolbox", "-require_sw", "1", "-b:v", "8M"]] where !Task.isCancelled && desk.end.timeIntervalSinceNow > 0 {
            if let out = await make(url, "mp4", common + codec) { return out }
        }
        return nil
    }

    func encodeSound(_ url: URL) async -> URL? {
        await make(url, "m4a", ["-map", "0:a:0", "-vn", "-t", "\(Int(Media.maxSoundSeconds) + 1)"] + Self.sound)
    }
}
