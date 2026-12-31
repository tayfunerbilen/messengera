import EraCore
import UIKit

enum Initials {
    static func of(_ name: String) -> String {
        let words = name.split { !$0.isLetter && !$0.isNumber }
        guard !words.isEmpty else { return String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1)) }
        return words.prefix(2).compactMap(\.first).map { String($0).uppercased(with: Language.current.locale) }.joined()
    }
}

/// The picture of a chat for the system. The app draws the same in its `Avatar`.
enum AvatarPicture {
    /// `ChatAvatar.color` is an index into it, so the order never changes. White is readable on each of them.
    static let colors: [UInt32] = [0x0866FF, 0x4A58C4, 0x8A46A2, 0xB54E28, 0x3B7A35, 0x1F4E8C, 0xBD3C64, 0x5F677A]

    /// The colour a chat has by itself.
    static func color(of id: String) -> Int {
        // Swift's own hash changes with every launch.
        let h = id.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        // The low bits alone are too similar for similar ids.
        return Int((h ^ (h >> 11) ^ (h >> 21)) % UInt32(colors.count))
    }

    /// A full square; the system cuts it round.
    static func draw(_ id: String, name: String, emoji: String? = nil, color: Int? = nil, photo: UIImage? = nil, side: CGFloat = 180) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let all = CGRect(x: 0, y: 0, width: side, height: side)
        return UIGraphicsImageRenderer(size: all.size, format: format).image { context in
            if let photo { return photo.draw(in: all) }
            let hex = colors[color.flatMap { colors.indices.contains($0) ? $0 : nil } ?? self.color(of: id)]
            UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1).setFill()
            context.fill(all)
            let system = UIFont.systemFont(ofSize: side * 0.4, weight: .semibold)
            let font = emoji == nil ? system.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: 0) } ?? system : .systemFont(ofSize: side * 0.55)
            let words = NSAttributedString(string: emoji ?? Initials.of(name), attributes: [.font: font, .foregroundColor: UIColor.white]), size = words.size()
            words.draw(at: CGPoint(x: (side - size.width) / 2, y: (side - size.height) / 2))
        }
    }
}
