import EraCore
import SwiftUI

extension Manner {
    static let nameKey = "manner.name", styleKey = "manner.style"

    static func chosen(_ defaults: UserDefaults = .standard) -> Manner {
        Manner(name: defaults.string(forKey: nameKey), style: defaults.string(forKey: styleKey).flatMap(Style.init) ?? .warm)
    }
}

extension Manner.Style {
    var title: String {
        switch self {
        case .warm: String(localized: "Friendly")
        case .chatty: String(localized: "Chatty")
        case .brief: String(localized: "Short and clear")
        case .formal: String(localized: "Formal")
        }
    }

    /// The same news in each of them.
    var example: String {
        switch self {
        case .warm: String(localized: "“The new screen is ready, want to have a look?”")
        case .chatty: String(localized: "“The new screen is ready, and I think it turned out great! What do you think?”")
        case .brief: String(localized: "“New screen is ready. Install it?”")
        case .formal: String(localized: "“The new screen is ready. Would you like to review it?”")
        }
    }
}

/// How Claude talks in a call. The Mac follows it from the next call on.
struct MannerView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Manner.nameKey) private var name = ""
    @AppStorage(Manner.styleKey) private var style = Manner.Style.warm
    @FocusState private var isNaming: Bool

    var body: some View {
        List {
            Section {
                TextField("Your name", text: $name)
                    .textContentType(.givenName)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($isNaming)
                    .onSubmit(model.mannerChanged)
                    .onChange(of: name) { if name.count > Manner.longestName { name = String(name.prefix(Manner.longestName)) } }
            } header: {
                Text("What should I call you?")
            } footer: {
                Text("For example Sarah or Dr. Miller. Leave it empty to use your name on the Mac.")
            }
            Section("How should I talk?") {
                ForEach(Manner.Style.allCases, id: \.self) { s in
                    StyleRow(style: s, isChosen: s == style) {
                        style = s
                        isNaming = false
                        model.mannerChanged()
                    }
                }
            }
        }
        .onCanvas()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Conversation")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: isNaming) { if !isNaming { model.mannerChanged() } }
        .onDisappear(perform: model.mannerChanged)
    }
}

private struct StyleRow: View {
    let style: Manner.Style
    let isChosen: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack(spacing: Space.m) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(verbatim: style.title).foregroundStyle(Color(.label))
                    Text(verbatim: style.example).font(.rowText).foregroundStyle(Color.meta)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "checkmark")
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.accentColor)
                    .opacity(isChosen ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}
