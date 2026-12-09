import SwiftUI

/// Settings as the iPad's own Settings app lays them out: a summary row per area, each opening a
/// page with what the Mac shows in that area's pane. Each page applies its own changes, so the
/// sheet only needs Done.
struct SettingsView: View {
    let model: AppModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize
    @AppStorage(EraseMode.key) private var eraseMode = EraseMode.default
    @AppStorage(PhotosOption.key) private var addsToPhotos = false
    @AppStorage(PhotosOption.everyKey) private var addsEveryKeeper = false
    @AppStorage(PhotosOption.rawKey) private var includesRaw = PhotosOption.includesRawByDefault
    #if TEST_MODE
    @AppStorage(Sandbox.testModeKey) private var testMode = false
    #endif

    private var destinations: Destinations { model.destinations }
    private var destination: Destination { destinations.current }

    private var photosSummary: String {
        if destination.kind == .photos { return includesRaw ? "With RAW Files" : "Without RAW Files" }
        guard addsToPhotos else { return "Off" }
        return addsEveryKeeper ? "Every Keeper" : "Shots You Choose"
    }

    var body: some View {
        NavigationStack {
            List {
                #if TEST_MODE
                if testMode != Sandbox.isTestMode {
                    TestModePendingBadge()
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                }
                #endif
                // Sample shots have a destination of their own, and the real one is set up after leaving them.
                if !SampleShots.isOn {
                    Section {
                        NavigationLink {
                            DestinationSettings(destinations: destinations, sync: model.sync)
                                .navigationTitle("Destination")
                        } label: {
                            row("Destination", systemImage: destination.symbol, detail: destination.summary) {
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
                        Form { EraseModeSection(destination: destination) }
                            .navigationTitle("After Importing")
                    } label: {
                        row("After Importing", systemImage: "sdcard", detail: eraseMode.title) { EmptyView() }
                    }
                    if PhotosOption.isAvailable {
                        NavigationLink {
                            Form { PhotosSection(destination: destination) }
                                .navigationTitle("Photos")
                        } label: {
                            row("Photos", systemImage: "photo.on.rectangle", detail: photosSummary) { EmptyView() }
                        }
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
                            row("Testing", systemImage: "testtube.2", detail: Sandbox.isTestMode ? "Test Mode is on" : "Test Mode is off") { EmptyView() }
                        }
                    }
                }
                #endif
                ResetSection { dismiss() }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func row(_ title: String, systemImage: String, detail: String, @ViewBuilder badge: () -> some View) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .foregroundStyle(Color.accentColor)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(textSize.isAccessibilitySize ? nil : 1)
            }
            Spacer(minLength: 8)
            badge()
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
