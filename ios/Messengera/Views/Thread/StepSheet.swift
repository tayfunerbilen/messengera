import EraCore
import SwiftUI

/// What stands behind a step: the change, the file, the command and what came out. Asked of the Mac when it opens.
struct StepSheet: View {
    @Environment(\.dismiss) private var dismiss
    let step: ActivityStep
    let session: String

    var body: some View {
        NavigationStack {
            StepPage(step: step, session: session)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
                // The helpers of a workflow.
                .navigationDestination(for: ActivityStep.self) { StepPage(step: $0, session: session) }
        }
    }
}

private struct StepPage: View {
    @Environment(AppModel.self) private var model
    let step: ActivityStep
    let session: String
    @State private var isLate = false

    private var detail: StepDetail? { step.toolUse.flatMap { model.stepDetails[$0] } }
    /// The name stands in the page then.
    private var isTold: Bool { step.isTask && (detail?.state != nil || detail?.since != nil) }
    /// Of a helper in a workflow only the Mac knows.
    private var isOver: Bool { step.isDone || detail?.state.map { $0 != .running } ?? false }

    var body: some View {
        Group {
            if let detail, isTold {
                ScrollView { TaskContent(title: step.text, detail: detail).padding(Space.xl) }
            } else if let detail, !detail.parts.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.xl) {
                        // The other changes of one step are in the same file.
                        let file = detail.parts.first.map { ($0.title as NSString).pathExtension } ?? ""
                        ForEach(Array(detail.parts.enumerated()), id: \.offset) { _, part in
                            if let picture = part.picture { StepPicture(title: part.title, picture: picture, session: session) } else { StepPart(part: part, file: file) }
                        }
                        if detail.isRunning == true, !step.isTask { Text("This step is still running.").font(.footnote).foregroundStyle(Color.meta) }
                    }
                    .padding(Space.xl)
                }
            } else if detail != nil {
                ContentUnavailableView { MascotTitle(title: Text("Nothing to show")) } description: { Text("The content of this step wasn't found on your Mac.") }
            } else if isLate || !model.link.isMacReachable {
                ContentUnavailableView {
                    MascotTitle(title: Text("Your Mac didn't answer"), mood: .sad)
                } actions: {
                    Button("Try again") { ask() }
                }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.canvas)
        .navigationTitle(isTold ? "" : step.object ?? step.text)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let detail, detail.parts.contains(where: { !$0.text.isEmpty }), !detail.parts.contains(where: { $0.rows != nil }) {
                ToolbarItem(placement: .primaryAction) { Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = detail.parts.map(\.text).joined(separator: "\n\n") } }
            }
        }
        .task(id: "\(isLate)\(step.isDone)") {
            guard !isLate else { return }
            // One that was still going on may have a result by now.
            if detail == nil || detail?.isRunning == true, let id = step.toolUse { model.askStep(id, in: session) }
            try? await Task.sleep(for: .seconds(12))
            if !Task.isCancelled { isLate = true }
        }
        .task(id: isOver) { await follow() }
    }

    private func ask() { isLate = false }

    /// What goes on in the background is followed for as long as somebody looks.
    private func follow() async {
        guard step.isTask, let id = step.toolUse else { return }
        // Its last lines come with its end.
        if isOver { return model.askStep(id, in: session) }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled, model.link.isMacReachable { model.askStep(id, in: session) }
        }
    }
}

/// What Claude looked at. A tap opens it on the whole screen.
private struct StepPicture: View {
    let title: String
    let picture: Attachment
    let session: String
    @State private var isOpen = false
    @Namespace private var zoom

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            if !title.isEmpty { Text(verbatim: title).font(.footnote).foregroundStyle(Color.meta).textSelection(.enabled) }
            Button { isOpen = true } label: {
                AttachmentImage(attachment: picture, maxPixels: 1600, mode: .fit)
                    .frame(maxWidth: .infinity)
                    .aspectRatio(CGFloat(picture.width ?? 4) / CGFloat(max(picture.height ?? 3, 1)), contentMode: .fit)
                    .background(Color.card)
                    .clipShape(.rect(cornerRadius: 14, style: .continuous))
                    .photoSource(picture.id, in: zoom)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens full screen")
        }
        .fullScreenCover(isPresented: $isOpen) { ImageViewer(photos: [picture], start: picture.id, session: session, zoom: zoom) }
    }
}

/// The changed places of one file.
struct StepParts: View {
    let parts: [StepDetail.Part]
    let file: String

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in StepPart(part: part, file: file) }
        }
    }
}

struct StepPart: View {
    let part: StepDetail.Part
    /// Its ending.
    let file: String
    @State private var blocks: [MarkdownBlock]?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            if !part.title.isEmpty { Text(verbatim: part.title).font(.footnote).foregroundStyle(Color.meta).textSelection(.enabled) }
            if let blocks { MarkdownText(blocks: blocks).padding(.top, Space.m) } else { source }
        }
        .task(id: part) { if MarkdownBlock.isMarkdown(part.language) { blocks = await MarkdownBlock.read(part.text) } }
    }

    private var source: some View {
        code
            .font(.command)
            .textSelection(.enabled)
            .padding(.vertical, Space.l)
            .background(Color.card)
            .clipShape(.rect(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder private var code: some View {
        if part.language == "diff" {
            VStack(spacing: 0) {
                ForEach(Array(CodeText.changes(part.text, CodeText.language(file) ?? .plain, limit: Self.limit).enumerated()), id: \.offset) { _, c in
                    line(c.text).background(c.kind?.color.opacity(0.12) ?? .clear)
                }
            }
        } else {
            line(CodeText.styled(part.text, CodeText.language(part.language) ?? .plain, limit: Self.limit))
        }
    }

    private static let limit = 20_000
    private func line(_ text: AttributedString) -> some View { Text(text).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Space.l) }
}
