// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The version, error reports and the activity log for reporting a problem, acknowledgements, and on the Mac a way to
/// support Takeup: the App Store takes tips only through In-App Purchase.
struct AboutSettings: View {
    static let privacyURL = URL(string: "https://takeupapp.com/privacy.html")!
    static let helpURL = URL(string: "https://takeupapp.com/support.html")!
    static let repoURL = URL(string: "https://github.com/takeupapp/takeup")!
    #if os(macOS)
    static let supportURL = URL(string: "https://buymeacoffee.com/keeganjones")!
    #endif

    nonisolated static var version: String { AppVersion.description }

    @AppStorage(ErrorReporting.key, store: ErrorReporting.defaults) private var sendsErrorReports = true
    #if os(macOS)
    @State private var showingAcknowledgements = false
    #endif
    @State private var copiedVersion = false

    var body: some View {
        BrandForm {
            Section {
                LabeledContent("Version") {
                    HStack(spacing: Space.icon) {
                        Text(AppVersion.label).textSelection(.enabled)
                        Button("Copy Version and Device", systemImage: copiedVersion ? "checkmark" : "doc.on.doc", action: copyVersion)
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help("Copy the version and this \(Device.name)'s model, for a message about a problem")
                            .accessibilityHint("For a message about a problem. Nothing of yours is in it.")
                    }
                }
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
                Text(SupportAskRow.pitch)
                #endif
            }
            Section {
                Link("Privacy Policy", destination: Self.privacyURL).foregroundStyle(.tint)
                Link("Help and Support", destination: Self.helpURL).foregroundStyle(.tint)
                Link("Email Support", destination: SupportInfo.emailURL).foregroundStyle(.tint)
                Link("Star Takeup on GitHub", destination: Self.repoURL).foregroundStyle(.tint)
            }
            Section {
                Toggle("Send Error Reports", isOn: $sendsErrorReports)
                    .onChange(of: sendsErrorReports) { _, on in ErrorReporting.setEnabled(on) }
            } footer: {
                Text(ErrorReporting.note)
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

    private func copyVersion() {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(SupportInfo.line, forType: .string)
        #else
        UIPasteboard.general.string = SupportInfo.line
        #endif
        copiedVersion = true
        Announcer.say("Copied")
        Task {
            try? await Task.sleep(for: .seconds(2))
            copiedVersion = false
        }
    }
}
