import EraCore
import SwiftUI

/// Photos and videos that will go with the next message, above its text.
struct ChosenPhotos: View {
    let photos: [OutgoingPhoto]
    /// Still being read.
    let coming: Int
    let onRemove: (OutgoingPhoto) -> Void
    static let side: CGFloat = 64

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Space.m) {
                ForEach(Array(photos.enumerated()), id: \.element.id) { i, photo in
                    ChosenPhoto(photo: photo) { onRemove(photo) }
                        .accessibilityLabel(Text(verbatim: Attachment.place(photo.video == nil ? String(localized: "Photo") : String(localized: "Video"), i + 1, of: photos.count)))
                        .transition(.opacity)
                }
                ForEach(0..<coming, id: \.self) { _ in
                    ProgressView().frame(width: Self.side, height: Self.side).background(Color.meta.opacity(0.14), in: .rect(cornerRadius: Radius.photo, style: .continuous))
                }
            }
            .padding(.horizontal, Space.l)
        }
        .scrollIndicators(.hidden)
        .frame(height: Self.side)
    }
}

private struct ChosenPhoto: View {
    let photo: OutgoingPhoto
    let onRemove: () -> Void
    @State private var image: UIImage?

    var body: some View {
        Color.meta.opacity(0.14)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
            .overlay(alignment: .bottomLeading) {
                if let video = photo.video {
                    Label { Text(verbatim: CallTime.clock(PlayedTime.whole(Double(video.durationMs) / 1000))) } icon: { Image(systemName: "video.fill") }
                        .font(.system(size: 10, weight: .semibold)).labelStyle(.titleAndIcon).foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(.black.opacity(0.6), in: .capsule)
                        .padding(3)
                }
            }
            .frame(width: ChosenPhotos.side, height: ChosenPhotos.side)
            .clipShape(.rect(cornerRadius: Radius.photo, style: .continuous))
            .task {
                let data = photo.data
                image = await Task.detached { ImageStore.decode(data, maxPixels: 400).map { UIImage(cgImage: $0) } }.value
            }
            .accessibilityElement()
            .accessibilityAddTraits(.isImage)
            .accessibilityAction(named: "Remove", onRemove)
            .overlay(alignment: .topTrailing) {
                Button("Remove", systemImage: "xmark.circle.fill", action: onRemove)
                    .labelStyle(.iconOnly).font(.system(size: 20))
                    .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.6))
                    .padding(3)
                    .frame(width: Hit.min, height: Hit.min, alignment: .topTrailing)
                    .contentShape(.rect)
                    .buttonStyle(.plain)
            }
    }
}
