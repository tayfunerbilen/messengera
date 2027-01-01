import SwiftUI

/// What the user should know about the connection. Nil when all is well.
enum ConnectionProblem: Equatable, Sendable {
    case noNetwork, connecting, macOffline
    /// Only pairing again helps.
    case refused

    init?(status: RelayLink.Status, isMacOnline: Bool, hasNetwork: Bool = true, isUpToDate: Bool = true) {
        switch status {
        case .refused: self = .refused
        case _ where !hasNetwork: self = .noNetwork
        case .offline, .connecting: self = .connecting
        case .connected where !isMacOnline: self = .macOffline
        case .connected where !isUpToDate: self = .connecting
        case .connected: return nil
        }
    }
}

extension RelayLink {
    var problem: ConnectionProblem? { ConnectionProblem(status: status, isMacOnline: isMacOnline, hasNetwork: hasNetwork, isUpToDate: isUpToDate) }
}

/// Leads to a new code when the Mac no longer accepts this phone.
struct ReconnectButton: View {
    @Environment(AppModel.self) private var model
    @State private var isPairing = false

    var body: some View {
        // Coloured inside: the screen that opens would inherit it.
        Button { isPairing = true } label: { Text("Connect again").foregroundStyle(.tint) }
            .fullScreenCover(isPresented: $isPairing) { PairingView() }
            .onChange(of: model.chatRequests) { isPairing = false }
            #if DEBUG
            .onAppear { if Demo.screen == "pairing-refused" { isPairing = true } }
            #endif
    }
}
