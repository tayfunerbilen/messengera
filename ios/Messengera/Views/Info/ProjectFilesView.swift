import EraCore
import SwiftUI

/// The folder tree of the project. Asked of the Mac when it opens; what was seen before stands there meanwhile.
struct ProjectFilesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let session: String
    @State private var tree: FileTree?
    @State private var open: Set<String> = []
    @State private var query = ""
    @State private var found: [FileTree.Node] = []
    @State private var file: FileTree.Node?

    var body: some View {
        let words = query.trimmed
        AskingMac(query: FileQuery(sessionId: session)) { report in
            List {
                if let tree {
                    ForEach(words.isEmpty ? tree.rows(open: open) : found) { node in
                        Button { tapped(node) } label: { FileNodeRow(node: node, isOpen: open.contains(node.path), showsPlace: !words.isEmpty) }
                            .buttonStyle(.plain)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .rowInsets(vertical: 0)
                    }
                    if words.isEmpty, let more = report.more {
                        Text("and \(more) more files").font(.footnote).foregroundStyle(Color.meta).listRowSeparator(.hidden).listRowBackground(Color.clear)
                    }
                }
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, Hit.min)
            .scrollDismissesKeyboard(.immediately)
            .overlay {
                if tree == nil { ProgressView() }
                else if tree?.files.isEmpty == true { ContentUnavailableView { MascotTitle(title: Text("No files yet")) } }
                else if !words.isEmpty, found.isEmpty { ContentUnavailableView { MascotTitle(title: Text("No results for “\(words)”")) } }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search files")
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .task(id: report) { if let text = await report.words(from: model.images) { tree = await FileTree.read(text) } }
            .task(id: [words, "\(tree?.files.count ?? 0)"]) { found = tree?.found(words) ?? [] }
        }
        .onCanvas()
        .navigationTitle("Project files")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $file) { ProjectFileView(path: $0.path, session: session) }
        #if DEBUG
        .onAppear { if open.isEmpty { open = ProjectDemo.open; file = ProjectDemo.file.map { FileTree.Node(path: $0, name: $0.name, depth: 0, isFolder: false) } } }
        #endif
    }

    private func tapped(_ node: FileTree.Node) {
        guard node.isFolder else { return file = node }
        withAnimation(Motion.settle(reduceMotion)) { if open.remove(node.path) == nil { open.insert(node.path) } }
    }
}

private struct FileNodeRow: View {
    @ScaledMetric(relativeTo: .body) private var step = 20.0
    @Environment(\.dynamicTypeSize) private var typeSize
    let node: FileTree.Node
    let isOpen: Bool
    /// A result stands without its folders around it.
    let showsPlace: Bool

    var body: some View {
        HStack(spacing: Space.m) {
            if !showsPlace {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .foregroundStyle(Color.meta)
                    .opacity(node.isFolder ? 1 : 0)
                    .frame(width: step * 0.6)
            }
            Image(systemName: node.symbol)
                .font(node.isFolder ? .body : .subheadline)
                .foregroundStyle(node.isFolder ? Color.accentColor : .meta)
                .frame(width: step * 1.2)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: node.name).truncationMode(.middle)
                if showsPlace, !node.path.parent.isEmpty { Text(verbatim: node.path.parent).font(.footnote).foregroundStyle(Color.meta).truncationMode(.head) }
            }
            .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
            Spacer(minLength: 0)
        }
        // Deep folders must leave room for the names.
        .padding(.leading, CGFloat(min(node.depth, 8)) * (typeSize.isAccessibilitySize ? step * 0.4 : step * 0.9))
        .padding(.vertical, showsPlace ? Space.m : 0)
        .frame(maxWidth: .infinity, minHeight: Hit.min, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: node.name))
        .accessibilityValue(node.isFolder ? isOpen ? Text("Folder, open") : Text("Folder, closed") : Text(verbatim: showsPlace ? node.path.parent : ""))
        .accessibilityAddTraits(.isButton)
    }
}

/// Asks the Mac for something of the project, and says why it does not come.
struct AskingMac<Content: View>: View {
    @Environment(AppModel.self) private var model
    let query: FileQuery
    @ViewBuilder let content: (FileReport) -> Content
    @State private var isLate = false

    var body: some View {
        let report = model.fileReports[query]
        Group {
            if let report, let (title, text) = report.refusal {
                ContentUnavailableView { MascotTitle(title: Text(title), mood: report.kind == .failed ? .sad : .idle) } description: { Text(text) } actions: {
                    if report.kind == .failed { Button("Try again") { model.forgetFile(query); isLate = true; isLate = false; model.askFiles(query) } }
                }
            } else if let report {
                content(report).refreshable {
                    model.askFiles(query)
                    try? await Task.sleep(for: .seconds(1))
                }
            } else if isLate || !model.link.isMacReachable {
                ContentUnavailableView { MascotTitle(title: Text("Your Mac didn't answer"), mood: .sad) } actions: { Button("Try again") { isLate = false } }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { Color.canvas.ignoresSafeArea() }
        .task(id: isLate) {
            guard !isLate else { return }
            // Also when it was read before: it may have changed.
            model.askFiles(query)
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled { isLate = true }
        }
    }
}

extension FileReport {
    /// Nil: there is something to show.
    var refusal: (LocalizedStringKey, LocalizedStringKey)? {
        switch kind {
        case .tree, .text, .picture, .document: nil
        case .secret: ("Stays on your Mac", "Files with this name usually hold passwords or keys, so it isn't sent to your phone.")
        case .tooLarge: ("This file is too large", "You can open it on your Mac.")
        case .other: ("No preview", "This kind of file can't be shown here.")
        case .gone: ("This file is gone", "It may have been moved or deleted.")
        case .closed: ("No project folder", "This chat doesn't work in a project folder of its own, so its files aren't shown.")
        case .failed: ("Couldn't load the file", "Try again in a moment.")
        }
    }

    /// A long text comes as a file.
    func words(from images: ImageStore) async -> String? {
        if let text { return text }
        guard let file else { return nil }
        return (try? await images.data(file.id)).map { String(decoding: $0, as: UTF8.self) }
    }
}
