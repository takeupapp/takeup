// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// What Takeup does and the promise it keeps.
struct WelcomeStep: View {
    let flow: OnboardingFlow
    let close: () -> Void

    #if os(macOS)
    private static let buttonWidth: CGFloat? = nil
    #else
    private static let buttonWidth: CGFloat? = 240
    #endif

    /// For sample shots; nil where there's no window to show them in.
    @Environment(AppHost.self) private var host: AppHost?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: "film.stack")
                    .font(.system(size: 40, weight: .regular))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Welcome to Takeup")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Pick the keepers from a camera card. Takeup copies them where you want them and checks every copy.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let shared, let nas = shared.nas {
                    offer(nas, from: shared)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        point("hand.thumbsdown", "Sort before you copy", "Reject the misses as you look. Rejects wait on this \(Device.name) for \(RejectedBin.keepDays) days in case you change your mind.")
                        point("folder", "Filed for you", "In folders by date on your NAS, a drive or your cloud storage, or straight into Photos.")
                        point("checkmark.shield", "Every copy checked", "Each copy is read back before it counts. A card is erased only if you ask, once its shots are safe.")
                        point("bolt", "Less waiting", "Takeup copies the card to this \(Device.name) while you sort, so importing doesn't wait on it.")
                    }
                }
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(.horizontal, 32)
            #if os(macOS)
            .padding(.vertical, 32)
            #else
            .padding(.vertical, 8)
            #endif
            .frame(maxWidth: .infinity)
        }
        .background(Color.paper)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                HStack(spacing: 12) {
                    #if os(macOS)
                    // Here rather than in the toolbar, which a sheet draws as a white strip below.
                    Button("Later", action: close)
                        .buttonStyle(.bordered)
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    #endif
                    if shared == nil, let host, host.canTrySampleShots {
                        Button {
                            Task { await host.trySampleShots() }
                        } label: {
                            Text("Try with Sample Shots").frame(maxWidth: Self.buttonWidth).padding(.vertical, 4)
                        }
                        .buttonStyle(.bordered)
                    }
                    if shared != nil {
                        Button {
                            flow.setUpByHand()
                        } label: {
                            Text("Set Up Something Else").frame(maxWidth: Self.buttonWidth).padding(.vertical, 4)
                        }
                        .buttonStyle(.bordered)
                    }
                    Button {
                        if let shared { flow.use(shared) } else { flow.setUpByHand() }
                    } label: {
                        Text(shared == nil ? "Set Up" : "Use This NAS").foregroundStyle(Color.onAccent).frame(maxWidth: Self.buttonWidth).padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
                if let host, host.canTrySampleShots {
                    // The row above is full.
                    if shared != nil {
                        Button("Try with Sample Shots") { Task { await host.trySampleShots() } }
                            .buttonStyle(.borderless)
                    }
                    if shared == nil || host.problem != nil {
                        Text(host.problem ?? "Sample shots need no NAS or card reader, and nothing leaves this \(Device.name).")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
            }
            .controlSize(.large)
            .disabled(host?.isSwitching == true)
            .padding()
            .frame(maxWidth: .infinity)
            .background(Color.paper)
        }
        // It may take iCloud Keychain a while to bring it to a new device.
        .task { await flow.sync?.watch(every: .seconds(2)) }
        .onChange(of: shared?.id) {
            if let shared { Announcer.say(offerTitle(shared)) }
        }
        .announces(host?.problem)
    }

    /// The NAS another device uses, which saves entering it again.
    private var shared: SharedNAS? { flow.sync?.shared.flatMap { $0.nas?.isConfigured == true ? $0 : nil } }

    private func offerTitle(_ shared: SharedNAS) -> String {
        shared.changedOn == Device.name ? "Use the NAS you set up before?" : "Use the NAS from \(shared.source)?"
    }

    private func offer(_ nas: Destination, from shared: SharedNAS) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(offerTitle(shared))
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            point("externaldrive.connected.to.line.below", nas.summary, nas.layout.summary(example: nil))
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.background, in: .rect(cornerRadius: 12))
            Text("You won't have to enter it again. \(Device.system) may ask to let Takeup find devices on your local network. Allow it, so Takeup can reach the NAS.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Wide enough for the symbol at any text size.
    @ScaledMetric(relativeTo: .title3) private var symbolWidth: CGFloat = 28

    private func point(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: symbolWidth)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }
    }
}
