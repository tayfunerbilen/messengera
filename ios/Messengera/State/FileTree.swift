import EraCore
import Foundation

/// The files of a project, as the Mac has listed them: folders first, each sorted as the Finder does.
struct FileTree: Sendable {
    struct Node: Identifiable, Hashable, Sendable {
        let path: String
        /// "src/app" when there is nothing but `app` in `src`.
        let name: String
        let depth: Int
        let isFolder: Bool
        var id: String { path }
    }

    private(set) var files: [String] = []
    /// By the path of the folder; the project itself is "".
    private var inside: [String: [Node]] = [:]

    @concurrent static func read(_ text: String) async -> FileTree { FileTree(text.split(separator: "\n").map(String.init)) }

    init(_ files: [String]) {
        self.files = files
        var folders: [String: Set<String>] = ["": []], own: [String: [String]] = [:]
        for f in files {
            var parent = f.parent
            own[parent, default: []].append(f)
            while !parent.isEmpty, folders[parent.parent, default: []].insert(parent).inserted { parent = parent.parent }
        }
        func sorted(_ paths: some Collection<String>) -> [String] { paths.map { ($0, $0.name) }.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }.map(\.0) }
        // From the top, because the depth of a folder is that of its row.
        var left: [(path: String, depth: Int)] = [("", 0)]
        while let (path, depth) = left.popLast() {
            var rows: [Node] = []
            for start in sorted(folders[path] ?? []) {
                var end = start
                while own[end] == nil, let only = folders[end], only.count == 1, let next = only.first { end = next }
                rows.append(Node(path: end, name: path.isEmpty ? end : String(end.dropFirst(path.count + 1)), depth: depth, isFolder: true))
                left.append((end, depth + 1))
            }
            inside[path] = rows + sorted(own[path] ?? []).map { Node(path: $0, name: $0.name, depth: depth, isFolder: false) }
        }
    }

    /// What is seen while these folders are open.
    func rows(open: Set<String>, in folder: String = "") -> [Node] {
        (inside[folder] ?? []).flatMap { $0.isFolder && open.contains($0.path) ? [$0] + rows(open: open, in: $0.path) : [$0] }
    }

    /// Every word stands somewhere in the path. Those with all of them in the name come first.
    func found(_ query: String, most: Int = 200) -> [Node] {
        let words = query.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        func fits(_ s: String) -> Bool { words.allSatisfy { s.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil } }
        var named: [String] = [], others: [String] = []
        for f in files where fits(f) { if fits(f.name) { named.append(f) } else { others.append(f) } }
        return (named + others).prefix(most).map { Node(path: $0, name: $0.name, depth: 0, isFolder: false) }
    }
}

extension String {
    /// Of a path.
    var name: String { String(self[(lastIndex(of: "/").map(index(after:)) ?? startIndex)...]) }
    /// "" at the top.
    var parent: String { lastIndex(of: "/").map { String(self[..<$0]) } ?? "" }
    var ending: String { (name as NSString).pathExtension.lowercased() }
}

extension FileTree.Node {
    var symbol: String {
        if isFolder { return "folder.fill" }
        return switch path.ending {
        case "md", "markdown", "txt", "rtf", "doc", "docx", "pages": "doc.text"
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "ico", "icns", "bmp", "tif", "tiff": "photo"
        case "mp4", "mov", "m4v", "webm": "film"
        case "mp3", "wav", "m4a", "aac", "ogg", "caf": "waveform"
        case "pdf": "doc.richtext"
        case "zip", "gz", "tar", "dmg": "doc.zipper"
        case "xlsx", "csv", "numbers": "tablecells"
        case "json", "yml", "yaml", "toml", "plist", "xcconfig", "ini", "lock": "curlybraces"
        case "sh", "zsh", "bash", "fish": "terminal"
        default: CodeText.language(path.ending) == nil ? "doc" : "chevron.left.forwardslash.chevron.right"
        }
    }
}
