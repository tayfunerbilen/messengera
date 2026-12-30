import EraCore
import SwiftUI

/// Clock, one tick, two ticks or an exclamation mark, as in every messenger.
struct Ticks: View {
    let delivery: ChatMessage.Delivery

    var body: some View {
        switch delivery {
        case .sending: Image(systemName: "clock").accessibilityLabel("Gönderiliyor")
        case .queued: Image(systemName: "checkmark").accessibilityLabel("Gönderildi")
        case .delivered:
            Image(systemName: "checkmark")
                .padding(.trailing, 5)
                .overlay(alignment: .trailing) { Image(systemName: "checkmark") }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Ulaştı")
        case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.danger).accessibilityLabel("Gönderilemedi")
        }
    }
}
