import CoreGraphics
import CoreText
import EraCore
import Foundation

/// A video from the phone. Claude cannot watch one, so it also gets pictures of it: many moments on a few sheets, each with its time.
struct PhoneVideo: Codable, Sendable, Equatable {
    var path: String
    var seconds: Double
    var sheets: [String]

    private static let maxSheets = 3

    static func store(_ data: Data, home: EraHome) async throws -> PhoneVideo {
        func file(_ ext: String) -> URL { home.inbox.appendingPathComponent("\(UUID().uuidString.lowercased()).\(ext)") }
        let url = file("mp4")
        try SafeFile.write(data, to: url)
        guard let source = await MediaSource(url), source.canDecodeVideo, let shown = source.shown else {
            try? FileManager.default.removeItem(at: url)
            throw EraFailure(tx("The video couldn't be opened.", tr: "Video açılamadı."))
        }
        // Upright ones stand beside each other in two rows, wide ones in four.
        let columns = shown.height > shown.width ? 4 : 2, rows = 8 / columns
        let side = Double(Pictures.maxPixels), scale = min(1, side / Double(columns) / shown.width, side / Double(rows) / shown.height)
        let cell = CGSize(width: max(1, (shown.width * scale).rounded(.down)), height: max(1, (shown.height * scale).rounded(.down)))
        let count = min(8 * maxSheets, max(1, Int(source.seconds * 4)))
        var sheets: [String] = []
        for first in stride(from: 0, to: count, by: 8) {
            let part = first..<min(first + 8, count), lines = (part.count + columns - 1) / columns
            let width = Int(cell.width) * min(columns, part.count), height = Int(cell.height) * lines
            guard let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { break }
            var isEmpty = true
            for i in part {
                let time = source.seconds * (Double(i) + 0.5) / Double(count)
                guard let frame = await source.still(at: time, maxPixels: Int(max(cell.width, cell.height))) else { continue }
                isEmpty = false
                let n = i - first
                let place = CGRect(x: cell.width * Double(n % columns), y: Double(height) - cell.height * Double(n / columns + 1), width: cell.width, height: cell.height)
                c.draw(frame, in: place)
                label(String(format: tx("%.1f s", tr: "%.1f sn"), time), in: c, at: CGPoint(x: place.minX, y: place.maxY))
            }
            guard !isEmpty, let image = c.makeImage(), let jpeg = Pictures.jpeg(image) else { continue }
            let sheet = file("jpg")
            try SafeFile.write(jpeg, to: sheet)
            sheets.append(sheet.path)
        }
        return PhoneVideo(path: url.path, seconds: source.seconds, sheets: sheets)
    }

    private static func label(_ text: String, in c: CGContext, at corner: CGPoint) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, 22, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: 1),
        ]))
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        c.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.7))
        c.fill(CGRect(x: corner.x, y: corner.y - 32, width: width + 14, height: 32))
        c.textPosition = CGPoint(x: corner.x + 7, y: corner.y - 24)
        CTLineDraw(line, c)
    }

    /// For the session. The plugin explains it by these words.
    var words: String {
        let isShort = seconds < 90, n = isShort ? max(1, Int(seconds.rounded())) : Int((seconds / 60).rounded()), all = sheets.joined(separator: ", ")
        let looks = sheets.isEmpty ? "" : tx(" Frames from the video, in order: \(all).", tr: " Videodan kareler, sırayla: \(all).")
        return tx("[I sent \([8, 11, 18].contains(n) || 80...89 ~= n ? "an" : "a") \(n)-\(isShort ? "second" : "minute") video from the phone.\(looks) The video itself: \(path)]",
                  tr: "[Telefondan \(n) \(isShort ? "saniyelik" : "dakikalık") bir video gönderdim.\(looks) Videonun kendisi: \(path)]")
    }
}
