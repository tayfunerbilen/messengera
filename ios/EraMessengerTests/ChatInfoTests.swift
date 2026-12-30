import EraCore
import Foundation
import Testing
import UIKit
@testable import EraMessenger

@MainActor @Suite(.serialized) struct ChatInfoTests {
    private func model() -> AppModel {
        var s = ChatState()
        s.apply(.session(SessionInfo(id: "s", name: "Kargo botu", project: "kargo", isEnabled: true, isOnline: true)))
        return AppModel(audio: ScriptedAudio(), useCallKit: false, demo: s)
    }

    @Test func editingKeepsOnlyWhatChanged() {
        let m = model()
        #expect(m.keep(ChatEdit(name: "Kargo botu"), of: "s") && m.store.state.changes.isEmpty)
        #expect(m.keep(ChatEdit(name: " Kargo ", picture: .look(ChatAvatar(emoji: "📦", color: 3))), of: "s"))
        #expect(m.store.thread("s").name == "Kargo" && m.store.avatars["s"]?.emoji == "📦")
        // The name of the session is no name of its own, so it follows the session again.
        #expect(m.keep(ChatEdit(name: "Kargo botu", picture: .look(ChatAvatar())), of: "s"))
        #expect(m.store.state.settings("s").name == nil && m.store.avatars["s"] == nil)
        #expect(m.keep(ChatEdit(name: "Bot"), of: "s") && m.keep(ChatEdit(name: ""), of: "s") && m.store.thread("s").name == "Kargo botu")
    }

    @Test func aPhotoBecomesThePictureAndIsRemovedWithTheNextOne() throws {
        let m = model()
        #expect(m.keep(ChatEdit(name: "Kargo botu", picture: .photo(Self.halves)), of: "s"))
        let name = try #require(m.store.avatars["s"]?.photo)
        #expect(m.avatars.image(name) != nil)
        #expect(m.keep(ChatEdit(name: "Kargo botu", picture: .look(ChatAvatar(emoji: "📦", color: 0))), of: "s"))
        #expect(m.avatars.image(name) == nil)
    }

    @Test func picturesOfTheChatComeWithThoseOfItsQuestions() {
        let m = model()
        func photo(_ id: String, _ mime: String = "image/jpeg") -> EraCore.Attachment { EraCore.Attachment(id: id, number: 1, name: id, mime: mime, size: 1) }
        m.store.update { s in
            s.add(ChatMessage(id: "1", sessionId: "s", author: .user, text: "", attachments: [photo("a")], createdAt: .now - 5000))
            s.add(ChatMessage(id: "2", sessionId: "s", author: .user, text: "", attachments: [photo("ses", VoiceNote.mime)], createdAt: .now - 4000, voice: VoiceNote(durationMs: 900, levels: [])))
            s.apply(.request(EraRequest(id: "r", sessionId: "s", sessionName: "", kind: .question, risk: .low, title: "", summary: "", prompt: "Hangisi?", attachments: [photo("b"), photo("c")],
                                        createdAt: .now - 3000, expiresAt: .now + 60_000)))
        }
        #expect(m.store.thread("s").allPhotos.map(\.id) == ["c", "b", "a"])
        #expect(m.store.thread("s").allFiles.isEmpty, "a voice message is not a file")
        let now = Millis.now
        m.store.update {
            $0.add(ChatMessage(id: "4", sessionId: "s", author: .agent, text: "", attachments: [photo("film", "video/mp4"), photo("plan", "application/pdf"), photo("ezgi", "audio/mpeg")], createdAt: now))
        }
        #expect(m.store.thread("s").allPhotos.map(\.id) == ["film", "c", "b", "a"])
        #expect(m.store.thread("s").allFiles.map(\.id) == ["ezgi", "plan"])
        #expect(m.store.thread("s").allFiles.first?.at == now)
        #expect(m.store.thread("s").kept.count == 6, "the number beside Medya ve dosyalar")
    }

    /// Red on the left, blue on the right.
    private static let halves: UIImage = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 400, height: 200), format: format).image { c in
            UIColor.red.setFill(); c.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
            UIColor.blue.setFill(); c.fill(CGRect(x: 200, y: 0, width: 200, height: 200))
        }
    }()

    private func isRed(_ image: UIImage, atX x: Int) throws -> Bool {
        let cg = try #require(image.cgImage)
        var pixel = [UInt8](repeating: 0, count: 4)
        let c = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.draw(cg, in: CGRect(x: -x, y: -cg.height / 2, width: cg.width, height: cg.height))
        return pixel[0] > pixel[2]
    }

    @Test func theCropIsWhatTheHoleShows() throws {
        let v = CropScrollView(image: Self.halves)
        v.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        v.layoutIfNeeded()
        #expect(abs(v.visible.midX - 200) < 1 && abs(v.visible.width - 200) < 1)
        let middle = v.cropped()
        #expect(middle.size == CGSize(width: AvatarStore.side, height: AvatarStore.side))
        #expect(try isRed(middle, atX: 200) && !isRed(middle, atX: 312))

        v.contentOffset.x = -v.contentInset.left
        #expect(try isRed(v.cropped(), atX: 500))
        // An iPhone Duo is opened: the same part stays in the hole.
        v.frame.size = CGSize(width: 900, height: 700)
        v.layoutIfNeeded()
        #expect(abs(v.visible.minX) < 1 && abs(v.visible.width - 200) < 1)
        // Pulled beyond the edge, there is still a picture everywhere.
        v.contentOffset.x = -v.contentInset.left - 80
        #expect(try isRed(v.cropped(), atX: 2))
    }

    @Test func theDownloadedVoiceIsChosenOnce() {
        let d = UserDefaults(suiteName: "voices-\(UUID())")!
        let old = [VoiceOption(id: "cem", name: "Cem", quality: .enhanced), VoiceOption(id: "y1", name: "Yelda", quality: .standard)]
        Voices.want(Voices.missing(from: old), defaults: d)
        #expect(!Voices.adoptWanted(from: old, defaults: d))
        #expect(Voices.adoptWanted(from: old + [VoiceOption(id: "y2", name: "Yelda", quality: .enhanced)], defaults: d))
        #expect(d.string(forKey: Voices.voiceKey) == "y2" && !Voices.adoptWanted(from: old, defaults: d))
    }
}
