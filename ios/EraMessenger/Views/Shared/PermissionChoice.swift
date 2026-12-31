import EraCore
import SwiftUI

extension PermissionMode {
    var title: String {
        switch self {
        case .ask: String(localized: "Ask every time")
        case .auto: String(localized: "Let Claude decide")
        case .bypass: String(localized: "Never ask")
        }
    }

    var symbol: String {
        switch self {
        case .ask: "hand.raised"
        case .auto: "wand.and.sparkles"
        case .bypass: "bolt"
        }
    }

    /// What it means for the user.
    var meaning: String {
        switch self {
        case .ask: String(localized: "Claude asks you before it runs a command or changes a file.")
        case .auto: String(localized: "Claude judges each action itself and skips what it finds risky. It may still ask you now and then.")
        case .bypass: String(localized: "Claude does everything without asking, including deleting files and running commands.")
        }
    }
}

/// The three ways, as a menu behind any row.
struct PermissionMenu<Row: View>: View {
    let mode: PermissionMode
    let choose: (PermissionMode) -> Void
    @ViewBuilder let row: Row

    var body: some View {
        Menu {
            Picker("Permissions", selection: Binding { mode } set: { choose($0) }) {
                ForEach(PermissionMode.allCases, id: \.self) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
            .pickerStyle(.inline)
        } label: { row }
    }
}
