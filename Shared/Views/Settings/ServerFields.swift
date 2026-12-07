import SwiftUI

/// Where imports go on an SMB destination: the server, who signs in, the share and the folder.
/// The iPad asks for the password here; the Mac signs in as Finder does, keeping it in the
/// Keychain.
struct ServerFields: View {
    @Binding var settings: NASSettings
    @Binding var password: String
    /// Why the share can't be changed now, as something else is used instead.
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
        if let shareNote { Text(shareNote).font(.callout).foregroundStyle(.secondary) }
        SettingsField("Import folder", text: $settings.importFolder, prompt: "The whole share")
    }
}
