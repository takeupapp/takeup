// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if TEST_MODE
import Foundation
import Synchronization

/// Test Mode's Photos library: what would be added to Photos is copied to a folder of Test Mode's
/// own instead, so a test import never reaches iCloud. A sync from Photos back to the NAS wouldn't
/// find its shots in the import folder, as they went to the test share, so it would copy them again.
/// It can be told to use the real library, until Takeup quits.
@Observable
final class TestPhotos {
    static let shared = TestPhotos()

    var usesRealLibrary: Bool {
        get { state.usesRealLibrary }
        set {
            state.usesRealLibrary = newValue
            let real = newValue
            Self.real.withLock { $0 = real }
        }
    }

    /// What the folder holds, as last counted.
    private(set) var shots = 0
    private(set) var bytes: Int64 = 0

    private struct State { var usesRealLibrary = false }
    private var state = State()
    nonisolated private static let real = Mutex(false)

    nonisolated static var folder: URL { AppPaths.support.appending(path: "Photos (Test)", directoryHint: .isDirectory) }

    /// `PhotosLibrary.add`, in Test Mode.
    @concurrent
    nonisolated static func add(_ asset: PhotosAsset) async throws -> String {
        if TestFaults.now.refusesPhotos { throw PhotosLibrary.NotAllowed() }
        if real.withLock(\.self) { return try await PhotosLibrary.addToLibrary(asset) }
        if TestFaults.now.isSlow { try await Task.sleep(for: .milliseconds(400)) }
        let id = UUID().uuidString
        let shot = folder.appending(path: id, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: shot, withIntermediateDirectories: true)
        for resource in asset.resources {
            // Named for its part, as Photos would show it: the photo, its RAW, or the clip.
            let part = resource.role == .alternatePhoto ? "RAW " : ""
            try FileManager.default.copyItem(at: resource.url, to: shot.appending(path: "\(part)\(resource.name)"))
        }
        await shared.refresh()
        return PhotosRequest.testPrefix + id
    }

    func refresh() async {
        let (shots, bytes) = await Self.count()
        self.shots = shots
        self.bytes = bytes
    }

    func empty() async {
        try? FileManager.default.removeItem(at: Self.folder)
        await refresh()
    }

    @concurrent
    nonisolated private static func count() async -> (Int, Int64) {
        let shots = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?.filter { !$0.lastPathComponent.hasPrefix(".") } ?? []
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])?.allObjects as? [URL] ?? []
        let bytes = files.reduce(Int64(0)) { $0 + ($1.fileSize ?? 0) }
        return (shots.count, bytes)
    }
}
#endif
