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
        return shown.allSatisfy { $0 == "." } ? Self.anyWord : shown
    }

    /// The name of a copy for players and other apps, which look at the extension.
    var fileName: String {
        let name = title.hasPrefix(".") ? Self.anyWord + title : title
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

    /// "PDF · 1.2 MB"
    var details: String {
        let end = (fileName as NSString).pathExtension
        let size = Int64(size).formatted(.byteCount(style: .file).locale(Language.formats))
        return (1...5).contains(end.count) ? "\(end.uppercased(with: Locale(identifier: "en_US"))) · \(size)" : size
    }

    /// For lists and rows.
    var symbol: String {
        switch kind {
        case .image: "camera"
        case .video: "video"
        case .audio: "music.note"
        case .file: Self.symbols.first { type?.conforms(to: $0.0) == true }?.1 ?? "doc"
        }
    }

    private var type: UTType? { UTType(filenameExtension: (fileName as NSString).pathExtension) ?? UTType(mimeType: mime) }

    /// The first that fits: a table is also a composite document, and program code is also text.
    private static let symbols: [(UTType, String)] = [
        (.pdf, "doc.richtext"), (.spreadsheet, "tablecells"), (.commaSeparatedText, "tablecells"), (.presentation, "chart.bar.doc.horizontal"),
        (.image, "photo"), (.audio, "music.note"), (.movie, "film"), (.archive, "archivebox"),
        (.sourceCode, "curlybraces"), (.json, "curlybraces"), (.html, "globe"), (.text, "doc.text"), (.compositeContent, "doc.text"),
    ]

    var word: String {
        switch kind {
        case .image: String(localized: "Photo")
        case .video: String(localized: "Video")
        case .audio: String(localized: "Audio")
        case .file: Self.anyWord
        }
    }
    static var anyWord: String { String(localized: "File") }

    /// Why it cannot be shown.
    func text(for failure: ImageStore.Failure) -> String {
        switch (kind, failure) {
        case (.image, .gone): String(localized: "Photo no longer available")
        case (.image, .unreadable): String(localized: "Couldn't open the photo")
        case (.image, .offline): String(localized: "Couldn't download the photo")
        case (.video, .gone): String(localized: "Video no longer available")
        case (.video, .unreadable): String(localized: "Couldn't open the video")
        case (.video, .offline): String(localized: "Couldn't download the video")
        case (.audio, .gone): String(localized: "Audio no longer available")
        case (.audio, .unreadable): String(localized: "Couldn't open the audio")
        case (.audio, .offline): String(localized: "Couldn't download the audio")
        case (.file, .gone): String(localized: "File no longer available")
        case (.file, .unreadable): String(localized: "Couldn't open the file")
        case (.file, .offline): String(localized: "Couldn't download the file")
        }
    }

    static func place(_ word: String, _ number: Int, of count: Int) -> String { String(localized: "\(word) \(number) of \(count)") }

    /// In minutes and seconds, for VoiceOver.
    static func spoken(_ seconds: Double) -> String {
        Duration.seconds(max(1, Int(seconds.rounded()))).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide).locale(Language.formats))
    }
}

extension [Attachment] {
    /// Before the words of a chat list.
    var symbol: String? {
        guard let first else { return nil }
        // The signs of single types cannot be told apart at this size.
        return Set(map(\.kind)).count > 1 ? "paperclip" : first.kind != .file ? first.symbol : count > 1 ? "doc.on.doc" : "doc"
    }

    /// One of several, for VoiceOver: "Video 2 of 3, 42 seconds".
    func spoken(_ index: Int) -> String {
        let a = self[index], place = count > 1 ? Attachment.place(a.word, index + 1, of: count) : a.word
        return a.durationMs == nil ? place : "\(place), \(Attachment.spoken(a.seconds))"
    }

    /// One word for all of them, in the middle of a sentence.
    var word: String {
        let kinds = Set(map(\.kind))
        return (kinds.count == 1 ? self[0].word : Attachment.anyWord).lowercased(with: Language.current.locale)
    }
}
