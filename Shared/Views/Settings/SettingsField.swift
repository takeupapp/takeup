// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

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
    /// Nil to look in the Keychain.
    var hasSaved: Bool?

    @State private var isInKeychain = false

    var body: some View {
        LabeledContent("Password") {
            SecureField("Password", text: $password, prompt: Text(hasSaved ?? isInKeychain ? "Saved" : "Required"))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .textContentType(.password)
        }
        .onAppear(perform: look)
        // The field is emptied once what was typed in it has been saved.
        .onChange(of: password.isEmpty) { look() }
    }

    private func look() {
        guard hasSaved == nil else { return }
        isInKeychain = NASPasswords.device.password(for: NAS.settings) != nil
    }
}
