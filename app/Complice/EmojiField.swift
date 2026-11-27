import SwiftUI
import UIKit

/// A field for one emoji that opens straight on the emoji keyboard, so nobody has to switch
/// keyboards to pick one. Typing another emoji replaces it. `onPick` runs after each pick.
struct EmojiField: UIViewRepresentable {
    @Binding var emoji: String
    @Binding var editing: Bool
    let size: CGFloat
    var onPick: () -> Void = {}

    func makeUIView(context: Context) -> EmojiTextField {
        let field = EmojiTextField()
        field.delegate = context.coordinator
        field.font = .systemFont(ofSize: size)
        field.textAlignment = .center
        field.tintColor = .clear // no caret: there's only ever one character
        field.returnKeyType = .done
        field.accessibilityLabel = "Emoji"
        field.accessibilityHint = "Opens the emoji keyboard"
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed), for: .editingChanged)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateUIView(_ field: EmojiTextField, context: Context) {
        context.coordinator.parent = self
        if field.text != emoji { field.text = emoji }
        // Focus changes have to wait for the current SwiftUI update to finish.
        DispatchQueue.main.async {
            if editing, !field.isFirstResponder { field.becomeFirstResponder() }
            if !editing, field.isFirstResponder { field.resignFirstResponder() }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: EmojiField
        init(_ parent: EmojiField) { self.parent = parent }

        @objc func changed(_ field: UITextField) {
            let kept = lastEmoji(field.text ?? "")
            field.text = kept
            parent.emoji = kept
            if !kept.isEmpty { parent.onPick() }
        }

        func textFieldDidBeginEditing(_ field: UITextField) { if !parent.editing { parent.editing = true } }
        func textFieldDidEndEditing(_ field: UITextField) { if parent.editing { parent.editing = false } }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            parent.editing = false
            return false
        }
    }
}

/// Asks iOS for the emoji keyboard while this field is being edited.
final class EmojiTextField: UITextField {
    override var textInputContextIdentifier: String? { "" } // don't remember a different keyboard for it
    override var textInputMode: UITextInputMode? {
        UITextInputMode.activeInputModes.first { $0.primaryLanguage == "emoji" } ?? super.textInputMode
    }
}
