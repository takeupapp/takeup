// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

/// A folder to import to, beside a card's and this device's copies.
struct FolderBench {
    let root = URL.testFolder.appending(path: "folder-\(UUID().uuidString)", directoryHint: .isDirectory)

    func folder(_ path: String) throws -> URL {
        let url = root.appending(path: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func place(_ path: String = "Photos") throws -> FolderPlace {
        try FolderPlace(choosing: try folder(path), card: nil)
    }

    func file(_ name: String, _ data: Data) throws -> URL {
        let url = try folder("files").appending(path: name)
        try data.write(to: url)
        return url
    }
}

extension NASStore {
    func send(_ file: URL, to path: String) async throws {
        try await upload(file, to: path, hash: try FileTransfer.hash(of: file)) { _ in }
    }
}

func filesLeft(in folder: URL) -> Set<String> {
    Set((FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
        .filter { !$0.hasDirectoryPath }.map(\.lastPathComponent))
}
