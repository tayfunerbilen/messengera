import SwiftUI

/// Hold to record: letting go sends, to the left cancels, up goes on without the finger. So does a short tap.
struct HoldToRecord: Equatable {
    enum Action { case start, send, cancel, lock }
    private var since: ContinuousClock.Instant?
    /// How far the finger has moved while it is on the button; nil when it is not.
    private(set) var drag: CGSize?
    static let cancelAt: CGFloat = -100, lockAt: CGFloat = -60
    /// Shorter is a tap.
    static let tap = Duration.milliseconds(400)

    var isPressed: Bool { drag != nil }

    /// At once, and not when it is clear whether this is a tap: both record, and the microphone takes a moment to open.
    mutating func down(at now: ContinuousClock.Instant = .now) -> Action? {
        guard !isPressed else { return nil }
        (since, drag) = (now, .zero)
        return .start
    }

    mutating func move(to place: CGSize) -> Action? {
        guard isPressed else { return nil }
        drag = place
        guard place.width <= Self.cancelAt || place.height <= Self.lockAt else { return nil }
        letGo()
        return place.width <= Self.cancelAt ? .cancel : .lock
    }

    mutating func up(at now: ContinuousClock.Instant = .now) -> Action? {
        defer { letGo() }
        guard let since, isPressed else { return nil }
        return now - since < Self.tap ? .lock : .send
    }

    /// The system took the finger away. At once it was a swipe from the edge of the screen; later, what was said is kept and never sent by itself.
    mutating func taken(at now: ContinuousClock.Instant = .now) -> Action? {
        defer { letGo() }
        guard let since else { return nil }
        return now - since < Self.tap ? .cancel : nil
    }

    mutating func letGo() { (since, drag) = (nil, nil) }
}

struct MicButton: View {
    @Binding var hold: HoldToRecord
    /// Not while the button for sending stands in its place.
    let isShown: Bool
    /// The second tap of a double tap on that button is not meant for the microphone.
    let lastSent: ContinuousClock.Instant?
    let onAction: (HoldToRecord.Action) -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        ZStack {
            // `HeldMic` stands in its place then.
            if isShown, hold.drag == nil { ComposerSymbol(name: "mic").transition(.opacity) }
        }
        .frame(width: Hit.min, height: Hit.min)
        .overlay {
            // Up to the edge of the screen, where the thumb lands.
            FingerArea { finger in
                switch finger {
                case .down:
                    if let lastSent, .now - lastSent < HoldToRecord.tap { return }
                    hold.down().map(onAction)
                case .moved(let place): hold.move(to: place).map(onAction)
                case .up: hold.up().map(onAction)
                case .taken: hold.taken().map(onAction)
                }
            }
            .padding(EdgeInsets(top: -Space.m, leading: -Space.m / 2, bottom: -Space.m, trailing: -Space.l))
        }
        .allowsHitTesting(isShown && isEnabled)
        // A call came: what was said waits, also when the finger is lifted now.
        .onChange(of: isEnabled) { if !isEnabled { hold.letGo() } }
        .accessibilityElement()
        .accessibilityHidden(!isShown)
        .accessibilityLabel("Record a voice message")
        .accessibilityAddTraits([.isButton, .startsMediaSession])
        .accessibilityAction { onAction(.start) }
        .accessibilityShowsLargeContentViewer { Label("Record a voice message", systemImage: "mic") }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

/// Every touch from its first to its last moment. A gesture of SwiftUI tells of it through the state of the view, where a quick tap is over before anybody looks.
private struct FingerArea: UIViewRepresentable {
    let on: (Press.Finger) -> Void

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.addGestureRecognizer(Press())
        return v
    }

    func updateUIView(_ v: UIView, context: Context) { (v.gestureRecognizers?.first as? Press)?.on = on }
}

/// Tells of the touch itself and not of its own state, for which iOS first waits 150 ms to see what else the finger might want.
private final class Press: UIGestureRecognizer {
    enum Finger { case down, moved(CGSize), up, taken }
    var on: (Finger) -> Void = { _ in }
    private var finger: UITouch?
    private var start = CGPoint.zero

    init() {
        super.init(target: nil, action: nil)
        // The touch is meant for nobody else.
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard finger == nil, let first = touches.first else { return touches.forEach { ignore($0, for: event) } }
        finger = first
        // In the window: the button itself may move.
        start = first.location(in: nil)
        state = .began
        on(.down)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let finger, touches.contains(finger) else { return }
        let place = finger.location(in: nil)
        state = .changed
        on(.moved(CGSize(width: place.x - start.x, height: place.y - start.y)))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let finger, touches.contains(finger) else { return }
        self.finger = nil
        state = .ended
        on(.up)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let finger, touches.contains(finger) else { return }
        state = .cancelled
        lost()
    }

    /// Also when iOS ends it without a word about the touch.
    override func reset() {
        super.reset()
        lost()
    }

    private func lost() {
        guard finger != nil else { return }
        finger = nil
        on(.taken)
    }

    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
}

/// The microphone while it is held: large, and following the finger along one of the two ways.
/// It is always there and only appears, because making it in the moment of the first press would make the screen stutter.
struct HeldMic: View {
    let drag: CGSize?
    /// It fades out where the finger left it.
    @State private var last = CGSize.zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isHeld = drag != nil, place = drag ?? last, isUp = place.height < place.width
        ZStack(alignment: .bottom) {
            LockHint(progress: place.height / HoldToRecord.lockAt).padding(.bottom, 80)
                .opacity(isHeld ? 1 : 0).animation(Motion.quick(reduceMotion), value: isHeld)
            Image(systemName: "mic")
                .font(.title2).foregroundStyle(Color.onAccent)
                .frame(width: 64, height: 64)
                .background(Color.accentColor, in: .circle)
                .scaleEffect(isHeld || reduceMotion ? 1 : 0.6)
                .opacity(isHeld ? 1 : 0)
                .animation(Motion.quick(reduceMotion), value: isHeld)
                // Not animated: it is where the finger is.
                .offset(x: isUp ? 0 : min(0, max(HoldToRecord.cancelAt, place.width)), y: isUp ? min(0, max(HoldToRecord.lockAt, place.height)) : 0)
        }
        .fixedSize()
        .onChange(of: drag) { if let drag { last = drag } }
        .padding(-10)
        .padding(.horizontal, Space.l).padding(.vertical, Space.m)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct LockHint: View {
    let progress: CGFloat
    @Environment(\.displayScale) private var scale

    var body: some View {
        VStack(spacing: Space.m) {
            Image(systemName: "lock").font(.body)
            Image(systemName: "chevron.up").font(.footnote.weight(.semibold)).opacity(1 - min(1, max(0, progress)))
        }
        .foregroundStyle(Color.meta)
        .frame(width: Hit.min, height: 72)
        // No glass: it takes no part in the opacity, and is dear to make for so short a time.
        .background { Capsule().fill(Color.card).overlay { Capsule().stroke(Color.hairline, lineWidth: 1 / scale) }.shadow(color: .black.opacity(0.08), radius: 6, y: 1) }
    }
}

/// In place of the message field while the microphone is held.
struct HoldLine: View {
    let recorder: VoiceRecorder
    let drag: CGSize

    var body: some View {
        HStack(spacing: Space.m) {
            // From when it is there, the microphone hears.
            RecordingDot().opacity(recorder.phase == .recording ? 1 : 0)
            RecordedTime(recorder: recorder)
            Spacer(minLength: 0)
            Label("slide to cancel", systemImage: "chevron.left")
                .labelStyle(HintStyle())
                .foregroundStyle(Color.meta)
                .offset(x: min(0, drag.width) * 0.7)
                .opacity(1 - min(1, max(0, drag.width / HoldToRecord.cancelAt)) * 0.8)
            Spacer(minLength: 0)
        }
        .padding(.leading, 14)
        .padding(.trailing, Space.l)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityHidden(true)
    }

    private struct HintStyle: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 6) {
                configuration.icon.font(.footnote.weight(.semibold))
                configuration.title.font(.rowText)
            }
            .lineLimit(1).minimumScaleFactor(0.7)
        }
    }
}

/// In place of the message field while it records without a finger, and afterwards until it is sent.
struct RecordingLine: View {
    let recorder: VoiceRecorder

    var body: some View {
        HStack(spacing: Space.m) {
            if let file = recorder.file {
                let id = file.lastPathComponent, seconds = recorder.seconds
                PlayButton(id: id, side: 30) { try Data(contentsOf: file) }
                PlayedWaveform(id: id, levels: VoiceRecorder.summary(recorder.levels), seconds: seconds)
                PlayedTime(id: id, seconds: seconds).font(.rowText.monospacedDigit())
            } else {
                Button("Stop recording", systemImage: "stop.fill") { recorder.interrupt() }
                    .labelStyle(.iconOnly).font(.footnote)
                    .foregroundStyle(Color.danger)
                    .frame(width: 30, height: 30)
                    .background(Color.danger.opacity(0.14), in: .circle)
                    .contentShape(.circle.inset(by: -7))
                    .buttonStyle(.plain)
                LiveWaveform(recorder: recorder)
                RecordedTime(recorder: recorder)
            }
        }
        .padding(.leading, 7)
        .padding(.trailing, 14)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

/// The newest bar at the right, pushing the others along.
private struct LiveWaveform: View {
    let recorder: VoiceRecorder

    var body: some View {
        Canvas { context, size in
            let step: CGFloat = 4.5, levels = recorder.levels.suffix(Int(size.width / step))
            var bars = Path()
            for (i, level) in levels.reversed().enumerated() {
                let height = 4 + 22 * CGFloat(level)
                bars.addRoundedRect(in: CGRect(x: size.width - CGFloat(i + 1) * step + 2, y: (size.height - height) / 2, width: 2.5, height: height), cornerSize: CGSize(width: 1.25, height: 1.25))
            }
            context.fill(bars, with: .color(.waveTheirs))
        }
        .frame(height: 26)
        .accessibilityHidden(true)
    }
}

private struct RecordedTime: View {
    let recorder: VoiceRecorder

    var body: some View {
        Text(verbatim: CallTime.clock(Int(recorder.seconds)))
            .font(.rowText.monospacedDigit())
            .fixedSize()
            .onChange(of: Int(recorder.seconds) / 30) { _, n in
                if n > 0 { AccessibilityNotification.Announcement(CallTime.clock(n * 30)).post() }
            }
    }
}

private struct RecordingDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDim = false

    var body: some View {
        Circle().fill(Color.danger).frame(width: 10, height: 10)
            .opacity(isDim ? 0.25 : 1)
            .animation(.easeInOut(duration: 0.7).repeatForever(), value: isDim)
            .onAppear { if !reduceMotion { isDim = true } }
    }
}
