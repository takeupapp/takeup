import SwiftUI

/// How the NAS is reached at home and away, and which address a connection would use now. Edits
/// apply once typing pauses, as they don't change where imports land.
struct NetworkSettings: View {
    let destinations: Destinations
    private let isReachable: (String) async -> Bool

    @State private var settings: NASSettings
    @State private var network: WiFi.Network = .unknown
    /// The address that answered when last checked, nil if none did; unset until checked.
    @State private var answering: String??
    @State private var problem: String?
    @State private var refusal: String?

    init(destinations: Destinations, isReachable: @escaping (String) async -> Bool = { await NAS.isReachable($0) }) {
        self.destinations = destinations
        self.isReachable = isReachable
        _settings = State(initialValue: destinations.current.smb)
    }

    var body: some View {
        Group {
            if destinations.current.kind == .folder {
                Form {
                    Section {
                        Text("Imports go to \(destinations.current.summary), which needs no network settings.")
                            .foregroundStyle(.secondary)
                    }
                }
                .formStyle(.grouped)
            } else {
                nasSettings
            }
        }
        // Not on the form, which would miss changes made while a folder is in use.
        .onChange(of: destinations.current) { old, new in
            if settings.awayAddress == old.smb.awayAddress { settings.awayAddress = new.smb.awayAddress }
            if settings.homeNetwork == old.smb.homeNetwork { settings.homeNetwork = new.smb.homeNetwork }
        }
    }

    private var nasSettings: some View {
        Form {
            if let blockedReason = destinations.blockedReason {
                Section {
                    Label(blockedReason, systemImage: "lock").foregroundStyle(.secondary)
                }
            }
            Section {
                LabeledContent("Home address") {
                    Text(server.isEmpty ? "Not set" : server)
                        .foregroundStyle(.secondary)
                }
                SettingsField("Away address", text: $settings.awayAddress, prompt: "Optional")
            } footer: {
                Text("The home address is the server set in Destination. To upload away from home, add the address the NAS has there, such as a Tailscale or VPN address.")
            }
            .disabled(destinations.isChangeBlocked || !destinations.current.isConfigured)
            Section {
                HomeWiFiField(settings: $settings, problem: $problem)
            } footer: {
                Text(HomeWiFiField.explanation)
            }
            .disabled(destinations.isChangeBlocked || !destinations.current.isConfigured)
            Section {
                LabeledContent("Now using") {
                    Text(nowUsing)
                        .textSelection(.enabled)
                        .multilineTextAlignment(.trailing)
                }
                if let refusal {
                    Text(refusal).font(.callout).foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .task(id: [settings.trimmed.homeNetwork, server, settings.trimmed.awayAddress]) {
            await checkNowUsing()
        }
        .task(id: settings) {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            apply()
        }
        .onDisappear { apply() }
    }

    private var server: String { destinations.current.smb.homeAddress }

    private func apply() {
        guard destinations.current.isConfigured, destinations.current.kind == .smb else { return }
        do {
            try destinations.applyNetwork(of: settings)
            refusal = nil
        } catch {
            refusal = error.localizedDescription
        }
    }

    /// The full address a connection would use now, and why.
    private var nowUsing: String {
        let settings = destinations.current.smb.trimmed
        if settings.homeAddress.isEmpty, settings.awayAddress.isEmpty { return "Not set up" }
        guard let answering else { return "Checking…" }
        guard let address = answering else {
            if settings.awayAddress.isEmpty { return "The home address doesn't answer" }
            return settings.homeAddress.isEmpty ? "The away address doesn't answer" : "Neither address answers"
        }
        let reason = switch network {
        case .named(let name) where !settings.homeNetwork.isEmpty: name == settings.homeNetwork ? " (on \(name))" : " (not on \(settings.homeNetwork))"
        case .none where !settings.homeNetwork.isEmpty: " (not on Wi-Fi)"
        default: ""
        }
        return settings.url(address: address, testMode: Sandbox.isTestMode) + reason
    }

    /// Finds which address a connection would use, as it would: in order, the first that answers.
    private func checkNowUsing() async {
        let current = await WiFi.current()
        guard !Task.isCancelled else { return }
        network = current
        answering = .none
        var entered = settings.trimmed
        entered.homeAddress = server
        var found: String?
        for address in entered.addresses(on: network) where await isReachable(address) {
            found = address
            break
        }
        // Waiting on an address doesn't end early, and a newer check may have its answer by now.
        guard !Task.isCancelled else { return }
        answering = .some(found)
    }
}

/// The home Wi-Fi, which says which address to try first.
struct HomeWiFiField: View {
    @Binding var settings: NASSettings
    /// Why the current Wi-Fi couldn't be used, after Use Current.
    @Binding var problem: String?

    static var explanation: String {
        "On the home Wi-Fi, Takeup tries the home address first; anywhere else, the away address. \(Device.system) only tells apps the Wi-Fi's name if you allow them your location, which Takeup uses for nothing else."
    }

    var body: some View {
        LabeledContent("Home Wi-Fi") {
            HStack {
                TextField("Home Wi-Fi", text: $settings.homeNetwork, prompt: Text("Not set"))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                Button("Use Current") { Task { await useCurrentNetwork() } }
                    #if os(iOS)
                    // Otherwise a tap anywhere on the row presses it.
                    .buttonStyle(.borderless)
                    #endif
            }
        }
        if let problem {
            Text(problem).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func useCurrentNetwork() async {
        await LocationAccess.shared.request()
        switch await WiFi.current() {
        case .named(let name):
            settings.homeNetwork = name
            problem = nil
        case .none:
            problem = "This \(Device.name) isn't on Wi-Fi."
        case .unknown where LocationAccess.shared.isGranted:
            problem = "Takeup can't see the Wi-Fi's name. Check that this \(Device.name) is on Wi-Fi."
        case .unknown:
            #if os(macOS)
            let access = "location access"
            #else
            let access = "precise location access"
            #endif
            problem = "Takeup can't see the Wi-Fi's name without \(access). Turn it on for Takeup in \(Device.settingsApp) → Privacy & Security → Location Services."
        }
    }
}
