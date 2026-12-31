import AVFoundation
import EraCore
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import EraMessenger

@Suite struct HoldToRecordTests {
    private let t = ContinuousClock.now

    @Test func aTapGoesOnWithoutTheFinger() {
        var h = HoldToRecord()
        #expect(h.down(at: t) == .start && h.drag == .zero && h.down(at: t) == nil, "it records from the first moment")
        #expect(h.up(at: t + .milliseconds(40)) == .lock && h.up(at: t) == nil && !h.isPressed)
    }

    @Test func aHeldButtonSendsCancelsOrLocks() {
        func held() -> HoldToRecord {
            var h = HoldToRecord()
            #expect(h.down(at: t) == .start)
            return h
        }
        let later = t + .seconds(1)
        var h = held()
        #expect(h.move(to: CGSize(width: -99, height: -59)) == nil && h.up(at: later) == .send)
        h = held()
        #expect(h.move(to: CGSize(width: -100, height: 0)) == .cancel && h.up(at: later) == nil && h.drag == nil)
        h = held()
        #expect(h.move(to: CGSize(width: 0, height: -60)) == .lock && h.up(at: later) == nil)
        h = held()
        #expect(h.taken(at: t + .milliseconds(100)) == .cancel, "a swipe from the edge of the screen")
        h = held()
        #expect(h.taken(at: later) == nil && h.up(at: later) == nil, "a call took the finger away: nothing is sent")
    }
}

/// The real recorder and player of the simulator. Its microphone may hear nothing at all.
@MainActor @Suite(.serialized) struct SoundTests {
    @Test(.enabled(if: AVAudioApplication.shared.recordPermission == .granted)) func aRecordingIsAFileThatPlays() async throws {
        SoundSession.isInCall = { false }
        let r = VoiceRecorder()
        try await r.start(for: "s")
        #expect(r.phase == .recording && r.chat == "s" && r.file == nil)
        try await Task.sleep(for: .seconds(1.5))
        r.interrupt()
        let file = try #require(r.file)
        #expect(r.phase == .stopped && r.seconds > 0.9 && r.levels.count > 10)
        #expect(try AVAudioFile(forReading: file).length > 0, "it can be heard before it is sent")
        let made = try #require(await r.finish().value)
        #expect(r.phase == .idle && !FileManager.default.fileExists(atPath: file.path))
        #expect(made.data.dropFirst(4).prefix(4) == Data("ftyp".utf8) && made.data.count < 60_000, "\(made.data.count)")
        #expect(abs(made.note.durationMs - 1500) < 600 && made.note.levels.allSatisfy { 0...100 ~= $0 })
        let p = try AVAudioPlayer(data: made.data)
        #expect(abs(p.duration * 1000 - Double(made.note.durationMs)) < 300)
    }

    @Test(.enabled(if: AVAudioApplication.shared.recordPermission == .granted)) func aSlipOfTheFingerIsNoMessage() async throws {
        SoundSession.isInCall = { false }
        let r = VoiceRecorder()
        try await r.start(for: "s")
        try await Task.sleep(for: .milliseconds(200))
        #expect(await r.finish().value == nil && r.phase == .idle)
        #expect(!r.isLongEnough)
        // The finger is gone before the microphone is open.
        async let late: Void = r.start(for: "s")
        await Task.yield()
        r.cancel()
        try await late
        #expect(r.phase == .idle)
        // And comes back at once.
        async let first: Void = r.start(for: "s")
        await Task.yield()
        r.cancel()
        try await r.start(for: "s")
        try await first
        try await Task.sleep(for: .milliseconds(800))
        #expect(r.phase == .recording && r.levels.count > 3)
        #expect(await r.finish().value != nil)
    }

    @Test func aVoiceMessagePlaysFromWhereItWasLeft() async throws {
        SoundSession.isInCall = { false }
        let sound = try Demo.sound(seconds: 2), p = VoicePlayer()
        func wait(_ isDone: () -> Bool) async throws { for _ in 0..<150 where !isDone() { try await Task.sleep(for: .milliseconds(20)) } }
        p.toggle("a") { sound }
        try await wait { p.position("a") > 0.3 }
        #expect(p.isPlaying("a") && p.position("a") > 0.3)
        p.toggle("a") { sound }
        let left = p.position("a")
        #expect(p.isPaused && !p.isPlaying("a"))
        try await Task.sleep(for: .milliseconds(200))
        #expect(p.position("a") == left)
        p.stop()
        #expect(p.playing == nil && p.position("a") == left)
        p.toggle("a") { sound }
        try await wait { p.isPlaying("a") }
        #expect(p.position("a") >= left - 0.05)
        p.seek("a", to: 1, of: 2)
        try await wait { p.playing == nil }
        #expect(p.playing == nil && p.position("a") == 0, "the next time it begins anew")
    }
}

@Suite struct OutgoingPhotoTests {
    private func file(_ size: CGSize, _ type: UTType, opaque: Bool = true, _ properties: [CFString: Any] = [:]) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        (format.scale, format.opaque) = (1, opaque)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { if opaque { UIColor.red.setFill(); $0.fill(CGRect(origin: .zero, size: size)) } }
        let data = NSMutableData()
        let out = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(out, try #require(image.cgImage), properties as CFDictionary)
        #expect(CGImageDestinationFinalize(out))
        return data as Data
    }

    @Test func aPhotoBecomesSmallAndForgetsWhereItWasTaken() async throws {
        let place: [CFString: Any] = [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 41.0, kCGImagePropertyGPSLongitude: 29.0], kCGImagePropertyOrientation: 6]
        let photo = try #require(await OutgoingPhoto.prepare(try file(CGSize(width: 3000, height: 1500), .jpeg, place)))
        #expect(photo.width == 1024 && photo.height == 2048, "upright")
        let source = try #require(CGImageSourceCreateWithData(photo.data as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyGPSDictionary] == nil)
        #expect(await OutgoingPhoto.prepare(Data([1, 2])) == nil)
    }

    /// Stickers and drawings have no background.
    @Test func whatIsClearBecomesWhite() async throws {
        let photo = try #require(await OutgoingPhoto.prepare(try file(CGSize(width: 40, height: 40), .png, opaque: false)))
        let image = try #require(ImageStore.decode(photo.data, maxPixels: 40))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(pixel.prefix(3).allSatisfy { $0 > 250 }, "\(pixel)")
    }

    /// The name comes from the Mac.
    @Test func aSharedFileStaysInItsFolder() async throws {
        let store = ImageStore(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)) { _ in Data([1]) }
        for (name, expected) in [("rapor.png", "rapor.png"), ("../../gizli.png", "gizli.png"), ("..", "Dosya.png"), ("", "Dosya.png")] {
            let url = try await store.file(EraCore.Attachment(id: UUID().uuidString, number: 1, name: name, mime: "image/png", size: 1))
            #expect(url.lastPathComponent == expected && url.path.contains("/shared/"))
        }
    }
}

/// The message field as it stands on the screen.
@MainActor @Suite(.serialized) struct ComposerTests {
    private func open(_ m: AppModel) async throws -> (UIWindow, MessageField.TextView) {
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.rootViewController = UIHostingController(rootView: Composer(thread: m.store.thread("s"), draft: m.store.draft("s"), hold: .constant(HoldToRecord())).environment(m))
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(300))
        func find(_ v: UIView) -> MessageField.TextView? { v as? MessageField.TextView ?? v.subviews.lazy.compactMap(find).first }
        return (window, try #require(find(window)))
    }

    private func model() -> AppModel {
        var state = ChatState()
        state.apply(.session(SessionInfo(id: "s", name: "Yedek", project: "", isEnabled: true, isOnline: true)))
        state.add(ChatMessage(id: "q", sessionId: "s", author: .agent, text: "Hazır", createdAt: 1))
        return AppModel(audio: ScriptedAudio(), useCallKit: false, demo: state)
    }

    @Test func whatIsWrittenIsKeptAndTheFieldGrows() async throws {
        let m = model(), (window, field) = try await open(m)
        defer { window.isHidden = true }
        #expect(field.bounds.height == Hit.min)
        field.insertText("Bir\niki")
        try await Task.sleep(for: .milliseconds(300))
        #expect(m.store.draft("s") == "Bir\niki")
        #expect(field.bounds.height > Hit.min + 15 && !field.isScrollEnabled)
        field.insertText("\n\n\n\n\n\nson")
        try await Task.sleep(for: .milliseconds(300))
        #expect(field.isScrollEnabled && field.bounds.height < 160)
    }

    @Test func aReplyOpensTheKeyboard() async throws {
        let m = model(), (window, field) = try await open(m)
        defer { window.isHidden = true }
        #expect(!field.isFirstResponder)
        m.reply(to: try #require(m.store.state.message("q", in: "s")))
        for _ in 0..<50 where !field.isFirstResponder { try await Task.sleep(for: .milliseconds(20)) }
        #expect(field.isFirstResponder)
    }

    @Test func noMoreThanTenPhotosAreTaken() async throws {
        let m = model(), (window, field) = try await open(m)
        defer { window.isHidden = true }
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { _ in }
        field.onPictures((0..<11).map { _ in NSItemProvider(object: picture) })
        let thread = m.store.thread("s")
        for _ in 0..<100 where thread.photos.count < 10 { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(thread.photos.count == 10)
    }
}
