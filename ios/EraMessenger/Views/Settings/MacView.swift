import EraCore
import SwiftUI

/// The connected Mac: whether it can be reached, and the way to part from it.
struct MacView: View {
    @Environment(AppModel.self) private var model
    @State private var isAsking = false
    @State private var isRemoving = false

    var body: some View {
        List {
            Section {
                row("Sunucu", model.link.serverState)
                row("Mac", model.link.macState)
                row("Uygulama kapalıyken arama", model.hasVoIPToken ? "Açık" : "Kapalı")
                row("Sürüm", AppModel.version)
            }
            Section {
                Button(role: .destructive) { isAsking = true } label: {
                    HStack {
                        Text("Mac'i kaldır").foregroundStyle(Color.danger)
                        Spacer()
                        if isRemoving { ProgressView() }
                    }
                }
                .confirmationDialog("Mac kaldırılsın mı?", isPresented: $isAsking, titleVisibility: .visible) {
                    Button("Kaldır", role: .destructive, action: remove)
                    Button("Vazgeç", role: .cancel) {}
                } message: {
                    Text("Sohbetler bu iPhone'dan silinir.")
                }
            }
        }
        .disabled(isRemoving)
        .onCanvas()
        .navigationTitle(Text(verbatim: model.macName))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isRemoving)
        #if DEBUG
        .onAppear { if Demo.screen == "mac-remove" { isAsking = true } }
        #endif
    }

    private func row(_ title: LocalizedStringKey, _ value: String) -> some View {
        LabeledContent(title) { Text(verbatim: value).foregroundStyle(Color.meta) }
    }

    /// Takes a moment, because the Mac is told first.
    private func remove() {
        isRemoving = true
        Task {
            await model.unpair()
            isRemoving = false
        }
    }
}

extension AppModel {
    var macName: String { store.macName.isEmpty ? pairing?.macName ?? "Mac" : store.macName }
}

extension RelayLink {
    var macState: String {
        switch problem {
        case nil: "Bağlı"
        case .noNetwork: "İnternet yok"
        case .connecting: "Bağlanıyor…"
        case .macOffline: "Çevrimdışı"
        case .refused: "Bağlantı kesildi"
        }
    }
    var serverState: String { status == .connected && hasNetwork ? "Bağlı" : macState }
}
