import EraCore
import SwiftUI

/// The call, laid out like the one of the iPhone and always dark.
struct CallView: View {
    @Environment(AppModel.self) private var model
    /// Kept for the moment in which the screen says that the call is over.
    @State private var lastPictures: [Attachment] = []

    var body: some View {
        // The outer one knows the safe area, the inner one the whole window.
        GeometryReader { safe in
            GeometryReader { window in
                if let scene = CallScene(model, lastPictures: lastPictures) {
                    CallScreen(scene: scene, insets: safe.safeAreaInsets,
                               layout: CallLayout(window: window.size, insets: safe.safeAreaInsets, fold: window.fold, hasPictures: !scene.pictures.isEmpty))
                        .onChange(of: scene.pictures, initial: true) { if scene.call != nil { lastPictures = scene.pictures } }
                        .modifier(CallFeedback(scene: scene))
                }
            }
            .ignoresSafeArea()
        }
        .background(.black)
        .foregroundStyle(.white)
        .tint(.white)
        .preferredColorScheme(.dark)
    }
}

/// Everything the call screen shows, also for a moment after the call.
struct CallScene: Equatable {
    /// Nil when it is over.
    var call: CallMachine.Active?
    var stage: CallStage
    var session: String
    /// Of the chat as it is called today.
    var name: String
    var note = CallNote()
    var pictures: [Attachment] = []

    var isUnreachable: Bool { stage == .ended(.unreachable) }
    var isInTrouble: Bool { call == nil || stage == .reconnecting }

    @MainActor init?(_ model: AppModel, lastPictures: [Attachment]) {
        guard let stage = model.callStage, let ring = model.calls.call?.ring ?? model.calls.ended?.ring else { return nil }
        self.stage = stage
        call = model.calls.call
        session = ring.sessionId
        name = model.store.rows.first { $0.id == ring.sessionId }?.name ?? ring.callerName
        if let call {
            let card = model.callRequestId.flatMap { model.store.card($0) }
            note = CallNote(call: call, card: card)
            pictures = card?.request.attachments.filter { $0.kind == .image } ?? []
        } else if !isUnreachable {
            pictures = lastPictures
        }
    }
}

private struct CallScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let scene: CallScene
    let insets: EdgeInsets
    let layout: CallLayout
    @State private var picture: String?
    @State private var showsControls = true

    var body: some View {
        let isOverPicture = !scene.pictures.isEmpty && layout.aside == nil
        ZStack(alignment: .topLeading) {
            CallBackground(color: AvatarColor.of(scene.session, look: model.store.avatars[scene.session]), isSpeaking: scene.stage == .talking(.speaking))
            if !scene.pictures.isEmpty {
                GeometryReader { window in
                    CallPictures(pictures: scene.pictures, current: $picture) { if isOverPicture { withAnimation(.fade) { showsControls.toggle() } } }
                        .overlay(alignment: .bottom) {
                            if !isOverPicture { PageDots(pictures: scene.pictures, current: picture).padding(Space.m).background(.black.opacity(0.4), in: .capsule).padding(insets.bottom + Space.m) }
                        }
                        .place(in: layout.aside ?? CGRect(origin: .zero, size: window.size))
                }
            } else if let aside = layout.aside {
                CallFace(scene: scene).padding(Space.xxl).place(in: aside)
            }
            if isOverPicture {
                PictureControls(scene: scene, insets: insets, margin: layout.margin, picture: picture)
                    .place(in: layout.column)
                    .modifier(Hideable(isHidden: !showsControls))
            } else {
                CallColumn(scene: scene, layout: layout, picture: picture).place(in: layout.column)
            }
        }
        .statusBarHidden(isOverPicture && !showsControls)
        .animation(Motion.settle(reduceMotion), value: scene.note)
        .animation(.fade, value: scene.stage)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { if scene.call != nil { model.showChatDuringCall() } else { model.closeEndedCall() } }
        .accessibilityAction(.magicTap) { if scene.call != nil { model.calls.hangUp() } else { model.closeEndedCall() } }
        // Something new is asked or has happened.
        .onChange(of: scene.note) { showsControls = true }
        .onChange(of: scene.isInTrouble) { showsControls = true }
        .onChange(of: scene.pictures.map(\.id), initial: true) { show(scene.call?.imageNumber) }
        .onChange(of: scene.call?.imageNumber) { _, number in if let number { withAnimation(Motion.settle(reduceMotion)) { show(number) } } }
    }

    private func show(_ number: Int?) {
        if scene.call != nil { picture = (scene.pictures.first { $0.number == number } ?? scene.pictures.first)?.id }
    }
}

/// VoiceOver could not find hidden buttons again, so there they stay.
private struct Hideable: ViewModifier {
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOver
    let isHidden: Bool

    func body(content: Content) -> some View {
        let isHidden = isHidden && !isVoiceOver
        content.opacity(isHidden ? 0 : 1).allowsHitTesting(!isHidden)
    }
}

/// Time, name, mascot or question, and the buttons.
private struct CallColumn: View {
    let scene: CallScene
    let layout: CallLayout
    let picture: String?

    /// The question that stands where the face would be.
    private var card: RequestCardModel? { scene.note.pictureChoice(picture, of: scene.pictures) == nil ? scene.note.card : nil }
    /// Then it is above the name, unless it has a side of its own.
    private var hasSmallFace: Bool { card != nil && !layout.isLow && (layout.aside == nil || !scene.pictures.isEmpty) }

    var body: some View {
        VStack(spacing: Space.xl) {
            CallHeader(scene: scene, isSmall: layout.isLow, hasFace: hasSmallFace).padding(.top, hasSmallFace ? Space.m : 20)
            if let card {
                CallDecision(card: card, session: scene.session).frame(maxHeight: .infinity, alignment: .top).transition(.opacity)
            } else if layout.aside == nil || !scene.pictures.isEmpty {
                CallFace(scene: scene).transition(.opacity)
            } else {
                Spacer(minLength: 0)
            }
            PictureChoice(note: scene.note, picture: picture, pictures: scene.pictures)
            CallControls(scene: scene, isSmall: layout.isLow, isOneRow: layout.isFlat).padding(.bottom, layout.isLow ? Space.xl : 28)
        }
        .padding(.horizontal, layout.margin)
        .frame(maxWidth: 440)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct CallBackground: View {
    @Environment(AppModel.self) private var model
    let color: Color
    let isSpeaking: Bool

    var body: some View {
        ZStack {
            color
            // White stands on it, and so does the blue of the mascot.
            LinearGradient(colors: [.black.opacity(0.56), .black.opacity(0.66), .black.opacity(0.86)], startPoint: .top, endPoint: .bottom)
        }
        .contentShape(.rect)
        .onTapGesture { model.calls.interrupt() }
        .accessibilityElement()
        .accessibilityHidden(!isSpeaking)
        .accessibilityLabel("Interrupt")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.calls.interrupt() }
        .accessibilitySortPriority(-1)
    }
}

/// The mascot is who the user talks to: it speaks with the voice of the call, listens and thinks. As large as the room allows.
private struct CallFace: View {
    let scene: CallScene
    /// It rings and jumps there.
    private static let room: CGFloat = 28

    var body: some View {
        GeometryReader { room in
            let size = min(MascotSize.call, room.size.height - 2 * Self.room, room.size.width - 2 * Self.room)
            if size > 40 { CallMascot(stage: scene.stage, size: size).frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .allowsHitTesting(false)
    }
}

struct CallMascot: View {
    @Environment(AppModel.self) private var model
    let stage: CallStage
    let size: CGFloat

    var body: some View {
        let calls = model.calls
        Mascot(mood: MascotMood(stage), size: size) {
            switch stage {
            case .talking(.speaking): calls.meter.voice
            // Nothing measures while the microphone is off, and the last level would stay.
            case .talking(.listening): calls.call?.isMuted == true ? 0 : calls.meter.levels.last ?? 0
            default: 0
            }
        }
    }
}

extension MascotMood {
    init(_ stage: CallStage) {
        self = switch stage {
        case .connecting, .talking(nil), .ended(.busy): .idle
        case .ringing: .calling
        case .talking(.speaking): .talking
        case .talking(.listening): .listening
        case .talking(.thinking): .thinking
        case .reconnecting: .working
        case .ended(.over): .happy
        case .ended(.broken), .ended(.unreachable): .sad
        }
    }
}

extension View {
    func place(in r: CGRect) -> some View { frame(width: max(0, r.width), height: max(0, r.height)).offset(x: r.minX, y: r.minY) }
}

/// What the call screen does besides drawing: vibrations, announcements, and a display that stays on while there is something to read.
private struct CallFeedback: ViewModifier {
    let scene: CallScene

    func body(content: Content) -> some View {
        content
            .onChange(of: scene.stage) { old, new in
                switch (old, new) {
                case (.connecting, .talking), (.ringing, .talking): play(.light)
                case (_, .ended(.broken)): play(.error)
                default: break
                }
                if case .talking = new { return }
                if let text = CallStatus.text(new) { AccessibilityNotification.Announcement(text).post() }
            }
            .onChange(of: scene.call?.needsScreen == true && scene.note.card != nil) { _, isNeeded in if isNeeded { play(.warning) } }
            .onChange(of: scene.call != nil && (scene.note.card != nil || !scene.pictures.isEmpty), initial: true) { _, isRead in
                UIApplication.shared.isIdleTimerDisabled = isRead
            }
    }

    private func play(_ haptic: Haptic) { if scene.call?.phase != .listening { haptic.play() } }
}
