import SwiftUI

/// Clock, one tick, two ticks or an exclamation mark, as in every messenger. Blue ones were read.
struct Ticks: View {
    @Environment(\.accessibilityDifferentiateWithoutColor) private var needsShape
    let tick: Tick

    var body: some View {
        sign.accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: tick.spoken))
    }

    @ViewBuilder private var sign: some View {
        switch tick {
        case .onPhone: Image(systemName: "clock")
        case .sent: Image(systemName: "checkmark")
        case .onMac: double
        case .read: double.foregroundStyle(Color.tickRead).fontWeight(needsShape ? .black : nil)
        case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.danger)
        }
    }

    private var double: some View {
        Image(systemName: "checkmark")
            .padding(.trailing, 5)
            .overlay(alignment: .trailing) { Image(systemName: "checkmark") }
    }
}
