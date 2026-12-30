import SwiftUI

/// Above the first chat, only while something is wrong.
struct ConnectionLine: View {
    /// False: the Mac is away.
    let isConnecting: Bool

    var body: some View {
        HStack(spacing: Space.m) {
            if isConnecting { ProgressView().controlSize(.small) }
            Text(isConnecting ? "Bağlanıyor…" : "Mac çevrimdışı")
        }
        .font(.rowText)
        .foregroundStyle(Color.meta)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}
