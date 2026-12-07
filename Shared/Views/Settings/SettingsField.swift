import SwiftUI

/// A labelled text field in a settings form, with its text on the trailing side.
struct SettingsField: View {
    let label: String
    @Binding var text: String
    var prompt: String?

    init(_ label: String, text: Binding<String>, prompt: String? = nil) {
        self.label = label
        _text = text
        self.prompt = prompt
    }

    var body: some View {
        LabeledContent(label) {
            TextField(label, text: $text, prompt: prompt.map { Text($0) })
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
        }
    }
}

/// The iPad's NAS password, shown as saved until a new one is typed.
struct PasswordField: View {
    @Binding var password: String
    var hasSaved = NASPasswords.device.password(for: NAS.settings) != nil

    var body: some View {
        LabeledContent("Password") {
            SecureField("Password", text: $password, prompt: Text(hasSaved ? "Saved" : "Required"))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .textContentType(.password)
        }
    }
}
