import CoreMedia
import CoreVideo
import EraVoice
import Foundation
@preconcurrency import ScreenCaptureKit

/// The window of an app that is built on this Mac, and nothing else of the screen, also while other windows lie over it.
final class WindowFeed: NSObject, LiveFeed, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let path: String
    private let queue: DispatchQueue
    private let changed: @Sendable () -> Void
    private let timer: any DispatchSourceTimer
    // Everything below only on the queue.
    private var last: CVPixelBuffer?
    private var stream: SCStream?
    private var shown: MacApp.Window?
    private var isStarting = false, isOver = false
    /// Since when it has no window at all.
    private var goneSince: Date?
    /// Long enough to start a new build.
    private static let patience: TimeInterval = 20

    init(path: String, queue: DispatchQueue, changed: @escaping @Sendable () -> Void) {
        self.path = path; self.queue = queue; self.changed = changed
        timer = DispatchSource.makeTimerSource(queue: queue)
        super.init()
        timer.schedule(deadline: .now(), repeating: .milliseconds(700))
        timer.setEventHandler { [weak self] in self?.follow() }
        timer.resume()
    }

    func picture() -> LivePicture? { last.map { LivePicture(pixels: $0) } }
    var isRunning: Bool { goneSince.map { Date().timeIntervalSince($0) < Self.patience } ?? true }

    func stop() {
        isOver = true
        timer.cancel()
        Self.end(stream)
        stream = nil; last = nil
    }

    private static func end(_ s: SCStream?) {
        nonisolated(unsafe) let s = s
        Task { try? await s?.stopCapture() }
    }

    /// Windows come, go and change their size.
    private func follow() {
        guard !isOver, !isStarting else { return }
        let here = MacApp.windows(of: path, onScreen: true), all = here.isEmpty ? MacApp.windows(of: path, onScreen: false) : here
        guard let best = MacApp.best(all) else {
            if goneSince == nil { goneSince = Date() }
            return
        }
        goneSince = nil
        guard stream == nil || best != shown else { return }
        isStarting = true
        nonisolated(unsafe) let before = stream
        Task {
            try? await before?.stopCapture()
            nonisolated(unsafe) let s = try? await self.capture(best)
            self.queue.async {
                self.isStarting = false
                if self.isOver { return Self.end(s) }
                self.stream = s
                self.shown = s == nil ? nil : best
            }
        }
    }

    private func capture(_ w: MacApp.Window) async throws -> SCStream? {
        let all = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        // The number may belong to another app by now.
        guard let window = all.windows.first(where: { $0.windowID == w.id && $0.owningApplication?.processID == w.pid }) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window), c = SCStreamConfiguration()
        // Not larger than what is sent, so that the Mac makes it small and not we.
        let size = filter.contentRect.size, scale = min(CGFloat(filter.pointPixelScale), 1280 / max(size.width, size.height, 1))
        c.width = max(Int(size.width * scale) / 2 * 2, 2); c.height = max(Int(size.height * scale) / 2 * 2, 2)
        c.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.queueDepth = 8
        c.ignoreShadowsSingleWindow = true
        c.capturesAudio = false
        let s = SCStream(filter: filter, configuration: c, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        return s
    }

    func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !isOver, type == .screen, let info = (CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              info[.status] as? Int == SCFrameStatus.complete.rawValue, let p = b.imageBuffer else { return }
        last = p
        changed()
    }

    func stream(_ s: SCStream, didStopWithError error: any Error) {
        nonisolated(unsafe) let s = s
        queue.async { if self.stream === s { self.stream = nil; self.shown = nil } }
    }
}
