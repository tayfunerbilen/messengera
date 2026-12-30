import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum QRCode {
    /// Rows of modules without a margin; true is dark.
    static func modules(_ text: String) -> [[Bool]]? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "L"
        guard let image = f.outputImage else { return nil }
        let w = Int(image.extent.width), h = Int(image.extent.height)
        var pixels = [UInt8](repeating: 255, count: w * h)
        let context = CIContext(options: [.useSoftwareRenderer: true])
        context.render(image, toBitmap: &pixels, rowBytes: w, bounds: image.extent, format: .L8, colorSpace: CGColorSpace(name: CGColorSpace.linearGray))
        var rows = (0..<h).map { y in (0..<w).map { pixels[y * w + $0] < 128 } }
        func blank(_ r: [Bool]) -> Bool { !r.contains(true) }
        while let r = rows.first, blank(r) { rows.removeFirst() }
        while let r = rows.last, blank(r) { rows.removeLast() }
        guard let left = rows.compactMap({ $0.firstIndex(of: true) }).min(), let right = rows.compactMap({ $0.lastIndex(of: true) }).max() else { return nil }
        return rows.map { Array($0[left...right]) }
    }

    /// Two modules per character cell. Both colours are set explicitly, so dark and light themes look the same.
    static func terminal(_ rows: [[Bool]], margin: Int = 2) -> String {
        let width = (rows.first?.count ?? 0) + margin * 2
        let blank = [Bool](repeating: false, count: width), side = [Bool](repeating: false, count: margin)
        var all = [[Bool]](repeating: blank, count: margin) + rows.map { side + $0 + side } + [[Bool]](repeating: blank, count: margin)
        if all.count % 2 == 1 { all.append(blank) }
        return stride(from: 0, to: all.count, by: 2).map { y in
            let line = zip(all[y], all[y + 1]).map { up, down in up ? (down ? "█" : "▀") : (down ? "▄" : " ") }.joined()
            return "\u{1B}[38;5;16;48;5;231m\(line)\u{1B}[0m"
        }.joined(separator: "\n")
    }

    static func png(_ rows: [[Bool]], scale: Int = 8, margin: Int = 4) -> Data? {
        let n = rows.count, side = (n + margin * 2) * scale
        guard let c = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: side, height: side))
        c.setFillColor(gray: 0, alpha: 1)
        for (y, row) in rows.enumerated() {
            for (x, on) in row.enumerated() where on {
                c.fill(CGRect(x: (x + margin) * scale, y: (n - 1 - y + margin) * scale, width: scale, height: scale))
            }
        }
        let data = NSMutableData()
        guard let image = c.makeImage(), let d = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(d, image, nil)
        return CGImageDestinationFinalize(d) ? data as Data : nil
    }
}
