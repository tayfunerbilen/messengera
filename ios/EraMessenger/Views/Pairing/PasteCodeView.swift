import EraCore
import SwiftUI

/// For a code that comes as text, or when there is no camera.
struct PasteCodeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// Only when a Mac is connected already: whether it is replaced is asked on the screen below.
    let onCode: (PairingCode) -> Void
    @State private var text = ""
    @State private var error: String?
    @State private var isBusy = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    VStack(alignment: .leading, spacing: Space.l) {
                        TextField("Code", text: $text, axis: .vertical)
                            .lineLimit(3...6)
                            .font(.command)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onChange(of: text) { error = nil }
                        PasteButton(payloadType: String.self) { if let s = $0.first { Task { @MainActor in text = s } } }
                            .buttonBorderShape(.capsule)
                    }
                    .padding(Space.xl)
                    .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: Radius.card, style: .continuous))
                    if let error {
                        Text(verbatim: error).font(.quoteText).foregroundStyle(Color.danger).padding(.horizontal, Space.xl).padding(.top, -Space.m)
                    }
                    Button("Connect") { Task { await connect() } }
                        .buttonStyle(.decision(.primary, isSending: isBusy))
                        .disabled(text.trimmed.isEmpty)
                }
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity)
                .padding(Space.xl)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Color.canvas)
            .navigationTitle("Paste the code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .disabled(isBusy)
        }
        .interactiveDismissDisabled(isBusy)
        #if DEBUG
        .task {
            guard Demo.screen == "paste-wrong" else { return }
            text = "https://example.com/code"
            try? await Task.sleep(for: .milliseconds(100))
            error = PairingCode.wrongPaste
        }
        #endif
    }

    private func connect() async {
        guard let code = PairingCode(pasted: text) else {
            error = PairingCode.wrongPaste
            return Haptic.error.play()
        }
        if model.isPaired {
            onCode(code)
            return dismiss()
        }
        isBusy = true
        error = await model.pair(code)
        isBusy = false
        if error != nil { Haptic.error.play() }
    }
}

extension PairingCode {
    static let wrongScan = String(localized: "That's not a valid code. Scan the one on your Mac.")
    static let wrongPaste = String(localized: "That's not a valid code. Paste the one from your Mac.")

    /// Terminals wrap long lines, so line breaks and spaces are removed.
    init?(pasted: String) {
        let s = pasted.components(separatedBy: .whitespacesAndNewlines).joined()
        guard let u = URL(string: s), let c = try? PairingCode(url: u) else { return nil }
        self = c
    }
}
