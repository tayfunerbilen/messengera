import CoreGraphics
import EraCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Pictures are always decoded and written anew, so that nothing but pixels leaves or enters this Mac.
enum Pictures {
    static let maxPixels = 2048
    private static let maxPNG = 3 << 20

    /// The type by content; nil for everything that is not a picture.
    private static func source(_ url: URL) -> (CGImageSource, UTType)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
              let type = (CGImageSourceGetType(source) as String?).flatMap({ UTType($0) }), type.conforms(to: .image) else { return nil }
        return (source, type)
    }
    static func isPicture(_ url: URL) -> Bool { source(url) != nil }

    /// A GIF that moves.
    static func animation(at url: URL) -> CGImageSource? {
        source(url).flatMap { $1 == .gif && CGImageSourceGetCount($0) > 1 ? $0 : nil }
    }

    /// Nil when it is no picture. Scaled down and without metadata.
    static func prepare(_ url: URL) -> Prepared? {
        guard let image = image(at: url) else { return nil }
        let stem = url.deletingPathExtension().lastPathComponent
        // Screenshots stay sharp as PNG; photos and heavy images become JPEG.
        let isPhoto = ["jpg", "jpeg", "heic", "heif"].contains(url.pathExtension.lowercased())
        if !isPhoto, let png = encode(image, .png), png.count <= maxPNG {
            return Prepared(data: png, name: stem + ".png", mime: "image/png", width: image.width, height: image.height)
        }
        return jpeg(image).map { Prepared(data: $0, name: stem + ".jpg", mime: "image/jpeg", width: image.width, height: image.height) }
    }

    /// The same for a picture that is no file, and a small square of its middle.
    static func prepare(_ data: Data, name: String, home: EraHome) -> Prepared? { withFile(data, name: name, home: home, prepare) }
    static func preview(_ data: Data, home: EraHome) -> Data? {
        withFile(data, name: "p", home: home) { url in
            guard let source = source(url)?.0, let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 480,
            ] as CFDictionary) else { return nil }
            let side = min(image.width, image.height), to = 108
            guard let cut = image.cropping(to: CGRect(x: (image.width - side) / 2, y: (image.height - side) / 2, width: side, height: side)),
                  let c = CGContext(data: nil, width: to, height: to, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            let all = CGRect(x: 0, y: 0, width: to, height: to)
            c.setFillColor(.white)
            c.fill(all)
            c.interpolationQuality = .high
            c.draw(cut, in: all)
            return c.makeImage().flatMap { encode($0, .jpeg, quality: 0.6) }
        }
    }
    private static func withFile<T>(_ data: Data, name: String, home: EraHome, _ work: (URL) -> T?) -> T? {
        let place = home.temp.appendingPathComponent(UUID().uuidString), url = place.appendingPathComponent((name as NSString).lastPathComponent)
        defer { try? FileManager.default.removeItem(at: place) }
        guard (try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil,
              (try? SafeFile.write(data, to: url)) != nil else { return nil }
        return work(url)
    }

    /// A picture from the phone. Returns its path.
    static func store(_ data: Data, id: String, home: EraHome) throws -> String {
        let raw = home.temp.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: raw) }
        try SafeFile.write(data, to: raw)
        guard let image = image(at: raw), let jpeg = jpeg(image) else { throw EraFailure(tx("The photo couldn't be opened.", tr: "Fotoğraf açılamadı.")) }
        let file = home.inbox.appendingPathComponent("\(id).jpg")
        try SafeFile.write(jpeg, to: file)
        return file.path
    }

    static func jpeg(_ image: CGImage) -> Data? { encode(opaque(image) ?? image, .jpeg) }

    /// Decodes with the camera orientation applied, at most `maxPixels` on the long side.
    private static func image(at url: URL) -> CGImage? {
        guard let (source, _) = source(url) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let long = max(props?[kCGImagePropertyPixelWidth] as? Int ?? 0, props?[kCGImagePropertyPixelHeight] as? Int ?? 0)
        guard long > 0 else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(long, maxPixels),
        ] as CFDictionary)
    }

    private static func opaque(_ image: CGImage) -> CGImage? {
        guard let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let all = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        c.setFillColor(.white)
        c.fill(all)
        c.draw(image, in: all)
        return c.makeImage()
    }

    /// Only the pixels are written, so location, camera and author fields are gone.
    private static func encode(_ image: CGImage, _ type: UTType, quality: Double = 0.85) -> Data? {
        let data = NSMutableData()
        guard let d = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(d, image, type == .jpeg ? [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary : nil)
        return CGImageDestinationFinalize(d) ? data as Data : nil
    }
}
