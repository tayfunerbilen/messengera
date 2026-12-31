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
                row("Server", model.link.serverState)
                row("Mac", model.link.macState)
                row("Calls while the app is closed", model.hasVoIPToken ? String(localized: "On") : String(localized: "Off"))
                row("Version", AppModel.version)
            }
            Section {
                Button(role: .destructive) { isAsking = true } label: {
                    HStack {
                        Text("Remove Mac").foregroundStyle(Color.danger)
                        Spacer()
                        if isRemoving { ProgressView() }
                    }
                }
                .confirmationDialog("Remove this Mac?", isPresented: $isAsking, titleVisibility: .visible) {
                    Button("Remove", role: .destructive, action: remove)
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Your chats will be deleted from this iPhone.")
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
        case nil: String(localized: "Connected")
        case .noNetwork: String(localized: "No internet")
        case .connecting: String(localized: "Connecting…")
        case .macOffline: String(localized: "Offline")
        case .refused: String(localized: "Disconnected")
        }
    }
    var serverState: String { status == .connected && hasNetwork ? String(localized: "Connected") : macState }
}
