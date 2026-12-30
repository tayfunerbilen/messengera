import AVFoundation
import EraCore
import UIKit

#if DEBUG
/// Sample data for writing, recording and photos: composer-text, composer-quote-photos, composer-problem, recording, recording-locked, recording-stopped,
/// recording-quote, voice-note, photos, photos-single, viewer-caption.
extension Demo {
    @MainActor static func compose(_ screen: String, _ m: AppModel, in chat: String) {
        let levels = (0..<150).map { Float(0.1 + 0.8 * abs(sin(Double($0) * 0.4) * cos(Double($0) * 0.13))) }
        func voice(_ n: Int, _ author: ChatMessage.Author, _ text: String, _ seconds: Int, _ ago: Int64, unclear: Bool? = nil) {
            m.store.update {
                $0.add(ChatMessage(id: "v\(n)", sessionId: chat, author: author, text: text, attachments: [Attachment(id: voiceId + "\(n)", number: 1, name: "sesli-mesaj.m4a", mime: VoiceNote.mime, size: 40_000)],
                                   delivery: .delivered, createdAt: .now - ago * 60_000, voice: VoiceNote(durationMs: seconds * 1000, levels: VoiceRecorder.summary(levels), isUnclear: unclear)))
            }
        }
        func photos(_ id: String, _ author: ChatMessage.Author, _ count: Int, _ ago: Int64, _ text: String = "", size: (Int, Int) = (1200, 900)) {
            m.store.update {
                $0.add(ChatMessage(id: id, sessionId: chat, author: author, text: text, attachments: (0..<count).map { i in
                    Attachment(id: "00000000-0000-4000-80\(String(format: "%02d", ago))-0000000000\(i)\(i % 3 + 1)", number: i + 1, name: "taslak-\(i + 1).png", mime: "image/png", size: 240_000, width: size.0, height: size.1)
                }, delivery: .delivered, createdAt: .now - ago * 60_000))
            }
        }
        m.chat = chat
        switch screen {
        case "composer-text": m.store.update { $0.setDraft("Yedeği her gece çalıştır, ama hafta sonları harici diske de yaz. Sabah kısa bir özet bekliyorum: kaç dosya değişti, ne kadar sürdü.", in: chat) }
        case "composer-quote-photos":
            m.store.state.message("m12", in: chat).map(m.reply)
            m.store.thread(chat).photos = (1...3).compactMap { n in picture(n)?.jpegData(compressionQuality: 0.8).map { OutgoingPhoto(data: $0, width: 1200, height: 900) } }
        case "composer-problem": m.store.update { $0.setDraft("Yedeği bu gece de çalıştır", in: chat) }
        case "recording", "recording-locked": m.recorder.show(.recording, in: chat, levels: levels, seconds: 12)
        case "recording-quote":
            m.store.state.message("m12", in: chat).map(m.reply)
            m.recorder.show(.recording, in: chat, levels: levels, seconds: 12)
        case "recording-stopped":
            let file = URL.temporaryDirectory.appending(path: "demo.m4a")
            try? sound(seconds: 12).write(to: file)
            m.recorder.show(.stopped, in: chat, levels: levels, seconds: 12, file: file)
        case "voice-note":
            voice(1, .user, "Yedeği bu gece de çalıştır, sabah sonucu bana yaz.", 7, 9)
            voice(2, .user, "", 3, 6, unclear: true)
            voice(3, .agent, "Yedek bitti. Bu gece 1.204 dosya değişti, hepsi harici diske de yazıldı. İlk deneme 42 saniye sürdü, ikincisi dosyaların çoğu değişmediği için yalnızca 6 saniye. İstersen eski yedekleri de otuz günden sonra kendisi silsin, böylece disk dolmaz. Bunun için senden bir onay yeter, ayarı ben yaparım ve ilk silmeden önce listeyi sana gösteririm.", 23, 4)
            voice(4, .user, "", 12, 1)
            m.player.seek("v1", to: 0.4, of: 7)
        case "photos":
            photos("p1", .agent, 2, 9, "İki taslak daha.")
            photos("p2", .user, 7, 5)
            photos("p3", .agent, 3, 2, "Üçü de hazır.")
        case "photos-single", "viewer-caption":
            photos("p1", .user, 1, 9, "Bunun gibi olsun, ama başlık biraz daha küçük ve renkler daha sakin.", size: (900, 1600))
            photos("p2", .agent, 1, 5, "Rapor sayfası da böyle görünüyor. Sağdaki grafik canlı veriden geliyor, üstteki başlık telefonda iki satıra iniyor.")
            if screen == "photos-single" { photos("p3", .user, 1, 2, "Telefonda böyle duruyor, alttaki düğmeyi biraz yukarı alalım.", size: (900, 1600)) }
        default: break
        }
    }

    static let voiceId = "00000000-0000-4000-9000-00000000000"

    /// Rises and falls like a voice.
    static func sound(seconds: Double) throws -> Data {
        let url = URL.temporaryDirectory.appending(path: "\(UUID()).m4a"), rate = 24_000.0
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000])
            let frames = AVAudioFrameCount(seconds * rate)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames), let samples = buffer.floatChannelData?[0] else { throw CocoaError(.fileWriteUnknown) }
            buffer.frameLength = frames
            for i in 0..<Int(frames) {
                let t = Double(i) / rate
                samples[i] = Float(0.12 * abs(sin(t * 5) * cos(t * 1.6)) * sin(2 * .pi * (180 + 30 * sin(t * 3)) * t))
            }
            try file.write(from: buffer)
        }
        return try Data(contentsOf: url)
    }
}
#endif
