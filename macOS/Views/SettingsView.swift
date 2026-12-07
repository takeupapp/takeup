import ServiceManagement
import Sparkle
import SwiftUI

/// The Settings window: a pane per area, reopening on the one last used. The window takes each
/// pane's name as its title.
struct SettingsView: View {
    let destinations: Destinations
    let sync: NASSync
    let importer: Importer
    /// Nil in builds that can't update themselves.
    let updater: SPUUpdater?

    enum Pane: String {
        case general, destination, network, about, testing
    }

    static let paneKey = "settingsPane"
    @AppStorage(Self.paneKey) private var pane = Pane.general
    #if TEST_MODE
    @AppStorage(Sandbox.testModeKey) private var testMode = false
    #endif

    var body: some View {
        TabView(selection: shownPane) {
            Tab("General", systemImage: "gearshape", value: .general) {
                pinned(GeneralSettings(destinations: destinations, updater: updater))
            }
            // Sample shots have a destination of their own, and the real one is set up after leaving them.
            if !SampleShots.isOn {
                Tab("Destination", systemImage: "externaldrive.connected.to.line.below", value: .destination) {
                    pinned(DestinationSettings(destinations: destinations, sync: sync))
                }
                Tab("Network", systemImage: "network", value: .network) {
                    pinned(NetworkSettings(destinations: destinations))
                }
            }
            Tab("About", systemImage: "info.circle", value: .about) {
                pinned(AboutSettings())
            }
            #if TEST_MODE
            if !SampleShots.isOn {
                Tab("Testing", systemImage: "testtube.2", value: .testing) {
                    pinned(TestingSettings(destinations: destinations, importer: importer))
                }
            }
            #endif
        }
        // Tall enough for Destination's Connect button.
        .frame(width: 520, height: 560)
    }

    /// The pane last used, unless it isn't there now.
    private var shownPane: Binding<Pane> {
        Binding(get: { isShown(pane) ? pane : .general }, set: { pane = $0 })
    }

    private func isShown(_ pane: Pane) -> Bool {
        switch pane {
        case .general, .about: true
        case .destination, .network: !SampleShots.isOn
        case .testing:
            #if TEST_MODE
            !SampleShots.isOn
            #else
            false
            #endif
        }
    }

    /// With the Test Mode notice above, while Test Mode waits for Takeup to reopen.
    private func pinned(_ content: some View) -> some View {
        #if TEST_MODE
        content.safeAreaInset(edge: .top, spacing: 0) {
            if testMode != Sandbox.isTestMode {
                TestModePendingBadge()
                    .padding(.top, 8)
            }
        }
        #else
        content
        #endif
    }
}

/// Opening at login, and what happens to a card after importing it.
private struct GeneralSettings: View {
    let destinations: Destinations
    let updater: SPUUpdater?

    @Environment(\.dismiss) private var dismiss
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var error: String?
    /// The switch is being put back after an error, not turned by the user.
    @State private var isPuttingBack = false

    var body: some View {
        Form {
            Section {
                Toggle("Open at login", isOn: $opensAtLogin)
                    .onChange(of: opensAtLogin) { _, on in
                        if isPuttingBack { isPuttingBack = false } else { apply(on) }
                    }
            } footer: {
                VStack(alignment: .leading) {
                    Text("Takeup opens when you log in and finishes any uploads that were interrupted by quitting or shutting down.")
                    if let error {
                        Text(error).foregroundStyle(.red)
                    }
                }
            }
            EraseModeSection(destination: destinations.current)
            PhotosSection()
            if let updater { UpdaterSettings(updater: updater) }
            ResetSection { dismiss() }
        }
        .formStyle(.grouped)
    }

    private func apply(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            error = nil
        } catch {
            self.error = error.localizedDescription
            let isOn = SMAppService.mainApp.status == .enabled
            isPuttingBack = isOn != on
            opensAtLogin = isOn
        }
    }
}
