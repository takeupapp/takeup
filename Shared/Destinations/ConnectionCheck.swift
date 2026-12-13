// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Observation

/// Tries a destination before it's used, one step at a time, as a checklist: for a NAS, reach the
/// server, sign in, open the import folder and write a test file there; for a folder, only what's
/// done in it. Stops at the first step that
/// fails, saying what to fix, so a wrong password, an unreachable server and a read-only folder
/// each fail a step of their own.
@Observable
final class ConnectionCheck {
    enum Step: Identifiable, Sendable {
        case reach, signIn, openFolder, write, space, allowPhotos

        static func steps(for kind: Destination.Kind) -> [Step] {
            switch kind {
            case .smb: [.reach, .signIn, .openFolder, .write]
            case .folder: [.openFolder, .write, .space]
            case .photos: [.allowPhotos]
            }
        }

        var id: Self { self }

        var title: String {
            switch self {
            case .reach: "Reach the server"
            case .signIn: "Sign in"
            case .openFolder: "Open the folder"
            case .write: "Write a test file"
            case .space: "Check for space"
            case .allowPhotos: "Allow adding to Photos"
            }
        }
    }

    enum Status: Equatable, Sendable {
        case waiting
        case running
        /// With what was found, e.g. "DiskStation.local answers".
        case passed(String)
        /// With what to do about it.
        case failed(String)
        /// Not tried, because an earlier step failed.
        case skipped
    }

    /// What a step found wrong, said as what to fix.
    nonisolated struct Failure: LocalizedError {
        let fix: String
        /// In place of it in the activity log, which testers send.
        let logged: String

        init(_ fix: String, logged: String? = nil) {
            self.fix = fix
            self.logged = logged ?? fix
        }

        var errorDescription: String? { fix }
    }

    /// Carries out each step for one destination, returning what was found or throwing what's wrong.
    protocol Probe {
        func run(_ step: Step) async throws -> String
        /// Lets go of any connection made, once the check is over.
        func finish() async
    }

    /// The steps of the last run.
    private(set) var steps = Step.steps(for: .smb)
    private(set) var statuses: [Step: Status] = [:]
    private(set) var isRunning = false

    func status(of step: Step) -> Status { statuses[step] ?? .waiting }

    var hasRun: Bool { !statuses.isEmpty }

    var passed: Bool { steps.allSatisfy { if case .passed = status(of: $0) { true } else { false } } }

    /// Whether the last run got as far as signing in, and couldn't.
    var failedToSignIn: Bool { if case .failed = status(of: .signIn) { true } else { false } }

    /// Runs every step in order with `probe`, stopping at the first that fails. True when all pass.
    @discardableResult
    func run(_ probe: some Probe, for kind: Destination.Kind = .smb) async -> Bool {
        isRunning = true
        steps = Step.steps(for: kind)
        defer { isRunning = false }
        statuses = [:]
        var failed = false
        for step in steps {
            if failed {
                statuses[step] = .skipped
                continue
            }
            statuses[step] = .running
            do {
                statuses[step] = .passed(try await probe.run(step))
            } catch {
                statuses[step] = .failed(error.localizedDescription)
                ActivityLog.note("settings", "Connection check failed at “\(step.title)”: \((error as? Failure)?.logged ?? error.localizedDescription)")
                failed = true
            }
        }
        await probe.finish()
        return !failed
    }

    /// Forgets the last run, as when what's being checked changes.
    func reset() {
        guard !isRunning else { return }
        statuses = [:]
    }
}
