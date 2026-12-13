// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if TEST_MODE
import SwiftUI

/// Test Mode, in Debug and Internal builds only. Test Mode switches the log, history and sandbox, which
/// are fixed at launch, so turning it on or off offers to quit.
struct TestingSettings: View {
    let destinations: Destinations
    let importer: Importer

    @AppStorage(Sandbox.testModeKey) private var testMode = false
    @AppStorage(TestCleaner.keepsKey) private var keepsFiles = false
    @State private var usesShare: Bool
    @State private var testShare: String
    @State private var askingToQuit = false
    @State private var refusal: String?

    init(destinations: Destinations, importer: Importer) {
        self.destinations = destinations
        self.importer = importer
        let smb = destinations.current.smb
        _usesShare = State(initialValue: smb.usesTestShare)
        _testShare = State(initialValue: smb.testShare)
    }

    private var destination: Destination { destinations.current }

    var body: some View {
        BrandForm {
            Section {
                Toggle("Test Mode", isOn: $testMode)
                    .disabled(!testMode && !destination.isConfigured)
                    .onChange(of: testMode) { askingToQuit = true }
            } footer: {
                Text(destination.isConfigured
                     ? "Imports go to a test folder at your destination and are removed once checked. Only \(Sandbox.cardPrefix)… cards open, with a separate log and history."
                     : "Set up a destination first.")
            }
            if destination.isConfigured {
                place
                afterward
            }
            if Sandbox.isTestMode {
                TestCardsSection()
                TestFaultsSection(destination: destination)
                TestPhotosSection()
                TestExamplesSection(destination: destination, importer: importer)
            }
        }
        .alert(testMode ? "Test Mode starts when Takeup next opens" : "Test Mode ends when Takeup next opens", isPresented: $askingToQuit) {
            // Internal builds never reach App Review, which doesn't allow an app to quit itself.
            Button("Quit Now") { exit(0) }
            Button("Later", role: .cancel) {}
        } message: {
            Text(quitMessage)
        }
        .task(id: testShare) {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            apply()
        }
        .onDisappear { apply() }
    }

    private var place: some View {
        Section {
            if destination.kind == .smb {
                Picker("Test files go to", selection: $usesShare) {
                    Text("A folder on the NAS").tag(false)
                    Text("A test share").tag(true)
                }
                .onChange(of: usesShare) { apply() }
                if usesShare { SettingsField("Test share", text: $testShare, prompt: "Required") }
            }
            if destination.kind == .folder || !usesShare {
                Toggle("Hide the folder", isOn: Binding(get: { !destination.testsVisibly }, set: { hides in apply { $0.testsVisibly = !hides } }))
            }
            if let refusal {
                ProblemText(refusal)
            }
        } header: {
            Text("Where Test Files Go")
        } footer: {
            Text("Test files go to \(destination.testPlace).\(!destination.isTestFolderVisible ? " Some photo apps, such as Immich, skip hidden folders." : "")")
        }
        .disabled(destinations.isChangeBlocked)
    }

    private var afterward: some View {
        Section {
            Toggle("Keep test files so I can look", isOn: $keepsFiles)
                .onChange(of: keepsFiles) { importer.nudge() }
            if let cleaner = importer.testCleaner {
                if case .removing = cleaner.state {
                    ProgressView("Removing test files", value: cleaner.progress)
                } else {
                    ForEach(cleaner.batches) { batch in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(batch.title)
                            ForEach(batch.problems, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
                            TestFilesButtons(batch: batch, importer: importer, cleaner: cleaner)
                        }
                    }
                }
            }
        } header: {
            Text("After a Test Import")
        } footer: {
            Text("Takeup only removes files it added that haven't changed.")
        }
    }

    private var quitMessage: String {
        var parts: [String] = []
        let left = importer.testCleaner?.batches.reduce(0) { $0 + $1.files } ?? 0
        if !testMode, left > 0 {
            parts.append("\(left) test \(left == 1 ? "file is" : "files are") still at the destination. Takeup can only remove \(left == 1 ? "it" : "them") in Test Mode, so do that first.")
        }
        #if os(iOS)
        parts.append("Open Takeup again from the Home Screen after it quits.")
        #endif
        return parts.joined(separator: " ")
    }

    private func apply(_ change: (inout Destination) -> Void = { _ in }) {
        guard destination.isConfigured else { return }
        var destination = destination
        if destination.kind == .smb {
            destination.smb.testShare = testShare
            destination.smb.prefersTestFolder = !usesShare
            refusal = nil
            if usesShare, !destination.smb.hasTestShare {
                refusal = testShare.trimmingCharacters(in: .whitespaces).isEmpty ? "Enter the test share's name." : "That's the share your photos are on. Choose another."
                return
            }
        }
        change(&destination)
        do {
            try destinations.apply(destination)
            refusal = nil
        } catch {
            refusal = error.localizedDescription
        }
    }
}
#endif
