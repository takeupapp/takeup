// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BackgroundTasks
import Foundation

/// Keeps an import going after the user leaves the app, through iPadOS's continued processing
/// task, which shows its progress in a Live Activity. iPadOS only grants one in answer to a tap,
/// so it's asked for as Import, Upload or an erase is tapped. It ends once everything is done. If
/// iPadOS stops it early, nothing is lost: the import record picks up where it stopped the next
/// time the app is open.
final class BackgroundImport {
    static let shared = BackgroundImport()

    /// As `BGTaskSchedulerPermittedIdentifiers` in Info.plist names it.
    private static let identifier = "\(Bundle.main.bundleIdentifier ?? "Takeup").import"
    private var registered = false
    /// Asked for and not yet started by the system, which a second request would only be refused for.
    private var submitted = false
    private var running: BGContinuedProcessingTask?
    private var progress = BackgroundProgress()
    private weak var importer: Importer?

    /// Asks iPadOS to keep `importer` running in the background until its uploads are done.
    func begin(_ importer: Importer, title: String) {
        self.importer = importer
        guard running == nil, !submitted else { return }
        register()
        let request = BGContinuedProcessingTaskRequest(identifier: Self.identifier, title: title, subtitle: "Starting")
        request.strategy = .queue
        do {
            try BGTaskScheduler.shared.submit(request)
            submitted = true
        } catch {
            // Not fatal: the import runs while the app is open, and carries on next time if not.
            ActivityLog.note("import", "\(public: Device.system) won't keep the import running in the background: \(localized: error)")
        }
    }

    private func register() {
        guard !registered else { return }
        registered = true
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: .main) { task in
            guard let task = task as? BGContinuedProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            MainActor.assumeIsolated { self.run(task) }
        }
    }

    private func run(_ task: BGContinuedProcessingTask) {
        running = task
        submitted = false
        progress = BackgroundProgress()
        ActivityLog.note("import", "\(public: Device.system) is keeping the import running in the background")
        task.progress.totalUnitCount = 1000
        let started = ContinuousClock.now
        let watcher = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let importer else { break }
                // The upload may not have picked the work up yet when the task starts.
                if self.update(task, from: importer), started.duration(to: .now) > .seconds(10) { break }
                try? await Task.sleep(for: .seconds(1))
            }
            // Expired, which the handler below deals with.
            let finished = !Task.isCancelled
            // What's left waits for the user, who is told so, rather than running on in the background.
            let isStuck = self?.importer?.givenUp.isEmpty == false
            task.setTaskCompleted(success: finished && !isStuck)
            guard finished else { return }
            self?.running = nil
            ActivityLog.note("import", isStuck ? "Background import stopped, as what's left waits until it's tried again" : "Background import finished")
        }
        task.expirationHandler = { @Sendable [weak self] in
            watcher.cancel()
            Task { @MainActor in
                ActivityLog.note("import", "\(public: Device.system) stopped the background import; it carries on when Takeup is next open")
                self?.running = nil
            }
        }
    }

    /// Reports progress; true once there's nothing left to do.
    private func update(_ task: BGContinuedProcessingTask, from importer: Importer) -> Bool {
        guard importer.hasWorkLeft else { return true }
        let subtitle: String
        switch (importer.step, importer.activity) {
        case (.copying, _):
            subtitle = "Copying to this \(Device.name)"
            progress.moved(importer.copyProgress * importer.copyShare, erasesNext: importer.mayErase)
        case (_, .uploading):
            subtitle = importer.uploadingTo?.sending ?? "Uploading"
            noteUploaded(by: importer)
        case (_, .stopped(let problem)):
            subtitle = problem.message
            noteUploaded(by: importer)
        case (_, .idle) where !importer.pendingJobs.isEmpty:
            subtitle = importer.nextDestination.sending
            noteUploaded(by: importer)
        case (_, .idle) where importer.isRemovingTestFiles:
            subtitle = "Removing test files"
        case (_, .erasing), (.cleaning, _):
            subtitle = "Checking and erasing the card"
            progress.erased(Double(importer.filesChecked) / Double(max(importer.filesToCheck, 1)))
        case (_, .idle):
            subtitle = "Checking and erasing the card"
        }
        task.updateTitle(task.title, subtitle: "\(subtitle) · \(Int(progress.fraction * 100))%")
        task.progress.completedUnitCount = Int64(progress.fraction * 1000)
        return false
    }

    /// Copying and uploading share the bar by how much each has to move, so a card copied ahead
    /// starts with the upload rather than halfway.
    private func noteUploaded(by importer: Importer) {
        // Only a card is left to erase.
        guard !importer.pendingJobs.isEmpty else { return }
        progress.moved(importer.copyShare + importer.uploadProgress * (1 - importer.copyShare), erasesNext: importer.mayErase)
    }
}

/// How far a background task is, as iPadOS may end one whose progress stands still. Never goes
/// backwards: a retried file starts its bytes over.
struct BackgroundProgress {
    private(set) var fraction = 0.0
    /// How far it was when the card's turn came, from which erasing takes it to the end.
    private var beforeErasing: Double?

    /// `done` of the copying and uploading, which leave room for erasing the card after them.
    mutating func moved(_ done: Double, erasesNext: Bool) {
        beforeErasing = nil
        fraction = max(fraction, done * (erasesNext ? 0.9 : 1))
    }

    /// `done` of erasing the card.
    mutating func erased(_ done: Double) {
        let start = beforeErasing ?? fraction
        beforeErasing = start
        fraction = max(fraction, start + done * (1 - start))
    }
}

extension Importer {
    /// Whether a card is to be erased, or the user may yet choose to.
    var mayErase: Bool {
        switch step {
        case .copying, .choosing: eraseMode != .never || waitsToErase
        case .cleaning: true
        case .idle, .failed: waitsToErase
        }
    }
}
