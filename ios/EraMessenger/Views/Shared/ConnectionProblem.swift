import SwiftUI

/// What the user should know about the connection. Nil when all is well.
enum ConnectionProblem {
    case connecting, macOffline
    /// Only pairing again helps.
    case refused

    init?(status: RelayLink.Status, isMacOnline: Bool) {
        switch status {
        case .refused: self = .refused
        case .offline, .connecting: self = .connecting
        case .connected where !isMacOnline: self = .macOffline
        case .connected: return nil
        }
    }
}

extension RelayLink {
    var problem: ConnectionProblem? { ConnectionProblem(status: status, isMacOnline: isMacOnline) }
}

extension AppModel {
    /// Below the name of a chat.
    func status(of thread: ThreadModel) -> String {
        switch link.status {
        case .connected: thread.isOnline && link.isMacOnline ? "çevrimiçi" : "çevrimdışı"
        case .offline, .connecting: "bağlanıyor…"
        case .refused: "çevrimdışı"
        }
    }
}

/// Leads to a new code when the Mac no longer accepts this phone.
struct ReconnectButton: View {
    @Environment(AppModel.self) private var model
    @State private var isPairing = false

    var body: some View {
        // Coloured inside: the screen that opens would inherit it.
        Button { isPairing = true } label: { Text("Yeniden bağla").foregroundStyle(.tint) }
            .fullScreenCover(isPresented: $isPairing) { PairingView() }
            .onChange(of: model.chatRequests) { isPairing = false }
            #if DEBUG
            .onAppear { if Demo.screen == "pairing-refused" { isPairing = true } }
            #endif
    }
}
