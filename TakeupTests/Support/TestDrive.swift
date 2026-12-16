// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(macOS)
import Foundation
import Testing
@testable import Takeup

/// A drive to plug in and unplug: a disk image mounted somewhere only the test looks.
nonisolated final class TestDrive {
    let image: URL
    let name: String
    private(set) var mountPoint: URL

    private static let folder = URL.testFolder.appending(path: "Drives", directoryHint: .isDirectory)

    /// The folder is named after it too, as that's what the app knows a test card by. The image is
    /// sparse, so a drive takes only what's written to it.
    ///
    /// Making an image takes a second whatever its size, and two can't be made at once to save it:
    /// ExFAT and FAT volumes are told apart by a serial number taken from the time.
    /// `folder` is where the image goes, if not with the others.
    init(_ fileSystem: String, name: String = "T7", size: String = "64m", pluggedIn: Bool = true, in folder: URL? = nil) async throws {
        _ = Self.leftoversDetached
        let base = (folder ?? Self.folder).appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        image = base.appending(path: "drive.sparseimage")
        mountPoint = base.appending(path: name, directoryHint: .isDirectory)
        self.name = name
        try await DiskImages.run("create", "-size", size, "-fs", fileSystem, "-volname", name, "-layout", fileSystem == "APFS" ? "GPTSPUD" : "MBRSPUD", "-type", "SPARSE", image.path(percentEncoded: false))
        if pluggedIn { try await plugIn() }
    }

    func plugIn(at url: URL? = nil, readOnly: Bool = false) async throws {
        if let url { mountPoint = url }
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        let mountPoint = mountPoint.path(percentEncoded: false), image = image.path(percentEncoded: false)
        if readOnly {
            try await DiskImages.run("attach", "-nobrowse", "-noautoopen", "-mountpoint", mountPoint, image, "-readonly")
        } else {
            try await DiskImages.run("attach", "-nobrowse", "-noautoopen", "-mountpoint", mountPoint, image)
        }
    }

    /// Without its folder being left behind, unless asked: what's there while it's out is the point.
    func unplug(leavingMountPoint: Bool = false) async throws {
        try await DiskImages.run("detach", "-force", mountPoint.path(percentEncoded: false))
        if leavingMountPoint {
            try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        } else if mountPoint.fileExists {
            try FileManager.default.removeItem(at: mountPoint)
        }
    }

    func folder(_ path: String) throws -> URL {
        let url = mountPoint.appending(path: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// By its image rather than where it was mounted, so it goes when a test has failed partway, and
    /// when Takeup has mounted it again somewhere of its own.
    deinit {
        Self.detach { $0 == image.resolvingSymlinksInPath() }
        try? FileManager.default.removeItem(at: image.deletingLastPathComponent())
    }

    /// Drives of a run that was stopped before it could unplug them.
    private static let leftoversDetached: Void = {
        let ours = folder.resolvingSymlinksInPath().path(percentEncoded: false)
        detach { $0.path(percentEncoded: false).hasPrefix(ours) }
    }()

    private static func detach(imagesWhere isOurs: (URL) -> Bool) {
        guard let info = try? CommandLineTool.run("/usr/bin/hdiutil", ["info", "-plist"]).output,
              let images = (try? PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any])?["images"] as? [[String: Any]]
        else { return }
        for attached in images {
            guard let path = attached["image-path"] as? String, isOurs(URL(filePath: path).resolvingSymlinksInPath()),
                  let device = (attached["system-entities"] as? [[String: Any]])?.compactMap({ $0["dev-entry"] as? String }).min(by: { $0.count < $1.count })
            else { continue }
            // Waited for with the run loop turning: the system asks the app about an unmount on the
            // main thread, and gives it ten seconds to answer.
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/hdiutil")
            process.arguments = ["detach", "-force", device, "-quiet"]
            guard (try? process.run()) != nil else { continue }
            process.waitUntilExit()
        }
    }
}

/// Disk images standing in for drives, which Takeup otherwise takes for this Mac's own storage.
nonisolated func asDrive(_ url: URL) -> FolderPlace.Storage { .drive }

extension FolderStore {
    init(drive place: FolderPlace) { self.init(place: place, storage: asDrive) }
}
#endif
