// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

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
                if destinations.current.kind == .smb {
                    Tab("Network", systemImage: "network", value: .network) {
                        pinned(NetworkSettings(destinations: destinations))
                    }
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
        .containerBackground(Color.paper, for: .window)
        .toolbarBackground(Color.paper, for: .windowToolbar)
    }

    /// The pane last used, unless it isn't there now.
    private var shownPane: Binding<Pane> {
        Binding(get: { isShown(pane) ? pane : .general }, set: { pane = $0 })
    }

    private func isShown(_ pane: Pane) -> Bool {
        switch pane {
        case .general, .about: true
        case .destination: !SampleShots.isOn
        case .network: !SampleShots.isOn && destinations.current.kind == .smb
        case .testing:
            #if TEST_MODE
            !SampleShots.isOn
            #else
            false
            #endif
        }
    }

    /// With Test Mode's banner above while it's on or switched, on every pane, as far from the
    /// window's edges as from the form below.
    private func pinned(_ content: some View) -> some View {
        #if TEST_MODE
        content.safeAreaInset(edge: .top, spacing: 0) {
            if TestModeBanner.isShown(testMode: testMode) {
                TestModeBanner()
                    .padding([.horizontal, .top], 20)
                    // The form scrolls under it.
                    .background(Color.paper)
            }
        }
        #else
        content
        #endif
    }
}

/// Waiting for cards, what happens to a card after importing it, and updates.
private struct GeneralSettings: View {
    let destinations: Destinations
    let updater: SPUUpdater?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        BrandForm {
            CardWaitingSection(waiting: .shared)
            EraseModeSection(destination: destinations.current)
            if let updater { UpdaterSettings(updater: updater) }
            ResetSection { dismiss() }
        }
    }
}
