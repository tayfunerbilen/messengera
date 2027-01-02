import SwiftUI

/// Every colour, size, letter and movement of the app stands here and nowhere else.
extension Color {
    // Color.accentColor: what can be tapped, and what is unread.
    /// The same as small text, which needs more contrast on the canvas and in an own bubble.
    static let accentText = Color("AccentText")
    static let onAccent = Color("OnAccent")
    /// Behind the bubbles.
    static let canvas = Color("Canvas")
    /// An incoming bubble, a neutral button.
    static let card = Color("Card")
    static let bubbleUser = Color("BubbleUser")
    static let code = Color("Code")
    /// Words of a language; texts; numbers, options and variables; names of commands, functions and types.
    static let codeKeyword = Color("CodeKeyword")
    static let codeString = Color("CodeString")
    static let codeNumber = Color("CodeNumber")
    static let codeName = Color("CodeName")
    static let hairline = Color("Hairline")
    /// Small grey text. The system's own grey is too pale on these backgrounds.
    static let meta = Color("Meta")
    /// Two ticks of a message that was read.
    static let tickRead = Color("TickRead")
    /// Failed, missed, or it destroys something.
    static let danger = Color("Danger")
    /// A session that can be reached.
    static let presence = Color("Presence")
    static let presenceOff = Color("PresenceOff")
    /// As Claude itself shows it.
    static let ultracode = Color("Ultracode")
    /// The part of a voice message that was not played yet.
    static let waveOwn = Color("WaveOwn")
    static let waveTheirs = Color("WaveTheirs")

    static func quoteFill(isOwn: Bool) -> Color { Color(isOwn ? "QuoteOwn" : "QuoteTheirs") }
    static func quoteAccent(isOwn: Bool) -> Color { isOwn ? Color("QuoteAccentOwn") : .accentText }

    // The same in light and dark, because white stands on them.
    static let brand = Color(hex: 0x0866FF)
    static let callGreen = Color(hex: 0x157A3E)
    /// Behind a call, from the top down.
    static let callGround = [Color(hex: 0x0A3478), Color(hex: 0x051B42), Color(hex: 0x020610)]
    static let swipeOrange = Color(hex: 0xB25000)
    static let swipeIndigo = Color(hex: 0x5856D6)

    fileprivate init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// Every chat keeps one colour, so that a caller is recognised before the name is read.
enum AvatarColor {
    static let all = AvatarPicture.colors.map { Color(hex: $0) }
    static let names: [LocalizedStringResource] = ["blue", "indigo", "purple", "orange", "green", "navy", "pink", "gray"]

    static func index(of id: String) -> Int { AvatarPicture.color(of: id) }
    static func of(_ id: String) -> Color { all[index(of: id)] }
    /// The chosen one, else the one the chat has by itself.
    static func of(_ id: String, look: ChatAvatar?) -> Color { look?.color.flatMap { all.indices.contains($0) ? all[$0] : nil } ?? of(id) }
}

/// Follows the iPhone, or stays light or dark on its own.
enum Appearance: String, CaseIterable, Sendable {
    case system, light, dark

    static let key = "appearance"

    static func chosen(_ defaults: UserDefaults = .standard) -> Appearance {
        defaults.string(forKey: key).flatMap(Self.init) ?? .system
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }

    var title: String {
        switch self {
        case .system: String(localized: "System")
        case .light: String(localized: "Light")
        case .dark: String(localized: "Dark")
        }
    }
}

extension Font {
    /// Name in a list.
    static let rowTitle = Font.body.weight(.semibold)
    /// Preview and time in a list.
    static let rowText = Font.subheadline
    static let infoName = Font.title.weight(.bold)
    static let chip = Font.subheadline.weight(.medium)
    static let badge = Font.footnote.weight(.semibold).monospacedDigit()
    static let bubble = Font.body
    /// Time and ticks in a bubble.
    static let footer = Font.caption2.monospacedDigit()
    static let quoteAuthor = Font.footnote.weight(.semibold)
    static let quoteText = Font.footnote
    /// Of a sound or a document in a chat.
    static let fileName = Font.subheadline.weight(.medium)
    /// Below a voice message.
    static let transcript = Font.subheadline
    static let dayLabel = Font.footnote.weight(.medium)
    static let command = Font.system(.footnote, design: .monospaced)
    static let action = Font.body.weight(.semibold)
    static let header = Font.headline
    static let headerStatus = Font.caption
    static let callName = Font.largeTitle.weight(.semibold)
    static let callClock = Font.title3.monospacedDigit()
}

enum Space { static let xs: CGFloat = 2, s: CGFloat = 4, m: CGFloat = 8, l: CGFloat = 12, xl: CGFloat = 16, xxl: CGFloat = 24 }
enum Radius { static let small: CGFloat = 8, photo: CGFloat = 16, bubble: CGFloat = 20, field: CGFloat = 22, button: CGFloat = 24, card: CGFloat = 26 }
enum AvatarSize { static let row: CGFloat = 56, call: CGFloat = 44, header: CGFloat = 36, info: CGFloat = 120 }
/// Of the bubble of the mascot, without the room in which it jumps.
enum MascotSize { static let line: CGFloat = 20, typing: CGFloat = 38, small: CGFloat = 48, empty: CGFloat = 84, welcome: CGFloat = 128, call: CGFloat = 176 }
enum Hit { static let min: CGFloat = 44, button: CGFloat = 48 }

extension Animation {
    /// Buttons, microphone to arrow.
    static let quick = Animation.snappy(duration: 0.2)
    /// A new bubble, the quote above the message field, a card.
    static let settle = Animation.spring(response: 0.3, dampingFraction: 0.85)
    /// The dot of an avatar, controls over photos. Also with Reduce Motion, because nothing moves.
    static let fade = Animation.easeInOut(duration: 0.2)
}

/// Views take their animations from here, with `accessibilityReduceMotion`.
enum Motion {
    static func quick(_ reduceMotion: Bool) -> Animation? { reduceMotion ? nil : .quick }
    static func settle(_ reduceMotion: Bool) -> Animation { reduceMotion ? .fade : .settle }
}
