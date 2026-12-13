// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Settings as the iPad's own Settings app lays them out: a summary row per area, each opening a
/// page with what the Mac shows in that area's pane. Each page applies its own changes, so the
/// sheet only needs Done. On the iPhone they're a tab, with nothing to dismiss.
struct SettingsView: View {
    let model: AppModel
    var isTab = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize
    @AppStorage(EraseMode.key) private var eraseMode = EraseMode.default
    @AppStorage(PhotosOption.key) private var addsToPhotos = false
    #if TEST_MODE
    @AppStorage(Sandbox.testModeKey) private var testMode = false
    #endif

    private var destinations: Destinations { model.destinations }
    private var destination: Destination { destinations.current }

    /// Where imports go, and Photos too when shots are added there as well.
    private var destinationSummary: String {
        guard destination.isConfigured, destination.kind != .photos, addsToPhotos, PhotosOption.isAvailable else { return destination.summary }
        return "\(destination.summary), plus Photos library"
    }

    var body: some View {
        NavigationStack {
            BrandForm {
                #if TEST_MODE
                // In the list rather than pinned over it, which the large title scrolled under.
                if TestModeBanner.isShown(testMode: testMode) {
                    Section {
                        TestModeBanner()
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }
                #endif
                rows
            }
                .navigationTitle("Settings")
                .navigationBarTitleDisplayMode(isTab ? .large : .inline)
                .toolbar {
                    if !isTab {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { dismiss() }
                        }
                    }
                }
        }
    }

    @ViewBuilder
    private var rows: some View {
        // Sample shots have a destination of their own, and the real one is set up after leaving them.
        if !SampleShots.isOn {
            Section {
                NavigationLink {
                    DestinationSettings(destinations: destinations, sync: model.sync)
                        .navigationTitle("Destination")
                } label: {
                    row("Destination", systemImage: destination.symbol, detail: destinationSummary) {
                        connectionBadge
                    }
                }
                if destination.kind == .smb {
                    NavigationLink {
                        NetworkSettings(destinations: destinations)
                            .navigationTitle("Network")
                    } label: {
                        row("Network", systemImage: "network", detail: networkSummary) { EmptyView() }
                    }
                }
            }
        }
        Section {
            NavigationLink {
                BrandForm { EraseModeSection(destination: destination) }
                    .navigationTitle("After Importing")
            } label: {
                row("After Importing", systemImage: "sdcard", detail: eraseMode.title) { EmptyView() }
            }
        }
        Section {
            NavigationLink {
                AboutSettings()
                    .navigationTitle("About")
            } label: {
                row("About", systemImage: "info.circle", detail: "Version \(AboutSettings.version)") { EmptyView() }
            }
        }
        #if TEST_MODE
        if !SampleShots.isOn {
            Section {
                NavigationLink {
                    TestingSettings(destinations: destinations, importer: model.importer)
                        .navigationTitle("Testing")
                } label: {
                    row("Testing", systemImage: "testtube.2", detail: "Test Mode and test tools") {
                        if Sandbox.isTestMode { StatusBadge("On", tone: .marigold) }
                    }
                }
            }
        }
        #endif
        ResetSection { dismiss() }
    }

    /// Wide enough for the symbol at any text size.
    @ScaledMetric private var symbolWidth: CGFloat = 28

    private func row(_ title: String, systemImage: String, detail: String, @ViewBuilder badge: () -> some View) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .foregroundStyle(Color.accentColor)
                .frame(width: symbolWidth)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(textSize.isAccessibilitySize ? nil : 1)
                // Under the title with large text, which beside it leaves room for neither.
                if textSize.isAccessibilitySize { badge() }
            }
            Spacer(minLength: 8)
            if !textSize.isAccessibilitySize { badge() }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var connectionBadge: some View {
        switch model.library.status {
        case .ready: StatusBadge("Connected", tone: .fern)
        case .notConnected: StatusBadge("Not connected", tone: .marigold)
        case .idle, .refreshing: EmptyView()
        }
    }

    private var networkSummary: String {
        let settings = destination.smb
        if settings.awayAddress.isEmpty { return "Home address only" }
        return "Away: \(settings.awayAddress)"
    }
}
