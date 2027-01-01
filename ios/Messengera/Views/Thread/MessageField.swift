import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// The text field of a chat. UIKit, because the one of SwiftUI takes no pictures and videos from the pasteboard.
struct MessageField: UIViewRepresentable {
    let text: String
    let placeholder: String
    /// While a voice message is recorded the keyboard stays and writes nothing.
    var isLocked = false
    /// Opens the keyboard whenever it changes.
    var wakes = 0
    let onEdit: (String) -> Void
    let onPictures: ([NSItemProvider]) -> Void
    private static let maxHeight: CGFloat = 220, inset: CGFloat = 11

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> TextView {
        let v = TextView()
        v.delegate = context.coordinator
        v.textDropDelegate = context.coordinator
        v.onPictures = { [coordinator = context.coordinator] in coordinator.field.onPictures($0) }
        v.backgroundColor = .clear
        v.font = .preferredFont(forTextStyle: .body)
        v.adjustsFontForContentSizeCategory = true
        v.textContainer.lineFragmentPadding = 0
        v.showsHorizontalScrollIndicator = false
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return v
    }

    func updateUIView(_ v: TextView, context: Context) {
        let c = context.coordinator
        c.field = self
        if v.text != text { v.text = text }
        v.accessibilityLabel = placeholder
        if c.wakes != wakes {
            c.wakes = wakes
            // Not while SwiftUI is still drawing.
            Task { v.becomeFirstResponder() }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView v: TextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        func height(inset: CGFloat) -> CGFloat {
            let all = UIEdgeInsets(top: inset, left: Space.xl, bottom: inset, right: Space.xl)
            if v.textContainerInset != all { v.textContainerInset = all }
            return v.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        }
        let whole = height(inset: Self.inset), most = min((v.font?.lineHeight ?? 20) * 6.5 + 2 * Self.inset, Self.maxHeight)
        // Small letters stand in the middle.
        if whole < Hit.min { _ = height(inset: Self.inset + (Hit.min - whole) / 2) }
        // While everything fits, scrolling would only make the text jump with every new line.
        if v.isScrollEnabled != (whole > most) { v.isScrollEnabled = whole > most }
        return CGSize(width: width, height: max(Hit.min, min(whole, most)))
    }

    final class TextView: UITextView {
        var onPictures: ([NSItemProvider]) -> Void = { _ in }

        /// A picture copied from a web page brings its address along.
        private var copiesPictures: Bool {
            let board = UIPasteboard.general
            if board.types.contains(where: { UTType($0)?.conforms(to: .movie) == true }) { return true }
            return board.hasImages && (!board.hasStrings || board.hasURLs)
        }
        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            action == #selector(paste(_:)) && copiesPictures || super.canPerformAction(action, withSender: sender)
        }
        override func paste(_ sender: Any?) {
            if copiesPictures { onPictures(UIPasteboard.general.itemProviders.filter(\.hasMedia)) } else { super.paste(sender) }
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate, UITextDropDelegate {
        var field: MessageField
        var wakes: Int
        init(_ field: MessageField) {
            self.field = field
            wakes = field.wakes
        }

        func textViewDidChange(_ v: UITextView) { field.onEdit(v.text) }
        func textView(_ v: UITextView, shouldChangeTextIn range: NSRange, replacementText: String) -> Bool { !field.isLocked }

        func textDroppableView(_ v: UIView & UITextDroppable, proposalForDrop drop: UITextDropRequest) -> UITextDropProposal {
            guard drop.dropSession.items.contains(where: \.itemProvider.hasMedia) else { return drop.suggestedProposal }
            let proposal = UITextDropProposal(operation: .copy)
            proposal.dropPerformer = .delegate
            return proposal
        }
        func textDroppableView(_ v: UIView & UITextDroppable, willPerformDrop drop: UITextDropRequest) {
            let pictures = drop.dropSession.items.map(\.itemProvider).filter(\.hasMedia)
            if !pictures.isEmpty { field.onPictures(pictures) }
        }
    }
}

extension NSItemProvider {
    var hasMedia: Bool { hasItemConformingToTypeIdentifier(UTType.image.identifier) || isVideo }
    /// The moving part of a Live Photo does not make it a video.
    private var isVideo: Bool { hasItemConformingToTypeIdentifier(UTType.movie.identifier) && !hasItemConformingToTypeIdentifier(UTType.image.identifier) }

    /// Begins at once: after a drop there is no second chance.
    @MainActor func chosen() -> Task<Chosen?, Never> {
        let (stream, end) = AsyncStream<Chosen?>.makeStream()
        if isVideo {
            _ = loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { file, _ in
                // The file is gone as soon as this returns.
                end.yield(file.flatMap { try? ChosenVideo.copy($0) }.map(Chosen.video))
                end.finish()
            }
        } else {
            // Other apps also offer pictures in forms of their own, which are no image files.
            let files = Set(CGImageSourceCopyTypeIdentifiers() as? [String] ?? [])
            guard let type = registeredTypeIdentifiers.first(where: files.contains) else { return Task { nil } }
            _ = loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                end.yield(data.map(Chosen.picture))
                end.finish()
            }
        }
        return Task {
            // Without its provider the loading stops.
            defer { withExtendedLifetime(self) {} }
            for await chosen in stream { return chosen }
            return nil
        }
    }
}
