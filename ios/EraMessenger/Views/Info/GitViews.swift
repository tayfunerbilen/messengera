import EraCore
import SwiftUI

/// "+42 −7", in the colours of a change.
struct ChangeCount: View {
    let added: Int
    let removed: Int

    var body: some View {
        HStack(spacing: Space.s) {
            if added > 0 { Text(verbatim: "+\(added)").foregroundStyle(Color.codeString) }
            if removed > 0 { Text(verbatim: "−\(removed)").foregroundStyle(Color.danger) }
        }
        .monospacedDigit()
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(added) satır eklendi, \(removed) satır silindi")
    }
}

/// Behind the status in the header: the branch, and what is not committed.
struct GitGlance: View {
    let git: GitState

    var body: some View {
        HStack(spacing: Space.s) {
            Text(verbatim: git.branch ?? "dal yok").truncationMode(.middle)
            if git.added + git.removed > 0 { ChangeCount(added: git.added, removed: git.removed) } else if git.files > 0 { Text("\(git.files) dosya").fixedSize() }
        }
    }
}

/// In the chat info.
struct GitSection: View {
    let git: GitState
    let session: String

    var body: some View {
        Section {
            if let page = git.page.flatMap(URL.init) {
                Link(destination: page) {
                    row("Depo", "link") {
                        HStack(spacing: Space.s) {
                            Text(verbatim: page.path().trimmingPrefix("/").removingPercentEncoding ?? "").truncationMode(.middle)
                            Image(systemName: "arrow.up.right").imageScale(.small).accessibilityHidden(true)
                        }
                    }
                }
                .foregroundStyle(Color(.label))
                .accessibilityHint("Tarayıcıda açar")
            }
            row("Dal", "arrow.triangle.branch") { Text(verbatim: git.branch ?? "Yok").truncationMode(.middle) }
            if git.files > 0 {
                NavigationLink { GitChangesView(session: session) } label: {
                    row("Değişiklikler", "plus.forwardslash.minus") {
                        HStack(spacing: Space.m) {
                            Text("\(git.files) dosya")
                            ChangeCount(added: git.added, removed: git.removed)
                        }
                    }
                }
            } else {
                row("Değişiklikler", "plus.forwardslash.minus") { Text("Yok") }
            }
            if let n = git.unpushed, n > 0 { row("Gönderilmemiş commit", "arrow.up.circle") { Text(verbatim: "\(n)") } }
        }
    }

    private func row(_ title: LocalizedStringKey, _ symbol: String, @ViewBuilder value: () -> some View) -> some View {
        LabeledContent { value().foregroundStyle(Color.meta).lineLimit(1) } label: {
            Label { Text(title) } icon: { Image(systemName: symbol).foregroundStyle(.foreground) }
        }
    }
}

/// Every file that is not committed.
struct GitChangesView: View {
    @Environment(AppModel.self) private var model
    let session: String

    var body: some View {
        let git = model.store.thread(session).git ?? GitState(branch: nil)
        List {
            Section {
                ForEach(git.changes) { change in
                    NavigationLink { GitFileView(path: change.path, session: session) } label: { GitChangeRow(change: change) }
                }
            } footer: {
                if git.files > git.changes.count { Text("ve \(git.files - git.changes.count) dosya daha").foregroundStyle(Color.meta) }
            }
        }
        .onCanvas()
        .overlay { if git.files == 0 { ContentUnavailableView("Değişiklik yok", systemImage: "checkmark.circle", description: Text("Bütün dosyalar commit edilmiş.")) } }
        .navigationTitle("Değişiklikler")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct GitChangeRow: View {
    let change: GitChange

    var body: some View {
        let path = change.path as NSString
        HStack(spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(verbatim: path.lastPathComponent)
                Text(verbatim: [word, path.deletingLastPathComponent].filter { !$0.isEmpty }.joined(separator: " · ")).font(.footnote).foregroundStyle(Color.meta).truncationMode(.middle)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            ChangeCount(added: change.added, removed: change.removed).font(.subheadline)
        }
        .accessibilityElement(children: .combine)
    }

    private var word: String {
        switch change.kind {
        case .new: "Yeni"
        case .changed: ""
        case .deleted: "Silindi"
        case .renamed: "Adı değişti"
        }
    }
}

/// What is new in one file. Asked of the Mac when it opens.
struct GitFileView: View {
    @Environment(AppModel.self) private var model
    let path: String
    let session: String
    @State private var isLate = false

    var body: some View {
        let query = GitQuery(sessionId: session, path: path), detail = model.stepDetails[query.detailId]
        Group {
            if let detail, !detail.parts.isEmpty {
                ScrollView { StepParts(parts: detail.parts, file: (path as NSString).pathExtension).padding(Space.xl) }
            } else if detail != nil {
                ContentUnavailableView("Değişiklik yok", systemImage: "checkmark.circle", description: Text("Bu dosyada artık commit edilmemiş bir şey yok."))
            } else if isLate || !model.link.isMacReachable {
                ContentUnavailableView { Label("Mac'ten cevap gelmedi", systemImage: "laptopcomputer.slash") } actions: { Button("Yeniden dene") { isLate = false } }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.canvas)
        .navigationTitle(Text(verbatim: (path as NSString).lastPathComponent))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: isLate) {
            guard !isLate else { return }
            // Also when it was read before: it may have changed.
            model.askGit(query)
            try? await Task.sleep(for: .seconds(12))
            if !Task.isCancelled { isLate = true }
        }
    }
}

extension View {
    /// Asks the Mac when the chat opens, comes back to the front or can be reached again, and after every step that may have changed something.
    func followsGit(of thread: ThreadModel) -> some View { modifier(FollowsGit(thread: thread)) }
}

private struct FollowsGit: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    let thread: ThreadModel

    private struct Moment: Equatable { var isSeen, isReachable, isWorking: Bool; var steps: Int }

    func body(content: Content) -> some View {
        let now = Moment(isSeen: phase != .background, isReachable: thread.status.isOnline, isWorking: thread.status.isWorking, steps: thread.group?.steps.count(where: \.isDone) ?? 0)
        content.task(id: now) {
            guard now.isSeen, now.isReachable else { return }
            // Steps often come close together.
            if thread.git != nil { try? await Task.sleep(for: .seconds(1)) }
            if !Task.isCancelled { model.askGit(GitQuery(sessionId: thread.id)) }
        }
    }
}

extension GitState {
    /// For VoiceOver.
    var spoken: String {
        [branch.map { "\($0) dalı" }, files > 0 ? "\(files) dosya değişti, \(added) satır eklendi, \(removed) satır silindi" : nil].compactMap(\.self).joined(separator: ", ")
    }
}
