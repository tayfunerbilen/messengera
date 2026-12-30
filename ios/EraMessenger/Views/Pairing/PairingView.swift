import AVFoundation
import EraCore
import SwiftUI

/// The first screen, and later the way back when the Mac no longer accepts this phone.
struct PairingView: View {
    /// From a link opened outside the app.
    var offered: PairingCode?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var isScanning = false
    @State private var isPasting = false
    /// Read by the scanner or pasted, used once that screen is gone.
    @State private var entered: PairingCode?
    @State private var unconfirmed: PairingCode?
    @State private var isBusy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Space.l) {
                    AppMark().padding(.bottom, Space.l)
                    Text("Mac'ini bağla").font(.largeTitle.bold())
                    Text("Mac'inde \(Text(verbatim: Pairing.command).font(.body.monospaced().weight(.semibold)).foregroundStyle(Color(.label))) yaz, çıkan kodu okut")
                        .foregroundStyle(Color.meta)
                    if let error { Text(verbatim: error).foregroundStyle(Color.danger).padding(.top, Space.m) }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
                .frame(maxWidth: .infinity)
                .padding(Space.xxl)
            }
            .defaultScrollAnchor(.center)
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaInset(edge: .bottom) {
                Button("Kodu okut") { Task { await scan() } }
                    .buttonStyle(.decision(.primary, isSending: isBusy))
                    .frame(maxWidth: 420)
                    .padding(.horizontal, Space.xxl)
                    .padding(.bottom, Space.xl)
            }
            .toolbar {
                if model.isPaired { ToolbarItem(placement: .cancellationAction) { Button("Vazgeç") { dismiss() } } }
                ToolbarItem(placement: .topBarTrailing) { Button("Yapıştır") { isPasting = true } }
            }
            .disabled(isBusy)
        }
        .fullScreenCover(isPresented: $isScanning, onDismiss: useEntered) { ScannerView { entered = $0 } }
        .sheet(isPresented: $isPasting, onDismiss: useEntered) { PasteCodeView { entered = $0 } }
        .onChange(of: offered, initial: true) { _, code in if let code { unconfirmed = code } }
        .alert("Bu Mac bağlansın mı?", isPresented: isConfirming, presenting: unconfirmed) { code in
            Button("Bağla") { Task { await pair(code) } }
            Button("Vazgeç", role: .cancel) { model.offeredPairing = nil }
        } message: { code in
            if model.isPaired {
                Text("“\(code.macName)” bağlanır, bu iPhone'daki sohbetler silinir.")
            } else {
                Text(verbatim: "\(code.macName)\n\(URL(string: code.relay)?.host() ?? code.relay)")
            }
        }
        #if DEBUG
        .onAppear {
            if Demo.screen?.hasPrefix("paste") == true { isPasting = true }
            if Demo.screen?.hasPrefix("scanner") == true { isScanning = true }
            if Demo.screen == "pairing-failed" { error = AppModel.pairingError(URLError(.timedOut)) }
            if Demo.screen == "pairing-busy" { isBusy = true }
        }
        #endif
    }

    private var isConfirming: Binding<Bool> { Binding { unconfirmed != nil } set: { if !$0 { unconfirmed = nil } } }

    /// Without a camera the code can still be pasted.
    private func scan() async {
        error = nil
        if await AVCaptureDevice.requestAccess(for: .video), ScannerView.isAvailable { isScanning = true } else { isPasting = true }
    }

    /// Whoever holds the phone to the code has decided. A question is left only where something would be lost.
    private func useEntered() {
        guard let code = entered else { return }
        entered = nil
        if model.isPaired { unconfirmed = code } else { Task { await pair(code) } }
    }

    private func pair(_ code: PairingCode) async {
        isBusy = true
        error = await model.pair(code)
        model.offeredPairing = nil
        isBusy = false
        if error == nil { dismiss() } else { Haptic.error.play() }
    }
}
