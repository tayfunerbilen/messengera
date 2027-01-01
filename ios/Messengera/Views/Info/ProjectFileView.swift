import EraCore
import QuickLook
import SwiftUI

/// One file of the project: code in its colours, Markdown to be read, pictures as pictures. Nothing can be changed here.
struct ProjectFileView: View {
    let path: String
    let session: String

    var body: some View {
        AskingMac(query: FileQuery(sessionId: session, path: path)) { report in
            switch report.kind {
            case .picture: if let picture = report.file { ProjectPicture(picture: picture, session: session) }
            case .document: if let file = report.file { ProjectDocument(file: file) }
            default: ProjectText(report: report, path: path)
            }
        }
        .navigationTitle(Text(verbatim: path.name))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ProjectText: View {
    private enum Shown { case code(CodeLines), markdown([MarkdownBlock]), failed }

    @Environment(AppModel.self) private var model
    let report: FileReport
    let path: String
    @State private var shown: Shown?
    @State private var text = ""
    @State private var showsSource = false

    private struct Moment: Equatable { let report: FileReport, showsSource: Bool }

    var body: some View {
        let isMarkdown = MarkdownBlock.isMarkdown(path.ending)
        Group {
            switch shown {
            case .code(let code): CodePage(code: code, note: note)
            case .markdown(let blocks): MarkdownPage(blocks: blocks)
            case .failed: ContentUnavailableView { MascotTitle(title: Text("Couldn't load the file"), mood: .sad) } description: { Text("Try again in a moment.") }
            case nil: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if isMarkdown { Button(showsSource ? "Show preview" : "Show source", systemImage: showsSource ? "doc.richtext" : "chevron.left.forwardslash.chevron.right") { showsSource.toggle() } }
                if !text.isEmpty { ShareLink(item: text) { Label("Share", systemImage: "square.and.arrow.up") } }
            }
        }
        .task(id: Moment(report: report, showsSource: showsSource)) {
            guard let new = await report.words(from: model.images) else { return shown = .failed }
            text = new
            if isMarkdown, !showsSource, let blocks = await MarkdownBlock.read(new) { return shown = .markdown(blocks) }
            let code = await CodeLines.read(new, file: path)
            if !Task.isCancelled { shown = .code(code) }
        }
    }

    private var note: LocalizedStringKey? {
        report.isCleaned == true ? "Passwords and keys in this file are hidden." : report.size == 0 ? "This file is empty." : nil
    }
}

/// Lines with their numbers. Code is read by its shape, so no line breaks: a long one is followed to the side, and the numbers stay.
private struct CodePage: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let code: CodeLines
    let note: LocalizedStringKey?
    @State private var page = CGSize.zero

    var body: some View {
        // As `Font.command`.
        let place = ("0" as NSString).size(withAttributes: [.font: UIFont.monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .regular)]).width
        let numbers = place * CGFloat(max(String(code.lines.count).count, 2)) + Space.m + Space.l
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let note { Text(note).font(.footnote).foregroundStyle(Color.meta).frame(width: max(page.width - 2 * Space.xl, 0), alignment: .leading).padding(.horizontal, Space.xl).padding(.bottom, Space.l).staysAtTheSide() }
                ForEach(code.lines.indices, id: \.self) { i in
                    HStack(spacing: 0) {
                        Text(verbatim: "\(i + 1)").foregroundStyle(Color.meta).fixedSize()
                            .padding(.trailing, Space.l)
                            .frame(width: numbers, alignment: .trailing)
                            .frame(maxHeight: .infinity)
                            .background(Color.canvas)
                            .staysAtTheSide()
                            .zIndex(1)
                            .accessibilityHidden(true)
                        Text(code.lines[i].characters.isEmpty ? " " : code.lines[i]).lineLimit(1).fixedSize().textSelection(.enabled).padding(.vertical, 1)
                    }
                }
                .font(.command)
            }
            .frame(width: max(page.width, numbers + place * CGFloat(code.columns) + Space.xl), alignment: .leading)
            .padding(.vertical, Space.l)
            .frame(minHeight: page.height, alignment: .top)
            .background { OneWayAtATime() }
        }
        .onGeometryChange(for: CGSize.self) { CGSize(width: $0.size.width, height: $0.size.height - $0.safeAreaInsets.top - $0.safeAreaInsets.bottom) } action: { page = $0 }
        .environment(\.layoutDirection, .leftToRight)
    }
}

private extension View {
    /// While the rest moves to the side.
    func staysAtTheSide() -> some View {
        visualEffect { content, place in content.offset(x: max(0, -place.frame(in: .scrollView).minX)) }
    }
}

/// Without it a page that is read downwards also drifts to the side.
private struct OneWayAtATime: UIViewRepresentable {
    final class Finder: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            var v = superview
            while let now = v, !(now is UIScrollView) { v = now.superview }
            (v as? UIScrollView)?.isDirectionalLockEnabled = true
        }
    }
    func makeUIView(context: Context) -> Finder { let v = Finder(); v.isUserInteractionEnabled = false; return v }
    func updateUIView(_ view: Finder, context: Context) {}
}

private struct ProjectPicture: View {
    let picture: Attachment
    let session: String
    @State private var isOpen = false
    @Namespace private var zoom

    var body: some View {
        let width = CGFloat(picture.width ?? 4), height = CGFloat(max(picture.height ?? 3, 1))
        ScrollView {
            VStack(spacing: Space.l) {
                Button { isOpen = true } label: {
                    AttachmentImage(attachment: picture, maxPixels: 1600, mode: .fit)
                        .frame(maxWidth: .infinity)
                        .aspectRatio(width / height, contentMode: .fit)
                        // A logo is often of one colour on nothing, and that can be the colour of the ground.
                        .background { Checkerboard() }
                        .clipShape(.rect(cornerRadius: 14, style: .continuous))
                        .photoSource(picture.id, in: zoom)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens full screen")
                Text(verbatim: "\(Int(width)) × \(Int(height))").font(.footnote.monospacedDigit()).foregroundStyle(Color.meta)
            }
            .padding(Space.xl)
        }
        .toolbar { ToolbarItem(placement: .primaryAction) { ShareFilesButton(files: [picture]) } }
        .fullScreenCover(isPresented: $isOpen) { ImageViewer(photos: [picture], start: picture.id, session: session, zoom: zoom) }
    }
}

/// Stands for "nothing here" behind a picture, as in every editor.
private struct Checkerboard: View {
    var body: some View {
        Canvas { c, size in
            c.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.72)))
            let side: CGFloat = 10
            var dark = Path()
            for y in 0...Int(size.height / side) { for x in stride(from: y % 2, through: Int(size.width / side), by: 2) { dark.addRect(CGRect(x: CGFloat(x) * side, y: CGFloat(y) * side, width: side, height: side)) } }
            c.fill(dark, with: .color(Color(white: 0.62)))
        }
        .accessibilityHidden(true)
    }
}

/// A PDF, a sound or a film, as the system shows it.
private struct ProjectDocument: View {
    @Environment(AppModel.self) private var model
    let file: Attachment
    @State private var place: URL?
    @State private var hasFailed = false
    @State private var attempt = 0

    var body: some View {
        Group {
            if let place { QuickLookPage(url: place).ignoresSafeArea(edges: .bottom) }
            else if hasFailed { ContentUnavailableView { MascotTitle(title: Text("Couldn't load the file"), mood: .sad) } actions: { Button("Try again") { hasFailed = false; attempt += 1 } } }
            else { ProgressView() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: [file.id, "\(attempt)"]) {
            do { place = try await model.images.file(file) } catch { if !Task.isCancelled { hasFailed = true } }
        }
        .toolbar { ToolbarItem(placement: .primaryAction) { ShareFilesButton(files: [file]) } }
    }
}

private struct QuickLookPage: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Source { Source(url) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let c = QLPreviewController()
        c.dataSource = context.coordinator
        return c
    }
    func updateUIViewController(_ c: QLPreviewController, context: Context) {
        guard context.coordinator.url != url else { return }
        context.coordinator.url = url
        c.reloadData()
    }

    final class Source: NSObject, QLPreviewControllerDataSource {
        var url: URL
        init(_ url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem { url as NSURL }
    }
}
