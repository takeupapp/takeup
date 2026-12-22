// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// What Takeup does and the promise it keeps.
struct WelcomeStep: View {
    let flow: OnboardingFlow
    let close: () -> Void

    /// For sample shots; nil where there's no window to show them in.
    @Environment(AppHost.self) private var host: AppHost?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Image(systemName: "film.stack")
                    .font(.system(size: 40, weight: .regular))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Welcome to Takeup")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Pick your keepers from a camera card, and Takeup files them for you.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let shared, let nas = shared.nas {
                    offer(nas, from: shared)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        point("hand.thumbsdown", "Sort before you copy", "Rejects are kept \(RejectedBin.keepDays) days, in case you change your mind.")
                        point("folder", "Filed for you", "By date, on a NAS, a drive, cloud storage or Photos.")
                        point("checkmark.shield", "Every copy checked", "A card is erased only when you ask.")
                        point("bolt", "Less waiting", "The card copies ahead while you sort.")
                    }
                }
                Text(ErrorReporting.welcomeNote)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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
            actions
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

    #if os(iOS)
    private var actions: some View {
        VStack(spacing: 4) {
            PageActions(title: shared == nil ? "Get Started" : "Use This NAS", action: start) {
                if shared != nil {
                    Button("Set Up Something Else") { flow.setUpByHand() }
                }
                if let host, host.canTrySampleShots {
                    Button("Try with Sample Shots") { Task { await host.trySampleShots() } }
                }
            }
            if let problem = host?.problem {
                Text(problem)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
    }
    #else
    private var actions: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                // Here rather than in the toolbar, which a sheet draws as a white strip below.
                Button("Later", action: close)
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if shared == nil, let host, host.canTrySampleShots {
                    Button("Try with Sample Shots") { Task { await host.trySampleShots() } }
                        .buttonStyle(.bordered)
                }
                if shared != nil {
                    Button("Set Up Something Else") { flow.setUpByHand() }
                        .buttonStyle(.bordered)
                }
                Button(action: start) {
                    Text(shared == nil ? "Get Started" : "Use This NAS").foregroundStyle(Color.onAccent)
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
                if let problem = host.problem {
                    Text(problem)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
        }
        .controlSize(.large)
    }
    #endif

    private func start() {
        if let shared { flow.use(shared) } else { flow.setUpByHand() }
    }

    /// The NAS another device uses, which saves entering it again.
    private var shared: SharedNAS? { flow.sync?.shared.flatMap { $0.nas?.isConfigured == true ? $0 : nil } }

    private func offerTitle(_ shared: SharedNAS) -> String {
        shared.changedOn == Device.name ? "Use the NAS you set up before?" : "Use the NAS from \(shared.source)?"
    }

    private func offer(_ nas: Destination, from shared: SharedNAS) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(offerTitle(shared))
                .font(.sheetTitle)
                .accessibilityAddTraits(.isHeader)
            point("externaldrive.connected.to.line.below", nas.summary, nas.layout.summary(example: nil))
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.surface, in: .rect(cornerRadius: Radius.tile))
            Text("If \(Device.system) asks to find devices on your network, allow it so Takeup can reach the NAS.")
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
