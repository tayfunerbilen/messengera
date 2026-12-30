import SwiftUI

/// Hold to record: letting go sends, to the left cancels, up goes on without the finger. A short tap does the last at once.
struct HoldToRecord: Equatable {
    enum Action { case start, send, cancel, lock }
    private enum Stage { case none, pressed, holding }
    private var stage = Stage.none
    /// How far the finger has moved while it holds the button; nil when it does not.
    private(set) var drag: CGSize?
    static let cancelAt: CGFloat = -100, lockAt: CGFloat = -60
    /// Shorter is a tap.
    static let delay = Duration.milliseconds(200)

    var isPressed: Bool { stage != .none }

    mutating func down() { stage = .pressed }

    /// The finger is still there after `delay`.
    mutating func hold(at place: CGSize = .zero) -> Action? {
        guard stage == .pressed else { return nil }
        (stage, drag) = (.holding, place)
        return .start
    }

    mutating func move(to place: CGSize) -> Action? {
        guard stage == .holding else { return nil }
        drag = place
        guard place.width <= Self.cancelAt || place.height <= Self.lockAt else { return nil }
        letGo()
        return place.width <= Self.cancelAt ? .cancel : .lock
    }

    mutating func up() -> Action? {
        defer { letGo() }
        return switch stage {
        case .none: nil
        case .pressed: .start
        case .holding: .send
        }
    }

    /// Also when the system took the finger away, for example for a call. What was said is kept, and never sent by itself.
    mutating func letGo() { (stage, drag) = (.none, nil) }
}

struct MicButton: View {
    @Binding var hold: HoldToRecord
    let onAction: (HoldToRecord.Action) -> Void
    @Environment(\.isEnabled) private var isEnabled
    @GestureState private var finger: CGSize?

    var body: some View {
        ZStack {
            // `HeldMic` stands in its place then.
            if hold.drag == nil { ComposerSymbol(name: "mic.fill").transition(.opacity) }
        }
        .frame(width: Hit.min, height: Hit.min)
        .contentShape(.circle)
        .allowsHitTesting(isEnabled)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($finger) { g, state, _ in state = g.translation }
            .onEnded { _ in hold.up().map(onAction) })
        .onChange(of: finger) { old, new in
            // At a real end `up` comes in the same moment, and it must be the first.
            guard let new else {
                Task { if finger == nil { hold.letGo() } }
                return
            }
            if old == nil { hold.down() } else { hold.move(to: new).map(onAction) }
        }
        .task(id: hold.isPressed) {
            guard hold.isPressed, (try? await Task.sleep(for: HoldToRecord.delay)) != nil else { return }
            hold.hold(at: finger ?? .zero).map(onAction)
        }
        .accessibilityElement()
        .accessibilityLabel("Sesli mesaj kaydet")
        .accessibilityAddTraits([.isButton, .startsMediaSession])
        .accessibilityAction { onAction(.start) }
        .accessibilityShowsLargeContentViewer { Label("Sesli mesaj kaydet", systemImage: "mic.fill") }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

/// The microphone while it is held: large, and following the finger along one of the two ways.
struct HeldMic: View {
    let drag: CGSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isUp = drag.height < drag.width
        ZStack(alignment: .bottom) {
            LockHint(progress: drag.height / HoldToRecord.lockAt).padding(.bottom, 80).transition(.opacity)
            Image(systemName: "mic.fill")
                .font(.title2).foregroundStyle(Color.onAccent)
                .frame(width: 64, height: 64)
                .background(Color.accentColor, in: .circle)
                .offset(x: isUp ? 0 : min(0, max(HoldToRecord.cancelAt, drag.width)), y: isUp ? min(0, max(HoldToRecord.lockAt, drag.height)) : 0)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
        }
        .fixedSize()
        .padding(-10)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct LockHint: View {
    let progress: CGFloat

    var body: some View {
        VStack(spacing: Space.m) {
            Image(systemName: "lock.fill").font(.body)
            Image(systemName: "chevron.up").font(.footnote.weight(.semibold)).opacity(1 - min(1, max(0, progress)))
        }
        .foregroundStyle(Color.meta)
        .frame(width: Hit.min, height: 72)
        .floating(in: .capsule)
    }
}

/// In place of the message field while the microphone is held.
struct HoldLine: View {
    let recorder: VoiceRecorder
    let drag: CGSize

    var body: some View {
        HStack(spacing: Space.m) {
            RecordingDot()
            RecordedTime(recorder: recorder)
            Spacer(minLength: 0)
            Label("iptal için kaydır", systemImage: "chevron.left")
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
                Button("Kaydı durdur", systemImage: "stop.fill") { recorder.interrupt() }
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
