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

/// Waiting for cards, and what happens to a card after importing it.
private struct GeneralSettings: View {
    let destinations: Destinations
    let updater: SPUUpdater?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            CardWaitingSection(waiting: .shared)
            EraseModeSection(destination: destinations.current)
            PhotosSection()
            if let updater { UpdaterSettings(updater: updater) }
            ResetSection { dismiss() }
        }
        .formStyle(.grouped)
    }
}
