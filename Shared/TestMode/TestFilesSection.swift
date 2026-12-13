// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if TEST_MODE
import SwiftUI

/// Test Mode's files at the destination, their removal as it happens, and what was removed.
struct TestFilesSection: View {
    let importer: Importer
    let cleaner: TestCleaner

    @AppStorage(TestCleaner.keepsKey) private var keepsFiles = false

    var body: some View {
        if isShown {
            Section("Test Files") {
                Group {
                    switch cleaner.state {
                    case .removing(let destination):
                        JobRow(title: "Removing test files", detail: "\(cleaner.filesDone) of \(cleaner.filesToDo) removed from \(destination.phrase)", progress: cleaner.progress)
                    case .waiting(let destination):
                        VStack(alignment: .leading, spacing: 8) {
                            row("clock", .secondary, "Waiting to remove test files", ["They're removed once \(destination.phrase) is back."])
                            ForgetTestFilesButton(key: destination.key(testMode: true), cleaner: cleaner)
                        }
                    case .idle:
                        ForEach(cleaner.batches) { batch in
                            VStack(alignment: .leading, spacing: 8) {
                                row("testtube.2", .secondary, batch.title, batch.problems.isEmpty ? [keepsFiles ? "Kept until you remove them" : "Removed once the import is finished"] : batch.problems)
                                if keepsFiles || !batch.problems.isEmpty { TestFilesButtons(batch: batch, importer: importer, cleaner: cleaner) }
                            }
                        }
                    }
                    ForEach(cleaner.reports) { report in
                        row(report.notes.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", report.notes.isEmpty ? .fern : .marigold,
                            report.files == 0 ? "No test files removed" : "Test files removed", [report.summary] + report.notes)
                    }
                }
                .tile()
                .panelRow()
            }
        }
    }

    private var isShown: Bool { cleaner.state != .idle || !cleaner.batches.isEmpty || !cleaner.reports.isEmpty }

    private func row(_ symbol: String, _ tint: Color, _ title: String, _ details: [String]) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(.primary)
                ForEach(details, id: \.self) { detail in
                    Text(detail).font(.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        } icon: {
            Image(systemName: symbol).foregroundStyle(tint).accessibilityHidden(true)
        }
    }
}

private struct ForgetTestFilesButton: View {
    let key: String
    let cleaner: TestCleaner
    @State private var confirms = false

    var body: some View {
        Button("Leave Them There…") { confirms = true }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .confirmationDialog("Leave the test files where they are?", isPresented: $confirms, titleVisibility: .visible) {
                Button("Leave Them There") { cleaner.forget(key) }
            } message: {
                Text("Takeup forgets about them and won't remove them later.")
            }
    }
}

struct TestFilesButtons: View {
    let batch: TestCleaner.Batch
    let importer: Importer
    let cleaner: TestCleaner

    var body: some View {
        HStack {
            Button("Remove Now") {
                cleaner.removeAll()
                importer.nudge()
            }
            .disabled(importer.holdsDestination || cleaner.isRemoving)
            #if os(macOS)
            Button("Show in Finder") {
                let store = NAS.target(for: batch.destination).store
                Task {
                    guard await store.checkConnected(), let url = store.fileURL(of: batch.destination.importFolder), NSWorkspace.shared.open(url) else { return NSSound.beep() }
                }
            }
            #endif
            if !batch.problems.isEmpty { ForgetTestFilesButton(key: batch.id, cleaner: cleaner) }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
}

extension TestCleaner.Batch {
    /// e.g. "24 test files (1.2 GB) on the NAS"
    var title: String { "\(files) test \(files == 1 ? "file" : "files") (\(bytes.formatted(.byteCount(style: .file)))) \(destination.located)" }
}
#endif
