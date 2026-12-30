import EraCore
import Foundation
import UniformTypeIdentifiers

/// What the app says and shows about a file. Its name comes from the Mac and is not trusted.
extension Attachment {
    /// Shown as a picture and opened in the viewer.
    var isVisual: Bool { kind == .image || kind == .video }
    /// The blob with the picture that stands for it.
    var picture: String? { kind == .video ? poster : kind == .image ? id : nil }
    var seconds: Double { Double(durationMs ?? 0) / 1000 }

    /// The name without a path and without characters that would change how it reads, such as those that turn "exe.pdf" around.
    var title: String {
        // A colon is an ordinary sign on the Mac, often in times. Finder shows it as "/", and other systems do not take it.
        let last = name.split { "/\\".contains($0) }.last?.replacing(":", with: "-") ?? ""
        let shown = String(String.UnicodeScalarView(last.unicodeScalars.filter {
            $0 == "\u{200D}" || ![.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
        })).trimmed
        return shown.allSatisfy { $0 == "." } ? "Dosya" : shown
    }

    /// The name of a copy for players and other apps, which look at the extension.
    var fileName: String {
        let name = title.hasPrefix(".") ? "Dosya" + title : title
        let parts = name as NSString, fitting = extensions
        var stem = parts.deletingPathExtension, end = parts.pathExtension
        if end.isEmpty || kind != .file && !fitting.contains(end.lowercased()) { end = fitting.first ?? end }
        // A name may have 255 bytes.
        while stem.utf8.count > 200 { stem.removeLast() }
        return end.isEmpty || end.utf8.count > 40 ? stem : "\(stem).\(end)"
    }

    private var extensions: [String] {
        switch mime {
        // The system calls both `mp4`, and that would be a video.
        case "audio/mp4": ["m4a"]
        case "image/jpeg": ["jpg", "jpeg"]
        default: UTType(mimeType: mime)?.tags[.filenameExtension] ?? []
        }
    }

    /// "PDF · 1,2 MB"
    var details: String {
        let end = (fileName as NSString).pathExtension
        let size = Int64(size).formatted(.byteCount(style: .file).locale(Locale(identifier: "tr_TR")))
        return (1...5).contains(end.count) ? "\(end.uppercased(with: Locale(identifier: "en_US"))) · \(size)" : size
    }

    /// For lists and rows.
    var symbol: String {
        switch kind {
        case .image: "camera.fill"
        case .video: "video.fill"
        case .audio: "music.note"
        case .file: Self.symbols.first { type?.conforms(to: $0.0) == true }?.1 ?? "doc.fill"
        }
    }

    private var type: UTType? { UTType(filenameExtension: (fileName as NSString).pathExtension) ?? UTType(mimeType: mime) }

    /// The first that fits: a table is also a composite document, and program code is also text.
    private static let symbols: [(UTType, String)] = [
        (.pdf, "doc.richtext.fill"), (.spreadsheet, "tablecells.fill"), (.commaSeparatedText, "tablecells.fill"), (.presentation, "chart.bar.doc.horizontal.fill"),
        (.image, "photo.fill"), (.audio, "music.note"), (.movie, "film.fill"), (.archive, "archivebox.fill"),
        (.sourceCode, "curlybraces"), (.json, "curlybraces"), (.html, "globe"), (.text, "doc.text.fill"), (.compositeContent, "doc.text.fill"),
    ]

    var word: String {
        switch kind {
        case .image: "Fotoğraf"
        case .video: "Video"
        case .audio: "Ses kaydı"
        case .file: "Dosya"
        }
    }

    /// Why it cannot be shown.
    func text(for failure: ImageStore.Failure) -> String {
        let (its, it) = switch kind {
        case .image: ("Fotoğrafın", "Fotoğraf")
        case .video: ("Videonun", "Video")
        case .audio: ("Ses kaydının", "Ses kaydı")
        case .file: ("Dosyanın", "Dosya")
        }
        return switch failure {
        case .gone: "\(its) süresi dolmuş"
        case .unreadable: "\(it) açılamadı"
        case .offline: "\(it) indirilemedi"
        }
    }

    /// In minutes and seconds, for VoiceOver.
    static func spoken(_ seconds: Double) -> String {
        Duration.seconds(max(1, Int(seconds.rounded()))).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide).locale(Locale(identifier: "tr_TR")))
    }
}

extension [Attachment] {
    /// Before the words of a chat list.
    var symbol: String? {
        guard let first else { return nil }
        // The signs of single types cannot be told apart at this size.
        return Set(map(\.kind)).count > 1 ? "paperclip" : first.kind != .file ? first.symbol : count > 1 ? "doc.on.doc.fill" : "doc.fill"
    }

    /// One of several, for VoiceOver: "Video 2 / 3, 42 saniye".
    func spoken(_ index: Int) -> String {
        let a = self[index], place = count > 1 ? "\(a.word) \(index + 1) / \(count)" : a.word
        return a.durationMs == nil ? place : "\(place), \(Attachment.spoken(a.seconds))"
    }

    /// One word for all of them, in the middle of a sentence.
    var word: String {
        let kinds = Set(map(\.kind))
        return (kinds.count == 1 ? self[0].word : "Dosya").lowercased(with: Locale(identifier: "tr_TR"))
    }
}
