import EraCore
import SwiftUI

/// The pictures and videos of one message: one in its own shape, more in rows of two.
struct PhotoGrid: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let photos: [Attachment]
    /// The chat they belong to.
    let session: String
    /// The choices of the question name the photos by their number.
    var isNumbered = false
    @State private var opened: Attachment?
    @Namespace private var zoom
    private static let gap: CGFloat = 3, highest: CGFloat = 320, most = 4

    var body: some View {
        // Not lazy: inside the thread a lazy grid can leave out rows that are on the screen.
        VStack(spacing: Self.gap) {
            // By place: a photo gets another id once it is sent, and must not be loaded again for that.
            ForEach(rows, id: \.lowerBound) { row in
                HStack(spacing: Self.gap) {
                    ForEach(row, id: \.self) { i in tile(i).aspectRatio(row.count == 1 && photos.count > 1 && columns > 1 ? ratio * 2 : ratio, contentMode: .fit) }
                }
            }
        }
        .frame(maxWidth: Self.width(of: photos))
        .clipShape(.rect(cornerRadius: Radius.photo, style: .continuous))
        .fullScreenCover(item: $opened) { ImageViewer(photos: photos, start: $0.id, session: session, zoom: zoom) }
        .onChange(of: model.chatRequests) { opened = nil }
        #if DEBUG
        .onAppear { if Demo.screen?.hasPrefix("viewer") == true { opened = photos.last } }
        #endif
    }

    private func tile(_ index: Int) -> some View {
        let p = photos[index], more = index == shown - 1 ? photos.count - shown : 0
        return PhotoTile(photo: p, number: isNumbered && more == 0 ? p.number : nil, mark: more > 0 ? nil : photos.count > 1 ? 44 : 52) { opened = p }
            .overlay {
                if more > 0 {
                    Color.black.opacity(0.5).overlay { Text(verbatim: "+\(more)").font(.title2.weight(.semibold)).foregroundStyle(.white) }.allowsHitTesting(false)
                }
            }
            .photoSource(p.id, in: zoom)
            .accessibilityLabel(Text(verbatim: photos.spoken(index)))
    }

    private var columns: Int { typeSize.isAccessibilitySize ? 1 : 2 }
    private var shown: Int { min(photos.count, Self.most) }
    /// An odd one out comes last and is as wide as two.
    private var rows: [Range<Int>] { stride(from: 0, to: shown, by: columns).map { $0..<min($0 + columns, shown) } }
    private var ratio: CGFloat { Self.ratio(of: photos) }

    /// One shape for all of them, so that nothing important is cut off when they are alike.
    private static func ratio(of photos: [Attachment]) -> CGFloat {
        let all = photos.compactMap { a in a.width.flatMap { w in a.height.map { h in h > 0 ? CGFloat(w) / CGFloat(h) : 1 } } }
        return min(max(all.min() ?? 4 / 3, 3 / 4), 16 / 9)
    }

    /// A single tall photo is not as wide as the bubble may be; its caption keeps to the same width.
    static func width(of photos: [Attachment]) -> CGFloat { photos.count == 1 ? highest * ratio(of: photos) : .infinity }
}
