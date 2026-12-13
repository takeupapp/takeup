// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The version, error reports and the activity log for reporting a problem, acknowledgements, and on the Mac a way to
/// support Takeup: the App Store takes tips only through In-App Purchase.
struct AboutSettings: View {
    static let privacyURL = URL(string: "https://takeupapp.com/privacy.html")!
    static let helpURL = URL(string: "https://takeupapp.com/support.html")!
    #if os(macOS)
    static let supportURL = URL(string: "https://buymeacoffee.com/keeganjones")!
    #endif

    nonisolated static var version: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    @AppStorage(ErrorReporting.key, store: ErrorReporting.defaults) private var sendsErrorReports = true
    #if os(macOS)
    @State private var showingAcknowledgements = false
    #endif

    var body: some View {
        BrandForm {
            Section {
                LabeledContent("Version", value: Self.version)
                    .textSelection(.enabled)
                #if os(macOS)
                Button("Acknowledgments…") { showingAcknowledgements = true }
                Link(destination: Self.supportURL) {
                    Label("Support Takeup", systemImage: "cup.and.saucer")
                        .foregroundStyle(Color.accentColor)
                }
                #else
                NavigationLink("Acknowledgments") { AcknowledgementsView() }
                #endif
            } footer: {
                #if os(macOS)
                Text("Takeup is made by one person. If it saves you time, you can buy them a coffee.")
                #endif
            }
            Section {
                Link("Privacy Policy", destination: Self.privacyURL)
                Link("Help and Support", destination: Self.helpURL)
            }
            Section {
                Toggle("Send Error Reports", isOn: $sendsErrorReports)
                    .onChange(of: sendsErrorReports) { _, on in ErrorReporting.setEnabled(on) }
            } footer: {
                Text("Tells the developer what went wrong and on which version and device, never the names of your files, folders, cards or NAS.")
            }
            ShareActivityLogSection()
            #if os(iOS)
            TipJarSection()
            #endif
        }
        #if os(iOS)
        .loadsTips()
        #endif
        #if os(macOS)
        .sheet(isPresented: $showingAcknowledgements) {
            AcknowledgementsView()
                .frame(width: 520, height: 560)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showingAcknowledgements = false }
                    }
                }
        }
        #endif
    }
}
