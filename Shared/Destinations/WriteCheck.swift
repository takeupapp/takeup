// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Proves a folder at a destination can be written to, by writing a small hidden file, reading it back
/// and deleting it. Listing a folder succeeds on a read-only share, which would otherwise pass
/// setup and fail at the first upload.
nonisolated enum WriteCheck {
    enum Step: Sendable {
        case write, readBack, delete
    }

    struct Failed: NeedsUser {
        let step: Step
        let underlying: (any Error)?
        var isNAS = true

        var errorDescription: String? {
            let reason = underlying.map { " (\($0.localizedDescription))" } ?? ""
            guard isNAS else {
                return switch step {
                case .write: "Takeup can't write to this folder. Check that it isn't locked or read-only, and that you're allowed to change it\(reason)."
                case .readBack: "A test file written to this folder didn't read back the same. Check the drive\(reason)."
                case .delete: "Takeup can write to this folder but can't delete from it. Check that you're allowed to change it\(reason)."
                }
            }
            return switch step {
            case .write: "Takeup can't write to this folder. Check that the NAS user is allowed to change it\(reason)."
            case .readBack: "A test file written to this folder didn't read back the same. Check the NAS's disks\(reason)."
            case .delete: "Takeup can write to this folder but can't delete from it. Check the NAS user's permissions\(reason)."
            }
        }
    }

    /// Checks `folder` on `store`, a path relative to the share.
    static func run(on store: any NASStore, folder: String) async throws {
        if let url = store.fileURL(of: folder) {
            try await run(in: url)
            return
        }
        #if os(iOS)
        if let smb = store as? SMBNAS {
            try await smb.checkWritable(folder: folder)
            return
        }
        #endif
        // A share on the Mac has no URL while it isn't mounted.
        throw UploadProblem.NotConnected()
    }

    /// Checks a folder this device can reach as a file URL, such as a mounted share.
    @concurrent
    static func run(in folder: URL, isNAS: Bool = true) async throws {
        let probe = Probe()
        let url = folder.appending(path: probe.name)
        try await Concurrently.watching(stallLimit: NAS.stallLimit) { checkIn in
            do {
                try probe.contents.write(to: url, options: .withoutOverwriting)
            } catch {
                throw Failed(step: .write, underlying: error, isNAS: isNAS)
            }
            try checkIn()
            let readBack: Data
            do {
                readBack = try Data(contentsOf: url, options: .uncached)
            } catch {
                try? FileManager.default.removeItem(at: url)
                throw Failed(step: .readBack, underlying: error, isNAS: isNAS)
            }
            try checkIn()
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                throw Failed(step: .delete, underlying: error, isNAS: isNAS)
            }
            guard readBack == probe.contents else { throw Failed(step: .readBack, underlying: nil, isNAS: isNAS) }
        }
        ActivityLog.note("nas", "Checked that \(folder.path(percentEncoded: false)) can be written to")
    }

    /// The test file: hidden, so a listing skips it if deleting it fails, and unique, so it never
    /// replaces a file.
    struct Probe: Sendable {
        let name: String
        let contents: Data

        init() {
            let id = UUID().uuidString
            name = ".takeup-write-check-\(id)"
            contents = Data("Takeup checked this folder can be written to. \(id)\n".utf8)
        }
    }
}
