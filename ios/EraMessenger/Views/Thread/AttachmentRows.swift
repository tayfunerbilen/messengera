import EraCore
import QuickLook
import SwiftUI

/// The sounds and then the files of one message, below each other.
struct AttachmentRows: View {
    @ScaledMetric(relativeTo: .subheadline) private var width = 232.0
    let files: [Attachment]
    var isOwn = false
    /// Stands in the last line of the last one.
    var footer: BubbleFooter?

    var body: some View {
        let all = files.filter { $0.kind == .audio } + files.filter { $0.kind == .file }
        VStack(alignment: .leading, spacing: Space.m) {
            ForEach(all) { file in
                let footer = file == all.last ? footer : nil
                if file.kind == .audio { SoundRow(sound: file, isOwn: isOwn, footer: footer) } else { FileRow(file: file, footer: footer) }
            }
        }
        .frame(idealWidth: width, maxWidth: .infinity, alignment: .leading)
    }
}

/// The small line of a row, with the time of the message at its end. Large text leaves no room beside each other.
struct RowLine<Content: View>: View {
    let footer: BubbleFooter?
    @ViewBuilder let content: Content

    var body: some View {
        if let footer {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.m) { content.fixedSize(); Spacer(minLength: 0); footer }
                VStack(alignment: .leading, spacing: Space.xs) { content; footer.frame(maxWidth: .infinity, alignment: .trailing) }
            }
        } else {
            content
        }
    }
}

/// Fetches a file when it comes into view, as photos do: the relay keeps it for a week only.
@MainActor @Observable
final class FileFetch {
    private(set) var isLoading = false
    private(set) var failure: ImageStore.Failure?

    @discardableResult
    func load(_ file: Attachment, from images: ImageStore) async throws -> Data {
        failure = nil
        // Most are here already, and would only flicker.
        let wait = Task { try await Task.sleep(for: .milliseconds(300)); isLoading = true }
        defer { wait.cancel(); isLoading = false }
        do { return try await images.data(file.id) } catch {
            if !Task.isCancelled { failure = error as? ImageStore.Failure ?? .offline }
            throw error
        }
    }
}

extension ImageStore.Failure {
    /// Short, for a place where the name of the file stands too.
    var text: String {
        switch self {
        case .gone: String(localized: "No longer available")
        case .unreadable: String(localized: "Couldn't open")
        case .offline: String(localized: "Couldn't download")
        }
    }
}

struct SoundRow: View {
    @Environment(AppModel.self) private var model
    let sound: Attachment
    var isOwn = false
    /// Stands after the length.
    var date: String?
    var footer: BubbleFooter?
    @State private var fetch = FileFetch()

    var body: some View {
        SoundTrack(id: sound.id, title: sound.title, levels: sound.levels ?? [], seconds: sound.seconds, isOwn: isOwn, failure: fetch.failure, date: date, footer: footer) { [fetch, sound, images = model.images] in
            try await fetch.load(sound, from: images)
        }
        .task { _ = try? await fetch.load(sound, from: model.images) }
    }
}

/// A tap opens it, or fetches it again when that did not work.
struct FileRow: View {
    @Environment(AppModel.self) private var model
    /// As large as the play button of a sound.
    private static let side: CGFloat = 36
    let file: Attachment
    /// Stands after the size.
    var date: String?
    var footer: BubbleFooter?
    @State private var fetch = FileFetch()
    @State private var opened: URL?
    @State private var document: MarkdownDocument?

    var body: some View {
        Button { Task { await tapped() } } label: {
            HStack(spacing: Space.m) {
                symbol
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: file.title).font(.fileName).foregroundStyle(Color(.label)).lineLimit(1).truncationMode(.middle)
                    RowLine(footer: footer) { Text(verbatim: line).font(.footer).foregroundStyle(fetch.failure == nil ? Color.meta : .danger) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: Hit.min)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .task { _ = try? await fetch.load(file, from: model.images) }
        .quickLookPreview($opened)
        .sheet(item: $document) { MarkdownSheet(document: $0) }
        .onChange(of: model.chatRequests) { opened = nil; document = nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("File, \(file.title)"))
        .accessibilityValue(Text(verbatim: line))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { Task { await tapped() } }
    }

    /// Large text breaks it only after a dot, never within "48 kB".
    private var line: String {
        [fetch.failure?.text ?? file.details, date].compactMap(\.self).joined(separator: " · ").replacing(" ", with: "\u{A0}").replacing("·\u{A0}", with: "· ")
    }

    private var symbol: some View {
        let isLost = fetch.failure != nil && fetch.failure != .offline
        return Image(systemName: fetch.failure == .offline ? "arrow.clockwise" : isLost ? "exclamationmark" : file.symbol)
            .font(.system(size: Self.side * 0.46, weight: .medium))
            .opacity(fetch.isLoading ? 0 : 1)
            .overlay { if fetch.isLoading { ProgressView().controlSize(.small) } }
            .foregroundStyle(isLost ? Color.meta : .accentColor)
            .frame(width: Self.side, height: Self.side)
            .background((isLost ? Color.meta : .accentColor).opacity(0.14), in: .rect(cornerRadius: Radius.small, style: .continuous))
    }

    private func tapped() async {
        guard fetch.failure == nil || fetch.failure == .offline, let data = try? await fetch.load(file, from: model.images) else { return }
        document = await MarkdownDocument.read(file, data)
        if document == nil { opened = try? await model.images.file(file) }
    }
}
