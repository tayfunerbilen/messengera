import AVFoundation
import EraCore
import SwiftUI

/// Where live pictures come from: the relay, or a drawn film in the demo and in tests.
protocol LiveLine: Sendable {
    var events: AsyncStream<LiveSocket.Event> { get }
    func start() async
    /// Leaves the line until the next `start`, which stops the Mac from capturing.
    func pause() async
    /// For good.
    func stop() async
    @discardableResult func send(_ packet: LivePacket) async -> UInt64?
}

extension LiveSocket: LiveLine {}

/// The live picture of a call. It is only fetched while somebody watches; meanwhile the last one stays.
@MainActor @Observable
final class LivePlayer {
    /// Nil until the first picture is there.
    private(set) var size: CGSize?
    /// Nothing has come for a moment, so what is seen may be old.
    private(set) var isStill = false
    private(set) var source: LiveSource?
    @ObservationIgnored let layer = AVSampleBufferDisplayLayer()
    @ObservationIgnored private var stream: String?
    @ObservationIgnored private var reader: LiveReader?
    /// One step after the other: a quick look at another app must not leave the line closed.
    @ObservationIgnored private var steps: Task<Void, Never>?
    @ObservationIgnored private let onRefused: () -> Void

    var isWatched = false { didSet { if isWatched != oldValue { follow() } } }

    /// `source`: what will probably come. `onRefused`: the relay will not give a line for this stream.
    init(of source: LiveSource? = nil, onRefused: @escaping () -> Void) {
        self.source = source
        self.onRefused = onRefused
        layer.videoGravity = .resizeAspect
        // Pictures are shown at a time on the clock of the phone, see `LivePlayout`.
        var clock: CMTimebase?
        if CMTimebaseCreateWithSourceClock(allocator: nil, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &clock) == noErr, let clock {
            CMTimebaseSetTime(clock, time: CMClockGetTime(CMClockGetHostTimeClock()))
            CMTimebaseSetRate(clock, rate: 1)
            layer.controlTimebase = clock
        }
    }

    /// Another stream takes the place of the one before, whose last picture stays until then.
    func show(_ stream: String, of source: LiveSource?, line: () -> (any LiveLine)?) {
        self.source = source
        guard stream != self.stream else { return }
        stop()
        self.stream = stream
        guard let line = line() else { return onRefused() }
        // Made to be fed from another thread.
        nonisolated(unsafe) let renderer = layer.sampleBufferRenderer
        reader = LiveReader(line, renderer) { [weak self] state in
            guard let self, self.stream == stream else { return }
            switch state {
            case .refused: onRefused()
            case .playing(let size, let isStill): (self.size, self.isStill) = (size, isStill)
            }
        }
        follow()
    }

    private func follow() {
        guard let reader else { return }
        step { [isWatched] in if isWatched { await reader.start() } else { await reader.pause() } }
    }

    /// For good. The last picture stays.
    func stop() {
        guard let reader else { return }
        self.reader = nil
        step { await reader.stop() }
    }

    private func step(_ work: @escaping @Sendable () async -> Void) {
        steps = Task { [steps] in
            await steps?.value
            await work()
        }
    }
}

/// Reads the line away from the main thread: the Mac counts how long each picture takes to be confirmed.
private actor LiveReader {
    enum State: Sendable {
        case playing(CGSize, isStill: Bool)
        case refused
    }
    /// Without a new picture for so long, the last one is marked.
    private static let patience = Duration.seconds(3)
    /// An older relay (404) refuses the Mac as well, which says so and ends this. Closed by the phone first, it would look like the wish of the user, and nobody would hear why.
    private static let macFirst = Duration.seconds(3)

    private let line: any LiveLine
    private nonisolated(unsafe) let renderer: AVSampleBufferVideoRenderer
    private let report: @MainActor @Sendable (State) -> Void
    private var format: CMVideoFormatDescription?
    private var last: UInt64 = 0
    /// Nothing can be decoded before the next key frame.
    private var isBroken = true
    private var playout = LivePlayout()
    /// Nothing is on the screen that the next picture could be in step with.
    private var isFirst = true
    private var shownAt = ContinuousClock.now
    private var size: CGSize?
    private var isStill = false
    private var tasks: [Task<Void, Never>] = []

    init(_ line: any LiveLine, _ renderer: AVSampleBufferVideoRenderer, report: @escaping @MainActor @Sendable (State) -> Void) {
        self.line = line; self.renderer = renderer; self.report = report
    }

    func start() async {
        shownAt = .now
        if tasks.isEmpty {
            tasks = [Task { [line] in for await e in line.events { await self.take(e) } },
                     Task { while !Task.isCancelled { try? await Task.sleep(for: .seconds(0.5)); await self.look() } }]
        }
        await line.start()
    }

    func pause() async { await line.pause() }

    func stop() async {
        tasks.forEach { $0.cancel() }
        await line.stop()
    }

    private func take(_ e: LiveSocket.Event) async {
        switch e {
        case .refused(let status):
            if status == 404 { try? await Task.sleep(for: Self.macFirst) }
            if !Task.isCancelled { await report(.refused) }
        case .packet(.video(let units, let sets, let at), let number):
            rescue()
            if !sets.isEmpty {
                format = Self.format(sets)
                isBroken = format == nil
            } else if number != last + 1 {
                isBroken = true
            }
            last = number
            let due = playout.due(at: at, now: CMClockGetTime(CMClockGetHostTimeClock()).seconds * 1000)
            if !isBroken, let format, let sample = Self.sample(units, format, due: due, isAtOnce: isFirst, isKey: !sets.isEmpty) {
                renderer.enqueue(sample)
                isFirst = false
                shownAt = .now
                await tell(CGSize(width: Int(format.dimensions.width), height: Int(format.dimensions.height)), isStill: false)
            }
            await line.send(.seen(number, isBroken: isBroken))
        case .packet, .peer, .lost: break
        }
    }

    /// iOS takes the decoder away, for example while another app is in front. Returns whether that was so.
    @discardableResult
    private func rescue() -> Bool {
        guard renderer.status == .failed || renderer.requiresFlushToResumeDecoding else { return false }
        renderer.flush()
        isBroken = true
        isFirst = true
        return true
    }

    private func look() async {
        // On a screen where nothing moves, no picture would come that could tell the Mac.
        if rescue(), last > 0 { await line.send(.seen(last, isBroken: true)) }
        if let size, .now - shownAt > Self.patience { await tell(size, isStill: true) }
    }

    private func tell(_ size: CGSize, isStill: Bool) async {
        guard size != self.size || isStill != self.isStill else { return }
        (self.size, self.isStill) = (size, isStill)
        await report(.playing(size, isStill: isStill))
    }

    private static func format(_ sets: [Data]) -> CMVideoFormatDescription? {
        let sets = sets.map { [UInt8]($0) }, all = sets.flatMap { $0 }
        return all.withUnsafeBufferPointer { b in
            guard let base = b.baseAddress else { return nil }
            var at = 0
            let starts = sets.map { s in defer { at += s.count }; return base + at }
            var f: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: sets.count, parameterSetPointers: starts, parameterSetSizes: sets.map(\.count),
                                                                nalUnitHeaderLength: 4, formatDescriptionOut: &f)
            return f
        }
    }

    private static func sample(_ units: Data, _ format: CMVideoFormatDescription, due: Double, isAtOnce: Bool, isKey: Bool) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: units.count, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: units.count,
                                           flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block, units.withUnsafeBytes({ $0.baseAddress.map { CMBlockBufferReplaceDataBytes(with: $0, blockBuffer: block, offsetIntoDestination: 0, dataLength: units.count) } }) == noErr else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: Int64(due * 1000), timescale: 1_000_000), decodeTimeStamp: .invalid), size = units.count, sample: CMSampleBuffer?
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                  sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        if let sample, let all = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) {
            let a = unsafeBitCast(CFArrayGetValueAtIndex(all, 0), to: CFMutableDictionary.self)
            func set(_ key: CFString, _ value: Bool) {
                CFDictionarySetValue(a, Unmanaged.passUnretained(key).toOpaque(), Unmanaged.passUnretained(value ? kCFBooleanTrue : kCFBooleanFalse).toOpaque())
            }
            if isAtOnce { set(kCMSampleAttachmentKey_DisplayImmediately, true) }
            set(kCMSampleAttachmentKey_NotSync, !isKey)
        }
        return sample
    }
}

/// The moving picture, fitted into its place.
struct LiveScreen: UIViewRepresentable {
    let player: LivePlayer

    func makeUIView(context: Context) -> Screen { Screen(player.layer) }
    func updateUIView(_ view: Screen, context: Context) { view.show(player.layer) }

    final class Screen: UIView {
        private var picture: CALayer
        init(_ picture: CALayer) {
            self.picture = picture
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            layer.addSublayer(picture)
        }
        required init?(coder: NSCoder) { nil }

        func show(_ new: CALayer) {
            guard new !== picture || new.superlayer !== layer else { return }
            if picture.superlayer === layer, picture !== new { picture.removeFromSuperlayer() }
            picture = new
            layer.addSublayer(new)
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // SwiftUI already moves the view step by step.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            picture.frame = bounds
            CATransaction.commit()
        }
    }
}
