import SwiftUI

/// The menu bar icon's window: upload progress while the main window is closed.
struct UploadsMenu: View {
    let importer: Importer
    @Environment(\.openWindow) private var openWindow
    @AppStorage(ImportsPanel.isShownKey) private var showsImports = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(headline).font(.headline)
                .accessibilityAddTraits(.isHeader)
            if !importer.pendingJobs.isEmpty {
                ProgressView(value: importer.uploadProgress)
                    .accessibilityLabel(headline)
            }
            #if TEST_MODE
            if let cleaner = importer.testCleaner, cleaner.isRemoving, importer.pendingJobs.isEmpty {
                ProgressView(value: cleaner.progress)
                    .accessibilityLabel(headline)
            }
            #endif
            if case .stopped(let problem) = importer.activity {
                Text(problem.message).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(importer.pendingJobs) { job in
                HStack {
                    Text(job.cardName)
                    Spacer()
                    Text("\(Int(importer.uploadProgress(of: job) * 100))%").monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.callout)
                .accessibilityElement(children: .combine)
            }
            Divider()
            HStack {
                Button("Show Imports") {
                    showsImports = true
                    openWindow(id: "main")
                    NSApp.activate()
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 280)
    }

    private var headline: String { importer.headline }
}

extension Importer {
    /// What's going on, in a few words.
    var headline: String {
        switch activity {
        case .uploading: uploadingTo?.sending ?? "Uploading"
        case .erasing(let id): "Erasing \(jobs.first { $0.id == id }?.cardName ?? "a card")"
        case .stopped(let problem): problem.title
        case .idle where step == .copying: "Copying a card"
        case .idle where !pendingJobs.isEmpty: nextDestination.sending
        case .idle where isRemovingTestFiles: "Removing test files"
        case .idle where hasTestFilesToRemove: "Test files still to be removed"
        case .idle: "Uploads finished"
        }
    }

    /// Whether there's anything for the menu bar icon to show.
    var showsInMenuBar: Bool { step == .copying || !pendingJobs.isEmpty || waitsToErase || hasTestFilesToRemove }

    var menuBarSymbol: String {
        if case .stopped(let problem) = activity, problem.needsUser { return "exclamationmark.icloud" }
        return "arrow.up.circle"
    }
}
