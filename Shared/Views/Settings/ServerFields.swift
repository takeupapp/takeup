// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Where imports go on an SMB destination: the server, who signs in, the share and the folder.
/// The iPad asks for the password here; the Mac signs in as Finder does, keeping it in the
/// Keychain.
struct ServerFields: View {
    @Binding var settings: NASSettings
    @Binding var password: String
    /// The share Test Mode uses instead, which stops this one being changed.
    var shareNote: String?

    var body: some View {
        SettingsField("Server", text: $settings.homeAddress, prompt: "DiskStation.local")
        SettingsField("User", text: $settings.user, prompt: Device.name == "iPad" ? "Required" : "Optional")
        #if os(iOS)
        PasswordField(password: $password)
        #endif
        SettingsField("Share", text: $settings.share, prompt: "Photos")
            .disabled(shareNote != nil)
            .foregroundStyle(shareNote == nil ? .primary : .secondary)
        if let shareNote { TestModeNote(shareNote) }
        SettingsField("Import folder", text: $settings.importFolder, prompt: "The whole share")
    }
}
