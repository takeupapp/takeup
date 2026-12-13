// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// First-run setup, shown while no destination is set up: a sheet on both platforms.
struct OnboardingView: View {
    @State private var flow: OnboardingFlow
    /// Called when setup finishes, or is put off with Later.
    let close: () -> Void

    init(destinations: Destinations, sync: NASSync, close: @escaping () -> Void) {
        _flow = State(initialValue: OnboardingFlow(destinations: destinations, sync: sync))
        self.close = close
    }

    var body: some View {
        NavigationStack(path: $flow.path) {
            WelcomeStep(flow: flow, close: close)
                .roomyWithLargeText()
                .navigationDestination(for: OnboardingFlow.Step.self) { step in
                    switch step {
                    case .welcome: WelcomeStep(flow: flow, close: close)
                    case .kind: KindStep(flow: flow)
                    case .server: FindServerStep(flow: flow)
                    case .signIn: SignInStep(flow: flow)
                    case .share: ShareStep(flow: flow)
                    case .folder: FolderStep(flow: flow)
                    case .chooseFolder: ChooseFolderStep(flow: flow)
                    case .check: CheckStep(flow: flow, close: close)
                    }
                }
                #if os(iOS)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Later", action: close)
                    }
                }
                #endif
        }
        .onDisappear { flow.browser.stop() }
    }
}

/// One step of setup: a title and what it's for, the step's own controls, and a button to go on.
struct OnboardingPage<Content: View>: View {
    let title: String
    let message: String
    var action = "Continue"
    var canContinue = true
    var isWorking = false
    let onContinue: () -> Void
    @ViewBuilder let content: Content

    @AccessibilityFocusState private var isHeadingFocused: Bool

    var body: some View {
        BrandForm {
            #if os(iOS)
            Section {
                heading
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 8, trailing: 16))
            }
            #endif
            content
        }
        #if os(macOS)
        // Not a row, which would be boxed: the Mac's grouped forms ignore `listRowBackground`.
        .safeAreaInset(edge: .top, spacing: 0) {
            heading
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 30)
                .padding(.top, 20)
                .background(Color.paper)
        }
        #endif
        .safeAreaInset(edge: .bottom) {
            Button(action: onContinue) {
                HStack {
                    if isWorking { ProgressView().controlSize(.small) }
                    Text(action)
                }
                // Not `.secondary`, which is a faint white on the Mac's button.
                .foregroundStyle(canContinue && !isWorking ? Color.onAccent : Color.secondary)
                .frame(maxWidth: 360)
                .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(!canContinue || isWorking)
            .padding()
            .frame(maxWidth: .infinity)
            #if os(iOS)
            .background(Color.paper)
            #else
            .background(.bar)
            #endif
        }
        #if os(iOS)
        .contentMargins(.top, 0, for: .scrollContent)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($isHeadingFocused)
                .task {
                    // Once the page has slid in, or VoiceOver goes to the Back button.
                    guard (try? await Task.sleep(for: .milliseconds(600))) != nil else { return }
                    isHeadingFocused = true
                }
            Text(message)
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
