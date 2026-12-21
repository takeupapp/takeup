// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BackgroundTasks
import Foundation

/// Keeps an import going after the user leaves the app, through iPadOS's continued processing
/// task, which shows its progress in a Live Activity. iPadOS only grants one to an app the user is
/// using, so it's asked for as Import, Upload or an erase is tapped, and again whenever the user
/// comes back to the app with work left. It ends once everything is done. If iPadOS stops it early,
/// nothing is lost: the import record picks up where it stopped the next time the app is open.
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

    /// Asks again as the user comes back to the app with work left, as iPadOS may have stopped the
    /// last task, and until it's asked for again the app is suspended whenever it's left.
    func resume(_ importer: Importer) {
        guard importer.hasWorkLeft else { return }
        let title = switch importer.step {
        case .copying, .cleaning: "Importing \(importer.cardName)"
        case .choosing, .idle, .failed: importer.nextDestination.sending
        }
        begin(importer, title: title)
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
            let isStuck = self?.importer.map { !$0.givenUp.isEmpty || $0.eraseTrouble?.trouble.hasGivenUp == true } ?? false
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
        case (_, .uploading), (_, .stopped):
            subtitle = importer.headline
            noteUploaded(by: importer)
        case (_, .idle) where !importer.pendingJobs.isEmpty:
            subtitle = importer.nextDestination.sending
            noteUploaded(by: importer)
        case (_, .idle) where importer.isRemovingTestFiles:
            subtitle = "Removing test files"
        case (_, .erasing), (.cleaning, _):
            subtitle = importer.step == .cleaning ? "Erasing \(importer.cardName)" : importer.headline
            progress.erased(Double(importer.filesChecked) / Double(max(importer.filesToCheck, 1)), sendingLeft: !importer.pendingJobs.isEmpty)
        case (_, .idle):
            subtitle = "Erasing the card"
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

/// How far a background task is, as iPadOS ends one whose progress stands still. Never goes
/// backwards: a retried file starts its bytes over.
struct BackgroundProgress {
    private(set) var fraction = 0.0
    /// Of the copying and uploading.
    private var sent = 0.0
    /// Of erasing a card while there's still some to upload, which has a small share of the bar.
    private var erasedEarly = 0.0
    /// How far it was when the card's turn came with nothing left to upload, from which erasing
    /// takes it to the end.
    private var beforeErasing: Double?
    private static let eraseShare = 0.1

    /// `done` of the copying and uploading, which leave room for erasing the card after them.
    mutating func moved(_ done: Double, erasesNext: Bool) {
        beforeErasing = nil
        sent = done
        let share = erasesNext || erasedEarly > 0 ? Self.eraseShare : 0
        advance(to: done * (1 - share) + erasedEarly * share)
    }

    /// `done` of erasing the card, which comes before the upload when the card was copied to this
    /// device and is erased once copied.
    mutating func erased(_ done: Double, sendingLeft: Bool) {
        if sendingLeft {
            beforeErasing = nil
            erasedEarly = max(erasedEarly, done)
            advance(to: sent * (1 - Self.eraseShare) + erasedEarly * Self.eraseShare)
        } else {
            let start = beforeErasing ?? fraction
            beforeErasing = start
            advance(to: start + done * (1 - start))
        }
    }

    private mutating func advance(to done: Double) {
        fraction = max(fraction, min(done, 1))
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
