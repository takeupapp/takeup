// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if TEST_MODE
import SwiftUI

/// Example imports, and starting over, in Settings' Testing.
struct TestExamplesSection: View {
    let destination: Destination
    let importer: Importer

    @State private var isBusy = false
    @State private var problem: String?
    @State private var asksToReset = false

    private var areThere: Bool { TestExamples.areThere(in: importer) }

    var body: some View {
        Section {
            HStack(spacing: 16) {
                Button(areThere ? "Make Them Again" : "Add Example Imports") {
                    run { try await TestExamples.add(to: importer, for: destination) }
                }
                if areThere {
                    Button("Remove Them") { run { if !(await TestExamples.remove(from: importer)) { throw TestExamples.InUse() } } }
                }
                if isBusy { ProgressView().controlSize(.small) }
            }
            .testRowButtons()
            .disabled(isBusy)
            if let problem {
                Text(problem).font(.callout).foregroundStyle(.red)
            }
        } header: {
            Text("Example Imports")
        } footer: {
            Text("Adds six to Imports: one finished, one with files that couldn't be read, one partly erased, one half sent to a drive that isn't there, one whose rejects are about to be deleted, and one that failed. Nothing is sent anywhere.")
        }
        Section {
            Button("Reset Testing…", role: .destructive) { asksToReset = true }
                .disabled(isBusy || importer.isBusy)
                .confirmationDialog("Reset testing?", isPresented: $asksToReset, titleVisibility: .visible) {
                    Button("Reset", role: .destructive) { run(reset) }
                } message: {
                    Text("Makes everything work again, deletes the test cards and example imports made here, and removes test files from the destination. The history of your own test imports stays.")
                }
        }
    }

    private func reset() async throws {
        TestFaults.shared.clear()
        let areGone = await TestExamples.remove(from: importer)
        await TestCards.shared.deleteAll()
        importer.testCleaner?.removeAll()
        importer.retryAll()
        if !areGone { throw TestExamples.InUse() }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        isBusy = true
        problem = nil
        Task {
            do { try await work() } catch { problem = error.localizedDescription }
            isBusy = false
        }
    }
}
#endif
