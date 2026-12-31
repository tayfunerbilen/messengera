import SwiftUI

/// The picture itself is the field: what is typed appears in it. Give `look` the colour of the chat (`AvatarColor.index(of:)`) when none was chosen yet.
struct EmojiSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var look: ChatAvatar
    @State private var emoji: String
    @State private var color: Int

    init(look: Binding<ChatAvatar>) {
        _look = look
        _emoji = State(initialValue: look.wrappedValue.emoji ?? "")
        _color = State(initialValue: look.wrappedValue.color ?? 0)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: Space.xxl) {
                ZStack {
                    Circle().fill(AvatarColor.all[color])
                    if emoji.isEmpty {
                        Image(systemName: "face.smiling").font(.system(size: 44)).foregroundStyle(.white.opacity(0.7))
                    } else {
                        Text(verbatim: emoji).font(.system(size: AvatarSize.info * 0.55))
                    }
                    EmojiField(text: $emoji)
                }
                .frame(width: AvatarSize.info, height: AvatarSize.info)
                colors
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.xl)
            .padding(.top, Space.m)
            .navigationTitle(String(localized: "Emoji"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        look = ChatAvatar(emoji: emoji, color: color)
                        dismiss()
                    }
                    .disabled(emoji.isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }

    private var colors: some View {
        HStack(spacing: 0) {
            ForEach(AvatarColor.all.indices, id: \.self) { i in
                Button { color = i } label: {
                    Circle().fill(AvatarColor.all[i]).frame(width: 30, height: 30)
                        .overlay { if i == color { Circle().stroke(AvatarColor.all[i], lineWidth: 2.5).padding(-4) } }
                        .frame(maxWidth: .infinity, minHeight: Hit.min)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(AvatarColor.names[i]))
                .accessibilityAddTraits(i == color ? .isSelected : [])
            }
        }
        .frame(maxWidth: 400)
    }
}

/// Shows nothing itself. Opens with the emoji keyboard and keeps the last emoji that was entered.
private struct EmojiField: UIViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.delegate = context.coordinator
        field.tintColor = .clear
        field.autocorrectionType = .no
        field.accessibilityLabel = String(localized: "Emoji")
        return field
    }
    func updateUIView(_ field: Field, context: Context) { field.accessibilityValue = text }

    final class Field: UITextField {
        /// Without an identifier iOS ignores the keyboard chosen below.
        override var textInputContextIdentifier: String? { "" }
        override var textInputMode: UITextInputMode? { UITextInputMode.activeInputModes.first { $0.primaryLanguage == "emoji" } ?? super.textInputMode }
        override func caretRect(for position: UITextPosition) -> CGRect { .zero }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { becomeFirstResponder() }
        }
    }

    @MainActor final class Coordinator: NSObject, UITextFieldDelegate {
        private let text: Binding<String>
        init(text: Binding<String>) { self.text = text }

        func textField(_ field: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
            if let emoji = string.last(where: \.isEmoji) { text.wrappedValue = String(emoji) }
            return false
        }
        func textFieldShouldReturn(_ field: UITextField) -> Bool { field.resignFirstResponder() }
    }
}

extension Character {
    /// Digits and signs such as ™ become emoji only together with a second scalar.
    var isEmoji: Bool { unicodeScalars.first.map { $0.properties.isEmojiPresentation || $0.properties.isEmoji && unicodeScalars.count > 1 } ?? false }
}
