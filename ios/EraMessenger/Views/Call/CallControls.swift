import AVKit
import SwiftUI

/// Speaker, Message and Mute with the red button below, at the places the iPhone has them. In one row, as in a video call, when something else needs the room.
struct CallControls: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let scene: CallScene
    var isSmall = false
    var isOneRow = false
    var isOverPicture = false

    var body: some View {
        let isOneRow = isOneRow || typeSize.isAccessibilitySize
        FloatingGroup {
            VStack(spacing: isSmall ? Space.xl : Space.xxl) {
                if scene.isUnreachable {
                    // An empty row keeps everything else on the screen where it was.
                    if !isOneRow { button(" ", "xmark", fill: .clear) {}.hidden() }
                    HStack(alignment: .top, spacing: 0) {
                        button(String(localized: "Cancel"), "xmark") { model.closeEndedCall() }
                        button(String(localized: "Call again"), "phone", fill: Color(.systemGreen)) { model.callAgain() }
                    }
                } else {
                    HStack(alignment: .top, spacing: 0) {
                        speaker
                        button(String(localized: "Message"), "message") { model.showChatDuringCall() }
                        button(String(localized: "Mute"), "mic.slash", isOn: scene.call?.isMuted == true) { model.calls.setMuted(scene.call?.isMuted != true) }
                        if isOneRow { hangUp }
                    }
                    if !isOneRow { hangUp }
                }
            }
            .disabled(scene.call == nil && !scene.isUnreachable)
        }
        // Its words would shrink before anything else gives way.
        .fixedSize(horizontal: false, vertical: true)
    }

    private var size: CGFloat { isSmall || isOverPicture || typeSize.isAccessibilitySize ? 62 : 78 }

    private func button(_ title: String, _ symbol: String, isOn: Bool = false, fill: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol) }
            .buttonStyle(CallButtonStyle(size: size, isOn: isOn, fill: fill, isOverPicture: isOverPicture))
            .accessibilityAddTraits(isOn ? .isSelected : [])
            .accessibilityShowsLargeContentViewer { Label(title, systemImage: symbol) }
            .frame(maxWidth: .infinity)
    }

    private var hangUp: some View { button(String(localized: "End"), "phone.down.fill", fill: Color(.systemRed)) { model.calls.hangUp() } }

    /// Switches between the ear and the speaker. With headphones or a car the user chooses from the list of the system.
    @ViewBuilder private var speaker: some View {
        let (title, symbol) = switch model.calls.route {
        case .external(let name, let isCar): (name, isCar ? "car" : "headphones")
        case .earpiece, .speaker: (String(localized: "Speaker"), "speaker.wave.3")
        }
        let button = button(title, symbol, isOn: model.calls.route == .speaker) { model.calls.toggleSpeaker() }
        if model.calls.hasOtherDevices {
            button.accessibilityHidden(true).overlay { RoutePicker(title: title) }
        } else {
            button
        }
    }
}

/// The button of the system that opens its list of devices. Its own picture is invisible.
private struct RoutePicker: UIViewRepresentable {
    let title: String

    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .clear
        v.activeTintColor = .clear
        return v
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {
        view.isUserInteractionEnabled = context.environment.isEnabled
        view.accessibilityLabel = title
    }
}

/// A round button with its word below. The word gives way when the letters are large; VoiceOver still reads it.
private struct CallButtonStyle: ButtonStyle {
    let size: CGFloat
    let isOn: Bool
    let fill: Color?
    let isOverPicture: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(CallButtonLabel(size: size, isOn: isOn, fill: fill, isOverPicture: isOverPicture))
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(.rect)
    }
}

private struct CallButtonLabel: LabelStyle {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.isEnabled) private var isEnabled
    let size: CGFloat
    let isOn: Bool
    let fill: Color?
    let isOverPicture: Bool

    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 7) {
            configuration.icon
                .font(.system(size: size * 0.4))
                .foregroundStyle(isOn ? .black : .white)
                .opacity(opacity)
                .frame(width: size, height: size)
                .modifier(CallButtonFace(fill: (fill ?? (isOn ? .white : nil))?.opacity(opacity), isOverPicture: isOverPicture))
            if !typeSize.isAccessibilitySize {
                configuration.title.font(.subheadline).foregroundStyle(.white.opacity(opacity)).lineLimit(1).minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: true)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            }
        }
        .frame(minWidth: size)
    }

    /// Glass takes no part in the opacity of the view around it.
    private var opacity: Double { isEnabled ? 1 : 0.4 }
}

private struct CallButtonFace: ViewModifier {
    let fill: Color?
    let isOverPicture: Bool

    func body(content: Content) -> some View {
        if let fill {
            content.background(fill, in: .circle)
        } else if isOverPicture {
            content.floatingOverPhoto(in: .circle)
        } else {
            content.floating(in: .circle)
        }
    }
}
