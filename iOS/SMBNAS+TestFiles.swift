// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if TEST_MODE
import AMSMB2
import Foundation

/// Over SMB a link on the NAS can't be told from what it leads to, so the marker in each folder is all that
/// says it's still the one Test Mode wrote to.
nonisolated extension SMBNAS: TestFilesStore {
    func removeTestFile(_ file: TestLedger.File, in marker: TestMarker) async throws -> TestRemoval {
        try TestFiles.requireTestMode()
        guard file.folder == marker.folder, TestArea.isPlain(file.path) else { throw TestArea.Outside(path: file.path) }
        guard try await item(at: marker.folder) != nil else { return .missing }
        guard try await holds(marker) else { return .elsewhere }
        guard let before = try await plainItem(at: file.path) else {
            return try await item(at: file.path) == nil ? .missing : .changed
        }
        guard before.size == file.size, try await hash(of: file.path) == file.hash else { return .changed }
        guard let after = try await plainItem(at: file.path), after.size == before.size, after.modified == before.modified else { return .changed }
        // Reading it can take a while.
        guard try await holds(marker) else { return .elsewhere }
        try await perform { try await $0.removeFile(atPath: file.path) }
        return .removed
    }

    func removeCutOffCopies(of file: TestLedger.File, in marker: TestMarker) async throws {
        try TestFiles.requireTestMode()
        guard try await item(at: marker.folder) != nil, try await holds(marker) else { return }
        try await removeCutOffCopies(of: file.name, upTo: file.size, in: marker.folder) { try await holds(marker) }
    }

    private func removeCutOffCopies(of file: String, upTo size: Int64, in folder: String, while isOurs: () async throws -> Bool) async throws {
        let names = try await perform { manager in
            try await manager.contentsOfDirectory(atPath: folder).compactMap { $0[.nameKey] as? String }
        }
        for name in names where TestFiles.isCutOffCopy(name, of: file) {
            let path = NASPath.join(folder, name)
            guard let item = try await plainItem(at: path), item.size <= size, try await isOurs() else { continue }
            try await perform { try await $0.removeFile(atPath: path) }
        }
    }

    func removeTestFolder(_ marker: TestMarker, isOurs: Bool, isClosing: Bool) async throws -> Bool {
        try TestFiles.requireTestMode()
        guard try await item(at: marker.folder) != nil else { return true }
        if try await holds(marker) {
            try await removeCutOffCopies(of: marker.name, upTo: Int64(marker.contents.count), in: marker.folder) { try await holds(marker) }
            try await perform { try await $0.removeFile(atPath: marker.path) }
        } else {
            guard isClosing, try await item(at: marker.path) == nil else { return false }
            try await removeCutOffCopies(of: marker.name, upTo: Int64(marker.contents.count), in: marker.folder) { true }
        }
        guard isOurs, TestArea.isPlain(marker.folder), SMBNAS.mayMake(marker.folder, importFolder: importFolder) else { return false }
        do {
            // The NAS refuses if there's anything in it.
            try await perform { try await $0.removeDirectory(atPath: marker.folder, recursive: false) }
        } catch let error as POSIXError where error.code == .ENOTEMPTY || error.code == .EEXIST {
            return false
        }
        return try await item(at: marker.folder) == nil
    }

    private func holds(_ marker: TestMarker) async throws -> Bool {
        guard let item = try await plainItem(at: marker.path), item.size == Int64(marker.contents.count) else { return false }
        return try await perform { try await $0.contents(atPath: marker.path, range: Range<UInt64>?.none, progress: nil) } == marker.contents
    }

    /// Nil for a folder or a link as well as for nothing.
    private func plainItem(at path: String) async throws -> NASItem? {
        let attributes: [URLResourceKey: any Sendable]
        do {
            attributes = try await perform { try await $0.attributesOfItem(atPath: path) }
        } catch let error as POSIXError where error.code == .ENOENT {
            return nil
        }
        guard (attributes[.fileResourceTypeKey] as? URLFileResourceType) == .regular else { return nil }
        return Self.item(attributes, name: (path as NSString).lastPathComponent)
    }
}
#endif
