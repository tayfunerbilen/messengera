import EraCore
import SwiftUI

/// A Markdown file as it is meant to be read. Quick Look only shows its marks.
struct MarkdownSheet: View {
    @Environment(\.dismiss) private var dismiss
    let document: MarkdownDocument

    var body: some View {
        NavigationStack {
            MarkdownPage(blocks: document.blocks)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
                    ToolbarItem(placement: .primaryAction) { ShareFilesButton(files: [document.file]) }
                }
                .background(Color.canvas)
                .navigationTitle(Text(verbatim: document.file.title))
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// The text itself, with its parts in the bar above.
struct MarkdownPage: View {
    let blocks: [MarkdownBlock]

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                MarkdownText(blocks: blocks, isLazy: true).padding(.horizontal, Space.xl).padding(.vertical, Space.l)
            }
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == nil else { return .systemAction }
                let name = url.fragment(percentEncoded: false)?.lowercased()
                if let block = blocks.first(where: { $0.anchor != nil && $0.anchor == name }) { withAnimation { scroll.scrollTo(block.id, anchor: .top) } }
                return .handled
            })
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    let headings = MarkdownDocument.headings(of: blocks)
                    if headings.count > 2 {
                        Menu("Contents", systemImage: "list.bullet") {
                            ForEach(headings) { h in Button(String(h.text.characters)) { withAnimation { scroll.scrollTo(h.id, anchor: .top) } } }
                        }
                    }
                }
            }
        }
    }
}

struct MarkdownDocument: Identifiable, Sendable {
    /// A larger one is rather a log than a text.
    private static let largest = 2 << 20
    let file: Attachment
    let blocks: [MarkdownBlock]
    var id: String { file.id }

    /// Nil: it is something else, or cannot be read as text. Quick Look shows it then.
    @concurrent static func read(_ file: Attachment, _ data: Data) async -> MarkdownDocument? {
        guard MarkdownBlock.isMarkdown((file.fileName as NSString).pathExtension) || file.mime == "text/markdown", data.count <= largest,
              let text = String(data: data, encoding: .utf8), let blocks = MarkdownBlock.all(in: text), !blocks.isEmpty else { return nil }
        return MarkdownDocument(file: file, blocks: blocks)
    }

    /// The parts of the file. Its own title is not one of them.
    var headings: [MarkdownBlock] { Self.headings(of: blocks) }
    static func headings(of blocks: [MarkdownBlock]) -> [MarkdownBlock] {
        let all = blocks.compactMap { b -> (Int, MarkdownBlock)? in if case .heading(let n) = b.kind, b.depth == 0, b.quotes == 0 { (n, b) } else { nil } }
        let tops = all.filter { $0.0 == 1 }
        return all.filter { tops.count > 1 ? $0.0 == 1 : $0.0 == 2 }.map(\.1)
    }
}
