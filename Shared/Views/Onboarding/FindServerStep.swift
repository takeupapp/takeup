// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The NASes advertising themselves nearby, or an address typed in for one that doesn't.
struct FindServerStep: View {
    @Bindable var flow: OnboardingFlow
    /// Looking has gone on long enough that a NAS that answers would have.
    @State private var hasLookedAWhile = false
    /// Wide enough for the symbol at any text size.
    @ScaledMetric private var symbolWidth: CGFloat = 24

    var body: some View {
        OnboardingPage(
            title: "Find your NAS",
            message: "Choose your NAS, or type its address if it isn't listed. Windows computers and some NASes don't announce themselves.",
            canContinue: !flow.address.isEmpty,
            onContinue: {
                flow.nameAfterServer()
                flow.next(after: .server)
            }
        ) {
            Section {
                switch flow.browser.state {
                case .localNetworkDenied:
                    Text("Takeup isn't allowed to look on your local network. Turn on Local Network for Takeup in \(Device.settingsApp) → Privacy & Security → Local Network, or type the address below.")
                        .foregroundStyle(.secondary)
                case .failed(let reason):
                    Text("Couldn't look for NASes: \(reason)").foregroundStyle(.secondary)
                default:
                    if flow.browser.servers.isEmpty {
                        HStack {
                            ProgressView().controlSize(.small).accessibilityHidden(true)
                            Text(hasLookedAWhile ? "Still looking. If your NAS doesn't appear, type its address below." : "Looking…")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                ForEach(flow.browser.servers) { server in
                    Button {
                        flow.choose(server)
                    } label: {
                        HStack {
                            Image(systemName: "externaldrive.connected.to.line.below")
                                .foregroundStyle(.secondary)
                                .frame(width: symbolWidth)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading) {
                                Text(server.name).foregroundStyle(Color.primary)
                                Text(server.host ?? "Finding its address…").font(.detail).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let host = server.host, host == flow.address {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(server.host != nil && server.host == flow.address ? .isSelected : [])
                    .disabled(server.host == nil)
                }
            } header: {
                Text("On this network")
            }
            Section {
                SettingsField("Address", text: $flow.draft.smb.homeAddress, prompt: "DiskStation.local or 192.168.1.20")
            } header: {
                Text("Or type its address")
            }
        }
        .onAppear { flow.browser.start() }
        .task {
            guard (try? await Task.sleep(for: .seconds(8))) != nil else { return }
            hasLookedAWhile = true
        }
    }
}
