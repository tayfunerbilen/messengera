import AppKit
import EraCore
import Foundation
import UniformTypeIdentifiers

/// The files of a project for the phone. Only what belongs to it is opened, nothing that leads out of it, and nothing whose name says that it holds keys.
enum ProjectFiles {
    static let most = 20_000
    private static let largestText = 1_000_000, largestDocument = 10 << 20, largestPicture = 60 << 20
    /// Of a project without git. Git itself knows what is only built or downloaded.
    private static let made: Set<String> = ["node_modules", "build", "dist", "DerivedData", "Pods", "venv", "__pycache__", "target", "vendor"]
    private static let documents: [UTType] = [.pdf, .audio, .movie, .presentation, .spreadsheet] + ["docx", "doc", "rtf", "pages"].compactMap { UTType(filenameExtension: $0) }

    /// What a file is, before it is sent.
    enum Found: Sendable {
        case text(String, isCleaned: Bool)
        case picture(Prepared)
        case document(Data, mime: String)
        case nothing(FileReport.Kind)
    }

    /// Nil: this is no project that may be read as a whole.
    static func root(of cwd: String, home: String = NSHomeDirectory()) async -> String? {
        guard let own = Service.readable(cwd, home: home) else { return nil }
        return await Git.root(of: own).flatMap { Service.readable($0, home: home) } ?? own
    }

    /// Sorted by git, or by name.
    static func list(in root: String) async -> [String] {
        if let known = await Git.files(in: root) {
            // Git also names what was deleted and not committed yet, and the folder of another project within this one.
            return await offPool {
                var last = ""
                return known.filter { p in
                    // One with a conflict comes three times.
                    defer { last = p }
                    return p != last && !p.hasSuffix("/") && !p.contains("\n") && isFile(root + "/" + p)
                }
            }
        }
        return await offPool {
            guard let all = FileManager.default.enumerator(atPath: root) else { return [] }
            var out: [String] = []
            while let path = all.nextObject() as? String {
                let name = (path as NSString).lastPathComponent, type = all.fileAttributes?[.type] as? FileAttributeType
                if type == .typeDirectory { if name.hasPrefix(".") || made.contains(name) { all.skipDescendants() }; continue }
                guard type == .typeRegular, name != ".DS_Store", !name.contains("\n") else { continue }
                out.append(path)
                // Far more than any project: somebody works in a folder full of other things.
                if out.count > 5 * most { break }
            }
            return out.sorted()
        }
    }

    private static func isFile(_ path: String) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && !isFolder.boolValue
    }

    /// Where the file really is, with its size and when it was changed. Nil: it is none of this project.
    static func place(of path: String, in root: String) async -> (file: URL, size: Int, changed: Date)? {
        // For a project with git the list is the rule: what git ignores was left out of the tree on purpose.
        guard await list(in: root).contains(path) else { return nil }
        let base = URL(fileURLWithPath: root).resolvingSymlinksInPath().path + "/", file = URL(fileURLWithPath: root + "/" + path).resolvingSymlinksInPath()
        guard file.path.hasPrefix(base), let a = try? FileManager.default.attributesOfItem(atPath: file.path), a[.type] as? FileAttributeType == .typeRegular else { return nil }
        return (file, a[.size] as? Int ?? 0, a[.modificationDate] as? Date ?? .distantPast)
    }

    static func isSecret(_ path: String, _ file: URL, in root: String) -> Bool {
        let base = URL(fileURLWithPath: root).resolvingSymlinksInPath().path + "/"
        return ProjectReader.isSecret(path) || ProjectReader.isSecret(String(file.path.trimmingPrefix(base)))
    }

    static func read(_ file: URL, name: String, size: Int) -> Found {
        let type = UTType(filenameExtension: (name as NSString).pathExtension)
        if type?.conforms(to: .image) == true {
            guard size <= largestPicture else { return .nothing(.tooLarge) }
            if let p = type?.conforms(to: .svg) == true ? drawing(file) : Pictures.prepare(file) { return .picture(p) }
        }
        guard let start = try? FileHandle(forReadingFrom: file) else { return .nothing(.gone) }
        defer { try? start.close() }
        let isText = (try? start.read(upToCount: 8_000))?.contains(0) != true
        // The system takes some code for a film: `ts` and `mts` are the endings of both.
        if let type, documents.contains(where: type.conforms), !(isText && type.conforms(to: .audiovisualContent)) {
            guard size <= largestDocument else { return .nothing(.tooLarge) }
            return (try? Data(contentsOf: file)).map { .document($0, mime: type.preferredMIMEType ?? "application/octet-stream") } ?? .nothing(.gone)
        }
        guard isText else { return .nothing(.other) }
        guard size <= largestText else { return .nothing(.tooLarge) }
        guard let data = try? Data(contentsOf: file) else { return .nothing(.gone) }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1254) else { return .nothing(.other) }
        let clean = Redactor.redact(text)
        return .text(clean, isCleaned: clean != text)
    }

    /// The iPhone draws no SVG by itself.
    private static func drawing(_ file: URL) -> Prepared? {
        guard let image = NSImage(contentsOf: file), image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = 1024 / max(image.size.width, image.size.height)
        let (w, h) = (max(Int(image.size.width * scale), 1), max(Int(image.size.height * scale), 1))
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        image.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        guard let png = c.makeImage().flatMap({ NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }) else { return nil }
        return .init(data: png, name: file.deletingPathExtension().lastPathComponent + ".png", mime: "image/png", width: w, height: h)
    }
}

extension Service {
    /// Bytes. A message may have 256 KB when it is sealed; what is longer goes the way of the pictures.
    private static let inMessage = 60_000

    /// The phone looks through the project, or opens a file of it.
    func tellFiles(_ q: FileQuery) {
        guard let s = session(q.sessionId), s.info.isEnabled, readingFiles.insert(q).inserted else { return }
        Task {
            let report = await self.report(q, in: s.cwd)
            self.readingFiles.remove(q)
            self.post(.fileReport(report), ttl: 60)
        }
    }

    private func report(_ q: FileQuery, in cwd: String) async -> FileReport {
        guard let root = await ProjectFiles.root(of: cwd) else { return FileReport(q, .closed) }
        guard let path = q.path else {
            let all = await ProjectFiles.list(in: root), more = all.count - ProjectFiles.most
            return await withText(all.prefix(ProjectFiles.most).joined(separator: "\n"), FileReport(q, .tree, more: more > 0 ? more : nil), name: "files.txt", key: nil)
        }
        guard let place = await ProjectFiles.place(of: path, in: root) else { return FileReport(q, .gone) }
        guard !ProjectFiles.isSecret(path, place.file, in: root) else { return FileReport(q, .secret, size: place.size) }
        let name = (path as NSString).lastPathComponent, key = "\(place.file.path)|\(place.size)|\(place.changed.timeIntervalSince1970)"
        switch await offPool({ ProjectFiles.read(place.file, name: name, size: place.size) }) {
        case .nothing(let why): return FileReport(q, why, size: place.size)
        case .text(let text, let isCleaned): return await withText(text, FileReport(q, .text, size: place.size, isCleaned: isCleaned ? true : nil), name: name, key: key)
        case .picture(let p):
            let file = await sent(p.data, Attachment(id: "", number: 1, name: p.name, mime: p.mime, size: p.data.count, width: p.width, height: p.height), key: key)
            return FileReport(q, file == nil ? .failed : .picture, file: file, size: place.size)
        case .document(let data, let mime):
            let file = await sent(data, Attachment(id: "", number: 1, name: name, mime: mime, size: data.count), key: key)
            return FileReport(q, file == nil ? .failed : .document, file: file, size: place.size)
        }
    }

    private func withText(_ text: String, _ report: FileReport, name: String, key: String?) async -> FileReport {
        var r = report
        let data = Data(text.utf8)
        if data.count <= Self.inMessage { r.text = text; return r }
        r.file = await sent(data, Attachment(id: "", number: 1, name: name, mime: "text/plain", size: data.count), key: key)
        if r.file == nil { r.kind = .failed }
        return r
    }

    /// The relay keeps it for a week, so what has not changed is not sent again.
    private func sent(_ data: Data, _ file: Attachment, key: String?) async -> Attachment? {
        if let key, let old = sentFiles[key], now - old.at < 86_400_000 { return old.file }
        guard let link, let blob = try? await link.upload(data) else { return nil }
        var file = file
        file.id = blob
        if sentFiles.count > 200 { sentFiles = [:] }
        if let key { sentFiles[key] = (now, file) }
        return file
    }
}
