import EraCore
import SwiftUI

/// Loads, decrypts and shows one attachment at a suitable size.
struct AttachmentImage: View {
    /// `ready(nil)`: a video without a still.
    enum Phase { case loading, ready(UIImage?), failed(String, canRetry: Bool) }

    @Environment(AppModel.self) private var model
    let attachment: Attachment
    let maxPixels: Int
    var mode: ContentMode = .fill
    var isZoomable = false
    /// One tap on a zoomable picture. It waits whether a second one follows.
    var onTap: () -> Void = {}
    @State private var phase = Phase.loading
    @State private var attempt = 0

    var body: some View {
        ZStack {
            switch phase {
            case .loading: ProgressView()
            case .ready(nil): Color.clear
            case .ready(let image?):
                if isZoomable {
                    ZoomableImage(image: image, onTap: onTap)
                } else {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: mode)
                }
            case .failed(let text, let canRetry):
                VStack(spacing: 8) {
                    Image(systemName: "photo.badge.exclamationmark").font(.title2)
                    Text(verbatim: text).font(.footnote).multilineTextAlignment(.center)
                    if canRetry { Button("Yeniden dene") { attempt += 1 }.font(.footnote.weight(.semibold)).frame(minHeight: Hit.min) }
                }
                .foregroundStyle(Color.meta).padding(8)
            }
        }
        .task(id: attempt) {
            phase = .loading
            if let new = await Self.load(attachment, maxPixels: maxPixels, from: model.images) { phase = new }
        }
        // Large pictures of other pages would fill the memory.
        .onDisappear { if isZoomable { phase = .loading } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: "\(attachment.number) numaralı fotoğraf"))
    }

    /// Nil when nobody waits for it any more.
    static func load(_ a: Attachment, maxPixels: Int, from images: ImageStore) async -> Phase? {
        guard let picture = a.picture else { return .ready(nil) }
        do {
            return .ready(try await images.image(picture, maxPixels: maxPixels))
        } catch {
            let failure = error as? ImageStore.Failure ?? .offline
            return Task.isCancelled ? nil : .failed(a.text(for: failure), canRetry: failure == .offline)
        }
    }
}

/// The number the user says aloud: "2 numarayı seçtim".
struct NumberBadge: View {
    let number: Int
    @ScaledMetric(relativeTo: .subheadline) private var side = 26.0

    var body: some View {
        Text(number, format: .number)
            .font(.subheadline.weight(.bold)).monospacedDigit()
            .foregroundStyle(.white)
            .frame(minWidth: side, minHeight: side)
            .background(.black.opacity(0.65), in: .circle)
            .accessibilityHidden(true)
    }
}
