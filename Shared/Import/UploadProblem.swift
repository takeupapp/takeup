// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Why uploading has stopped for now. Waiting is retried automatically for as long as it takes;
/// the others for a few rounds, after which the import waits for the user: see `UploadTrouble`.
nonisolated enum UploadProblem: Equatable, Sendable {
    /// The destination can't be reached. Expected of a NAS away from home, and of a drive that isn't
    /// plugged in; it carries on once it's back.
    case waiting(for: Destination)
    /// Something the user has to fix at the destination or on this device.
    case needsAttention(String)
    /// An error nothing here anticipated, reported as it came.
    case unexpected(String)

    var message: String {
        switch self {
        case .waiting(let destination): destination.waitingMessage
        case .needsAttention(let message): message
        case .unexpected(let message): "Unexpected problem: \(message)"
        }
    }

    /// A few words for the status bar and menus.
    var title: String {
        switch self {
        case .waiting(let destination): "Waiting for \(destination.phrase)"
        case .needsAttention, .unexpected: "Uploads stopped"
        }
    }

    var symbol: String {
        switch self {
        case .waiting(let destination): destination.kind == .smb ? "wifi.slash" : "externaldrive.badge.xmark"
        case .needsAttention, .unexpected: "exclamationmark.triangle.fill"
        }
    }

    var needsUser: Bool {
        if case .waiting = self { false } else { true }
    }

    /// The destination isn't connected and couldn't be.
    struct NotConnected: LocalizedError {
        var what = "The NAS share"
        var errorDescription: String? { "\(what) isn't connected" }
    }

    /// Files that kept failing while the destination stayed connected, so the others went on.
    struct FilesFailed: NeedsUser {
        let files: [String]
        let destination: Destination
        let reason: UploadProblem

        var errorDescription: String? {
            let name = files.first ?? ""
            let what = files.count == 1 ? "\(name) hasn't" : "\(name) and \(files.count - 1) more \(files.count == 2 ? "file" : "files") haven't"
            return "\(what) reached \(destination.phrase). \(reason.message)"
        }
    }

    static func classify(_ error: Error, at destination: Destination) -> UploadProblem {
        if let error = error as? any NeedsUser { return .needsAttention(error.localizedDescription) }
        if error is NotConnected || error is URLError || error is Concurrently.Stalled { return .waiting(for: destination) }
        if case FileTransfer.Failure.mismatch = error { return .needsAttention(destination.damagedMessage) }
        if let code = posixCode(in: error as NSError) {
            switch code {
            case .ENOTCONN, .ETIMEDOUT, .EHOSTUNREACH, .EHOSTDOWN, .ENETDOWN, .ENETUNREACH, .ENETRESET,
                 .ECONNRESET, .ECONNREFUSED, .ECONNABORTED, .EPIPE, .ENXIO, .ESTALE, .EAUTH, .ENEEDAUTH:
                return .waiting(for: destination)
            case .ENOSPC, .EDQUOT:
                return .needsAttention(destination.fullMessage)
            case .EACCES, .EPERM, .EROFS:
                return .needsAttention(destination.notAllowedMessage)
            default: break
            }
        }
        let error = error as NSError
        return .unexpected("\(error.localizedDescription) (\(error.domain) \(error.code))")
    }

    /// The same, once the store has been asked whether it's still there: a drive unplugged partway fails in
    /// many ways, and the iPad's SMB library gives a lost connection as `EPERM`.
    static func classify(_ error: Error, at target: NAS.Target) async -> UploadProblem {
        if !(error is any NeedsUser), await !target.store.checkConnected() { return .waiting(for: target.destination) }
        return classify(error, at: target.destination)
    }

    /// The POSIX error underneath, as Foundation wraps them in Cocoa errors.
    static func posixCode(in error: NSError) -> POSIXErrorCode? {
        var current: NSError? = error
        while let error = current {
            if error.domain == NSPOSIXErrorDomain { return POSIXErrorCode(rawValue: Int32(error.code)) }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return nil
    }
}

/// Why an import stopped uploading, and how far retrying it by itself has got.
nonisolated struct UploadTrouble: Equatable, Sendable {
    var problem: UploadProblem
    /// Rounds in a row that ended in something the user has to put right, or in the destination
    /// dropping partway, with nothing arriving. 0 when the last one got some files there.
    var attempt = 0
    /// Not tried again by itself, nor by the network coming back, until the user asks or Takeup is
    /// opened again. Its copies are kept and its card is left as it is.
    var hasGivenUp = false
    /// The files that didn't arrive in the last round, where they're known.
    var failedFiles: [String] = []
    /// Not tried again before then; nil to be tried with the rest.
    var until: ContinuousClock.Instant?
    /// Rounds in a row the destination took some of a file and then dropped, with nothing arriving.
    var dropped = 0
    /// Its card was taken out, which only putting it back puts right.
    var waitsForCard = false
    /// Its files have all arrived, and it's erasing its card after the upload that's in trouble.
    var isErasing = false

    /// How many rounds `attempt` goes to before it's given up on.
    var attempts: Int { Importer.roundsBeforeGivingUp }
}

/// An error only the user can put right, such as a missing password. Its description says how.
nonisolated protocol NeedsUser: LocalizedError {}

/// Tells whether the system cut an upload round short, which says nothing of the destination.
nonisolated struct RoundWatch {
    let interruptions: Int
    private let awake = SuspendingClock.now
    private let elapsed = ContinuousClock.now

    init(interruptions: Int) { self.interruptions = interruptions }

    /// The device slept partway, which the suspending clock doesn't count, or the app was told of
    /// something that cuts connections.
    func wasCutShort(interruptions: Int) -> Bool {
        let slept = (ContinuousClock.now - elapsed) - (SuspendingClock.now - awake)
        return interruptions != self.interruptions || slept > .seconds(2)
    }
}
