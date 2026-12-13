// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Asks before this device uses a NAS set up or changed on another, showing what would change.
struct SharedNASSheet: View {
    @Bindable var review: SharedNASReview
    @Environment(\.dismiss) private var dismiss
    @AccessibilityFocusState private var isHeadingFocused: Bool

    private var sync: NASSync { review.sync }

    var body: some View {
        NavigationStack {
            form
                .safeAreaInset(edge: .bottom) { buttons }
                .roomyWithLargeText()
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Not Now", action: putOff).disabled(review.check.isRunning)
                    }
                }
                #endif
        }
        #if os(macOS)
        .frame(width: 460, height: 480)
        #endif
        .interactiveDismissDisabled()
        .onAppear { SharedNASAsking.shared.isUp = true }
        .onDisappear { SharedNASAsking.shared.isUp = false }
        // Only once, as a second time would close what's under the sheet.
        .onChange(of: review.isOver) { _, over in
            guard over else { return }
            Announcer.say("Imports now go to \(sync.destinations.current.summary)", .important)
            dismiss()
        }
        .announces(review.refusal)
    }

    private var form: some View {
        BrandForm {
            #if os(iOS)
            Section {
                heading
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 8, trailing: 16))
            }
            #endif
            if review.needsPassword {
                Section {
                    PasswordField(password: $review.password, hasSaved: false)
                } footer: {
                    Text("Use the password \(review.nas?.smb.user ?? "") signs in to the NAS with.")
                }
            }
            // In place of the changes, so a short sheet has room for what went wrong.
            if review.check.hasRun {
                Section {
                    ConnectionChecklist(check: review.check)
                } footer: {
                    if !review.check.isRunning, !review.check.passed {
                        Text("Nothing has changed. Imports still go to \(sync.destinations.current.summary).")
                    }
                }
            } else {
                Section {
                    ForEach(review.changes) { change in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(change.title).font(.headline)
                            LabeledContent("Now", value: change.old.isEmpty ? "None" : change.old)
                            LabeledContent("New") {
                                Text(change.new.isEmpty ? "None" : change.new).foregroundStyle(.primary).bold()
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            if let refusal = review.refusal {
                ProblemText(refusal, announces: false)
            }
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
        #else
        .contentMargins(.top, 0, for: .scrollContent)
        #endif
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($isHeadingFocused)
                .task {
                    // Once the sheet is up, or VoiceOver goes to Not Now without hearing what's asked.
                    guard (try? await Task.sleep(for: .milliseconds(600))) != nil else { return }
                    isHeadingFocused = true
                }
            Text(message)
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var buttons: some View {
        VStack(spacing: 8) {
            Button {
                Task { await review.use() }
            } label: {
                HStack {
                    if review.check.isRunning { ProgressView().controlSize(.small) }
                    Text(review.check.isRunning ? "Checking…" : review.check.hasRun && !review.check.passed ? "Try Again" : action)
                }
                .foregroundStyle(review.canUse ? Color.onAccent : Color.secondary)
                .frame(maxWidth: 360)
                .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!review.canUse)
            Button {
                sync.keepOwn()
                dismiss()
            } label: {
                Text("Keep This \(Device.name) as It Is").frame(maxWidth: 360).padding(.vertical, 4)
            }
            .buttonStyle(.bordered)
            .disabled(review.check.isRunning)
            #if os(macOS)
            Button("Not Now", action: putOff)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .keyboardShortcut(.cancelAction)
                .disabled(review.check.isRunning)
            #endif
        }
        .controlSize(.large)
        .padding()
        .frame(maxWidth: .infinity)
        #if os(iOS)
        .background(Color.paper)
        #else
        .background(.bar)
        #endif
    }

    private func putOff() {
        sync.notNow(review.shared)
        dismiss()
    }

    private var main: SharedNASReview.Change.Kind? { review.changes.first?.kind }

    private var title: String {
        guard review.isUpdate else { return "Use the NAS from \(review.shared.source)?" }
        return switch main {
        case .folder: "Import to the new folder on this \(Device.name) too?"
        case .layout: "Use the new folder layout on this \(Device.name) too?"
        case .user: "Use the new user on this \(Device.name) too?"
        case .server, nil: "Use the new NAS on this \(Device.name) too?"
        }
    }

    private var message: String {
        guard sync.isOn else { return "This \(Device.name) has different NAS settings. Using these keeps it the same as your other devices from now on." }
        let keeping = "If you keep this \(Device.name) as it is, it stops following your other devices. You can change that in Settings."
        guard review.isUpdate else { return "This \(Device.name) has different NAS settings. \(keeping)" }
        let what = switch main {
        case .layout: "how imports are filed"
        case .user: "who signs in to the NAS"
        default: "where imports go"
        }
        return "You changed \(what) on \(review.shared.source). \(keeping)"
    }

    private var action: String {
        guard review.isUpdate else { return "Use This NAS" }
        return switch main {
        case .folder: "Use New Folder"
        case .layout: "Use New Layout"
        case .user: "Use New User"
        case .server, nil: "Use New NAS"
        }
    }
}

/// Whether a change from another device is being asked about, so that the Mac's main window and
/// its Settings, which can each bring the sheet up, don't both.
@Observable
final class SharedNASAsking {
    static let shared = SharedNASAsking()

    /// The sheet is up in some window.
    var isUp = false
}

extension View {
    /// Brings up changes to the NAS from other devices over the window, and looks for them while it's open.
    func sharedNASPrompt(_ model: AppModel, isBlocked: Bool = false) -> some View {
        modifier(SharedNASPrompt(model: model, isBlocked: isBlocked))
    }
}

private struct SharedNASPrompt: ViewModifier {
    let model: AppModel
    let isBlocked: Bool

    @Environment(\.scenePhase) private var scenePhase
    /// Kept while it's up, so a later change doesn't swap what's being read.
    @State private var review: SharedNASReview?

    private var asking: SharedNASAsking { .shared }
    private var prompt: SharedNAS? { isBlocked ? nil : model.sharedNASPrompt }

    func body(content: Content) -> some View {
        content
            .sheet(item: $review, onDismiss: bringUp) { SharedNASSheet(review: $0) }
            .onChange(of: prompt?.id, initial: true) { bringUp() }
            .onChange(of: asking.isUp) { _, isUp in if !isUp { bringUp() } }
            .onChange(of: scenePhase) { _, phase in if phase == .active { model.sync.refresh() } }
            .task { await model.sync.watch() }
    }

    private func bringUp() {
        guard review == nil, !asking.isUp, let prompt else { return }
        review = SharedNASReview(prompt, sync: model.sync)
    }
}
