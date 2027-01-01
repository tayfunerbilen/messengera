import EraCore
import SwiftUI
import UIKit

/// The content of the bubble of a voice message: play, the waveform, how long it is, and what was said once the Mac has written it down.
struct VoiceNoteView: View {
    @Environment(ListPlace.self) private var place: ListPlace?
    @ScaledMetric(relativeTo: .subheadline) private var width = 216.0
    let note: VoiceNote
    let isOwn: Bool
    let transcript: String
    let messageId: String
    let load: @Sendable () async throws -> Data
    /// Leaves room for this one.
    var footer: BubbleFooter?
    @State private var showsAll = false
    /// Heights of the words with at most six lines, and of all of them. Measured apart from what is shown, which depends on them.
    @State private var short: CGFloat = 0
    @State private var whole: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SoundTrack(id: messageId, levels: note.levels, seconds: Double(note.durationMs) / 1000, isOwn: isOwn, load: load)
            if !words.isEmpty { VStack(alignment: .leading, spacing: 0) { said } }
        }
        .frame(idealWidth: width, maxWidth: width, alignment: .leading)
    }

    private static let lines = 6

    /// What could not be understood is not shown as if it had been said.
    private var words: String { note.isUnclear == true ? "" : transcript.trimmed }

    @ViewBuilder private var said: some View {
        let text = AgentText.linked(words), isCut = !showsAll && whole > short + 1
        Text(isCut ? text : text + room)
            // The time may need a line of its own below six full ones.
            .lineLimit(showsAll || short > 0 && !isCut ? nil : Self.lines)
            .fixedSize(horizontal: false, vertical: true)
            .background(alignment: .top) {
                ZStack(alignment: .top) {
                    Text(text).lineLimit(Self.lines).fixedSize(horizontal: false, vertical: true).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { short = $0 }
                    Text(text).fixedSize(horizontal: false, vertical: true).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { whole = $0 }
                }
                .hidden()
            }
            .font(.transcript)
            .accessibilityLabel(Text(text))
        if isCut {
            // Large text leaves no room for the time beside the button.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.m) { showAll.fixedSize(); footer?.hidden() }
                VStack(alignment: .leading, spacing: Space.m) { showAll; footer?.hidden() }
            }
        }
    }

    private var showAll: some View { ShowAllButton { place?.hold(); showsAll = true } }

    private var room: AttributedString { footer?.room ?? AttributedString() }
}

/// Play, the waveform and how long it is: a voice message, or a sound with its name.
struct SoundTrack: View {
    @Environment(AppModel.self) private var model
    /// For the player.
    let id: String
    var title: String?
    let levels: [Int]
    let seconds: Double
    var isOwn = false
    /// Why it cannot be played.
    var failure: ImageStore.Failure?
    /// In a list of files, where the time of the message does not stand below.
    var date: String?
    /// Nil when the bubble places it.
    var footer: BubbleFooter?
    let load: @Sendable () async throws -> Data

    var body: some View {
        HStack(alignment: .top, spacing: Space.m) {
            PlayButton(id: id, title: title, failure: failure, load: load)
            VStack(alignment: .leading, spacing: 1) {
                if let title { Text(verbatim: title).font(.fileName).foregroundStyle(Color(.label)).lineLimit(1).truncationMode(.middle) }
                PlayedWaveform(id: id, levels: levels, seconds: seconds, isOwn: isOwn).frame(height: title == nil ? 36 : 30)
                    // The speed button takes touches from further away, but not from here.
                    .zIndex(1)
                RowLine(footer: footer) {
                    HStack(spacing: Space.s) {
                        if let failure {
                            Text(verbatim: failure.text).font(.footer).foregroundStyle(Color.danger)
                        } else {
                            PlayedTime(id: id, seconds: seconds).font(.footer).foregroundStyle(Color.meta)
                            // Below a transcript the row belongs to the speed alone, otherwise the time of the message stands at its end.
                            if isUnderWay { SpeedButton(id: id, isFile: title != nil) }
                        }
                        if let date { Text(verbatim: "· " + date).font(.footer).foregroundStyle(Color.meta) }
                    }
                }
                .frame(minHeight: 18)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: "\(title.map { String(localized: "Audio, \($0)") } ?? String(localized: "Voice message")), \(Attachment.spoken(seconds))"))
        .accessibilityValue(Text(verbatim: failure?.text ?? (isUnderWay ? CallTime.clock(Int(player.position(id))) : "")))
        .accessibilityAddTraits([.isButton, .startsMediaSession])
        .accessibilityAction { player.toggle(id, title: title, load: load) }
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 5.0 : -5
            player.seek(id, to: (player.position(id) + step) / max(seconds, 1), of: seconds)
        }
        .accessibilityAction(named: Text("Speed: \(SpeedButton.name(player.rate(id, isFile: title != nil)))")) { player.nextRate(id, isFile: title != nil) }
    }

    private var player: VoicePlayer { model.player }
    /// It plays, or was left somewhere in the middle.
    private var isUnderWay: Bool { player.isPlaying(id) || player.position(id) > 0 }
}

/// Play and pause; a second look for a voice message that could not be loaded.
struct PlayButton: View {
    @Environment(AppModel.self) private var model
    let id: String
    /// Of a sound that Claude sent.
    var title: String?
    var side: CGFloat = 36
    /// It could not be fetched before anybody wanted to hear it.
    var failure: ImageStore.Failure?
    let load: @Sendable () async throws -> Data

    var body: some View {
        let player = model.player, isLoading = player.playing == id && player.isLoading
        Button { player.toggle(id, title: title, load: load) } label: {
            Image(systemName: player.isPlaying(id) ? "pause.fill" : player.failed == id || failure == .offline ? "arrow.clockwise" : "play.fill")
                .font(.system(size: side * 0.44, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .opacity(isLoading ? 0 : 1)
                .overlay { if isLoading { ProgressView().controlSize(.small).tint(Color.onAccent) } }
                .foregroundStyle(Color.onAccent)
                .frame(width: side, height: side)
                .background(Color.accentColor, in: .circle)
                .contentShape(.circle.inset(by: (side - Hit.min) / 2))
        }
        .buttonStyle(.plain)
        .disabled(!isUsable)
        .opacity(isUsable ? 1 : 0.4)
        .accessibilityLabel(player.isPlaying(id) ? "Pause" : "Play")
    }

    /// A call has the sound for itself.
    private var isUsable: Bool { model.calls.call == nil && (failure == nil || failure == .offline) }
}

/// The waveform fills up while its sound plays. Dragging over it goes to another place.
struct PlayedWaveform: View {
    @Environment(AppModel.self) private var model
    let id: String
    let levels: [Int]
    let seconds: Double
    var isOwn = false
    @State private var width: CGFloat = 1
    @State private var dragged: Double?

    var body: some View {
        Playhead(id: id) { at in
            WaveformView(levels: levels, progress: dragged ?? at / max(seconds, 0.1), isOwn: isOwn)
        }
        .contentShape(.rect)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 1) }
        .background { GeometryReader { Color.clear.preference(key: SeekArea.self, value: [$0.frame(in: .named(SeekArea.space))]) } }
        .modifier(SeekPan(moved: { dragged = min(max($0 / width, 0), 1) }, ended: { isCancelled in
            if !isCancelled, let dragged { model.player.seek(id, to: dragged, of: seconds) }
            dragged = nil
        }))
    }
}

/// Where the waveforms of a message are. The swipe that answers the message leaves them alone: of two gestures SwiftUI takes the outer one.
struct SeekArea: PreferenceKey {
    static let space = "message"
    static let defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) { value += nextValue() }
}

/// Follows a finger that moves sideways. Up and down belongs to the chat.
private struct SeekPan: ViewModifier {
    let moved: (_ x: CGFloat) -> Void
    /// True: the system took the touch away.
    let ended: (Bool) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.gesture(SeekPanGesture(moved: moved, ended: ended))
        } else {
            content.gesture(DragGesture(minimumDistance: 12)
                .onChanged { if abs($0.translation.width) > abs($0.translation.height) { moved($0.location.x) } }
                .onEnded { _ in ended(false) })
        }
    }
}

@available(iOS 18, *)
private struct SeekPanGesture: UIGestureRecognizerRepresentable {
    let moved: (CGFloat) -> Void
    let ended: (Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> SeekPanDelegate { SeekPanDelegate() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        switch pan.state {
        case .began, .changed: moved(context.converter.localLocation.x)
        case .ended: ended(false)
        case .cancelled, .failed: ended(true)
        default: break
        }
    }
}

final class SeekPanDelegate: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let pan = gesture as? UIPanGestureRecognizer else { return false }
        return Self.isMeant(pan.velocity(in: pan.view))
    }

    static func isMeant(_ direction: CGPoint) -> Bool { abs(direction.x) > abs(direction.y) }

    /// The chat does not scroll before it is clear that this is not meant.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { other is UIPanGestureRecognizer }
}

/// How long it is; once it was started, how far it has come.
struct PlayedTime: View {
    let id: String
    let seconds: Double

    var body: some View {
        Playhead(id: id) { at in
            Text(verbatim: CallTime.clock(at > 0 ? Int(at) : Self.whole(seconds))).fixedSize()
        }
    }

    static func whole(_ seconds: Double) -> Int { max(1, Int(seconds.rounded())) }
}

/// Follows the sound while it plays, and only then.
private struct Playhead<Content: View>: View {
    @Environment(AppModel.self) private var model
    let id: String
    @ViewBuilder let content: (_ seconds: Double) -> Content

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !model.player.isPlaying(id))) { _ in content(model.player.position(id)) }
    }
}

struct SpeedButton: View {
    @Environment(AppModel.self) private var model
    let id: String
    /// A sound that Claude sent has a speed of its own.
    let isFile: Bool

    var body: some View {
        Button { model.player.nextRate(id, isFile: isFile) } label: {
            Text(verbatim: Self.name(model.player.rate(id, isFile: isFile)) + "x")
                .font(.footer.weight(.semibold)).foregroundStyle(Color.accentText)
                .padding(.horizontal, 7).frame(minWidth: 34, minHeight: 18)
                .background(Color.accentColor.opacity(0.14), in: .capsule)
                .contentShape(.rect.inset(by: -12))
        }
        .buttonStyle(.plain)
    }

    static func name(_ rate: Float) -> String { Double(rate).formatted(.number.locale(Language.formats)) }
}

/// Loudness as bars; the part that was played is coloured.
struct WaveformView: View {
    let levels: [Int]
    let progress: Double
    var isOwn = false
    private static let bar: CGFloat = 2.5, gap: CGFloat = 2, low: CGFloat = 4, high: CGFloat = 26

    var body: some View {
        Canvas { context, size in
            let count = max(1, Int((size.width + Self.gap) / (Self.bar + Self.gap)))
            let bars = Self.bars(levels.loudest(count), count: count, in: size)
            context.fill(bars, with: .color(isOwn ? .waveOwn : .waveTheirs))
            context.clip(to: Path(CGRect(x: 0, y: 0, width: size.width * progress, height: size.height)))
            context.fill(bars, with: .color(.accentColor))
        }
        .frame(minHeight: Self.high)
        .accessibilityHidden(true)
    }

    /// A quiet voice looks like a voice too, and silence stays flat.
    private static func bars(_ levels: [Int], count: Int, in size: CGSize) -> Path {
        let loudest = CGFloat(max(40, levels.max() ?? 0)), step = (size.width - bar) / CGFloat(max(1, count - 1))
        return Path { p in
            for i in 0..<count {
                let level = levels.isEmpty ? 0 : CGFloat(levels[i]) / loudest, height = low + (high - low) * min(1, max(0, level))
                p.addRoundedRect(in: CGRect(x: CGFloat(i) * step, y: (size.height - height) / 2, width: bar, height: height), cornerSize: CGSize(width: bar / 2, height: bar / 2))
            }
        }
    }
}
