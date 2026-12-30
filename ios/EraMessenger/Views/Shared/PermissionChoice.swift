import EraCore
import SwiftUI

extension PermissionMode {
    var title: String {
        switch self {
        case .ask: String(localized: "Her işlemde sor")
        case .auto: String(localized: "Claude karar versin")
        case .bypass: String(localized: "Hiç sorma")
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
        case .ask: String(localized: "Claude komut çalıştırmadan ve dosya değiştirmeden önce senden izin ister.")
        case .auto: String(localized: "Claude her işlemi kendi değerlendirir, tehlikeli bulduklarını yapmaz. Bazen yine sana sorabilir.")
        case .bypass: String(localized: "Claude dosya silmek ve komut çalıştırmak dahil her şeyi izin istemeden yapar.")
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
            Picker("İzinler", selection: Binding { mode } set: { choose($0) }) {
                ForEach(PermissionMode.allCases, id: \.self) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
            .pickerStyle(.inline)
        } label: { row }
    }
}
