// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The menu bar icon's window: upload progress while the main window is closed, or that Takeup is
/// waiting for a card.
struct UploadsMenu: View {
    let importer: Importer
    /// See `CardWaiting`.
    let waitsForCards: Bool
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @AppStorage(ImportsPanel.isShownKey) private var showsImports = false

    var body: some View {
        if waitsForCards, !importer.showsInMenuBar {
            waiting
        } else {
            uploads
        }
    }

    private var waiting: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Waiting for a card").font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("Insert a camera card, and Takeup opens it.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Button("Open Takeup") { showWindow() }
                Spacer()
                Button("Settings…") {
                    NSApp.activate()
                    openSettings()
                }
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 280)
    }

    private func showWindow() {
        NSApp.setActivationPolicy(.regular)
        openWindow(id: MainWindow.id)
        NSApp.activate()
    }

    private var uploads: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(headline).font(.headline)
                .accessibilityAddTraits(.isHeader)
            if !importer.pendingJobs.isEmpty, importer.step == .idle {
                ProgressView(value: importer.uploadProgress)
                    .accessibilityLabel(headline)
            }
            #if TEST_MODE
            if let cleaner = importer.testCleaner, cleaner.isRemoving, importer.pendingJobs.isEmpty {
                ProgressView(value: cleaner.progress)
                    .accessibilityLabel(headline)
            }
            #endif
            ForEach(importer.pendingJobs.reversed()) { job in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(job.cardName)
                        Spacer()
                        Text("\(min(99, importer.uploadProgress(of: job).wholePercent))%")
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    if let trouble = importer.troubleNote(for: job) {
                        Text(trouble.hasGivenUp ? "Stopped. Try again from Imports." : trouble.title)
                            .foregroundStyle(trouble.hasGivenUp ? Color.marigold : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let state = importer.cardState(of: job) {
                        CardStateView(state: state)
                    }
                }
                .font(.callout)
            }
            if let erase = importer.eraseTrouble, let trouble = importer.troubleNote(for: erase.job) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(erase.job.cardName)
                    Text(trouble.hasGivenUp ? "Not erased. Try again from Imports." : trouble.title)
                        .foregroundStyle(trouble.hasGivenUp ? Color.marigold : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let state = importer.cardState(of: erase.job) {
                        CardStateView(state: state)
                    }
                }
                .font(.callout)
            }
            if importer.pendingJobs.isEmpty, let receipt = importer.uploadReceipt {
                Text(receipt.detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Button("Show Imports") {
                    showsImports = true
                    showWindow()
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

/// The menu bar icon. It hands over `openWindow`, which `MainWindow` needs to open the window
/// from outside it.
struct MenuBarLabel: View {
    let importer: Importer
    let mainWindow: MainWindow
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let uploads = importer.showsInMenuBar
        Label("Takeup Uploads", systemImage: uploads ? importer.menuBarSymbol : "sdcard")
            .accessibilityLabel("Takeup, \(uploads ? importer.headline : "waiting for a card")")
            .onAppear { mainWindow.use(openWindow) }
            .onDisappear { mainWindow.use(nil) }
    }
}

extension Importer {
    /// Whether there's anything for the menu bar icon to show.
    var showsInMenuBar: Bool { step == .copying || !pendingJobs.isEmpty || waitsToErase || hasTestFilesToRemove }

    var menuBarSymbol: String {
        if case .stopped(let problem) = activity, problem.needsUser { return "exclamationmark.triangle" }
        return "arrow.up.circle"
    }
}
