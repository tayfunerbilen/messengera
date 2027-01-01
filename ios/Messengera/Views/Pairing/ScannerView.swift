import EraCore
import SwiftUI
import VisionKit

/// The camera, and a frame for the code. Opened only when the app may use the camera.
struct ScannerView: View {
    static var isAvailable: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }

    @Environment(\.dismiss) private var dismiss
    let onCode: (PairingCode) -> Void
    @State private var isDone = false
    /// Counts what was read and is no code of a Mac.
    @State private var wrong = 0
    @State private var isWrongShown = false

    var body: some View {
        ZStack {
            Color.black
            if Demo.isOff { QRScanner(onText: read) }
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(.white, lineWidth: 3)
                .frame(width: 240, height: 240)
                .accessibilityHidden(true)
        }
        .ignoresSafeArea()
        .safeAreaInset(edge: .top) {
            Button("Close", systemImage: "xmark") { dismiss() }
                .labelStyle(.iconOnly).font(.body.weight(.semibold)).foregroundStyle(.white)
                .frame(width: Hit.min, height: Hit.min)
                .floatingOverPhoto(in: .circle)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Space.xl).padding(.vertical, Space.m)
        }
        .safeAreaInset(edge: .bottom) {
            if isWrongShown {
                Text(verbatim: PairingCode.wrongScan)
                    .font(.rowText.weight(.medium)).foregroundStyle(.white).multilineTextAlignment(.center)
                    .padding(.horizontal, Space.xl).padding(.vertical, Space.l)
                    .background(.black.opacity(0.7), in: .rect(cornerRadius: Radius.field, style: .continuous))
                    .padding(Space.xxl)
                    .transition(.opacity)
            }
        }
        .animation(.fade, value: isWrongShown)
        .preferredColorScheme(.dark)
        .task(id: wrong) {
            guard wrong > 0 else { return }
            if !isWrongShown {
                isWrongShown = true
                Haptic.error.play()
                AccessibilityNotification.Announcement(PairingCode.wrongScan).post()
            }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { isWrongShown = false }
        }
        #if DEBUG
        .onAppear { if Demo.screen == "scanner-wrong" { wrong = 1 } }
        #endif
    }

    private func read(_ text: String) {
        guard !isDone else { return }
        guard let code = PairingCode(pasted: text) else { return wrong += 1 }
        isDone = true
        Haptic.success.play()
        onCode(code)
        dismiss()
    }
}

private struct QRScanner: UIViewControllerRepresentable {
    let onText: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onText) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let v = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced, isHighlightingEnabled: true)
        v.delegate = context.coordinator
        try? v.startScanning()
        return v
    }
    func updateUIViewController(_ v: DataScannerViewController, context: Context) { if !v.isScanning { try? v.startScanning() } }
    static func dismantleUIViewController(_ v: DataScannerViewController, coordinator: Coordinator) { v.stopScanning() }

    @MainActor final class Coordinator: DataScannerViewControllerDelegate {
        private let onText: (String) -> Void
        init(_ onText: @escaping (String) -> Void) { self.onText = onText }

        func dataScanner(_ s: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let b) in items { if let text = b.payloadStringValue { onText(text) } }
        }
    }
}
