// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

/// A real destination with photos in it, and Test Mode's use of it.
@MainActor
struct TestModeBench {
    let bench = FolderBench()
    let destination: Destination
    let real: URL
    let ledgers: TestLedgers

    init(_ kind: Destination.Kind = .folder, visibly: Bool = false) throws {
        real = try bench.folder("Photos")
        if kind == .folder {
            destination = {
                var destination = $0
                destination.testsVisibly = visibly
                return destination
            }(Destination(kind: .folder, folder: try bench.place()))
        } else {
            var settings = NASSettings()
            settings.homeAddress = "nas.invalid"
            settings.share = "Photos"
            settings.importFolder = "Camera"
            destination = Destination(smb: settings)
            _ = try bench.folder("Photos/Camera")
        }
        ledgers = TestLedgers(folder: bench.root.appending(path: "Test Files", directoryHint: .isDirectory))
    }

    var ledgerFolder: URL { bench.root.appending(path: "Test Files", directoryHint: .isDirectory) }
    /// As after a relaunch.
    var relaunched: TestLedgers { TestLedgers(folder: ledgerFolder) }
    var base: any TestFilesStore {
        destination.folder.map { FolderStore(place: $0) } ?? MountedNAS(root: real, importFolder: destination.importFolder)
    }
    var store: TestStore { store(ledgers) }
    func store(_ ledgers: TestLedgers, base: (any TestFilesStore)? = nil) -> TestStore { TestStore(base ?? self.base, for: destination, ledgers: ledgers) }
    func target(_ ledgers: TestLedgers, base: (any TestFilesStore)? = nil) -> NAS.Target {
        NAS.Target(destination: destination, key: destination.key(testMode: true), store: store(ledgers, base: base))
    }
    func cleaner(_ ledgers: TestLedgers? = nil, keeps: Bool = false, base: (any TestFilesStore)? = nil) -> TestCleaner {
        let ledgers = ledgers ?? self.ledgers
        let target = target(ledgers, base: base)
        return TestCleaner(ledgers: ledgers, target: { _ in target }, keeps: { keeps })
    }

    /// Where Test Mode's files are.
    var area: URL { real.appending(path: store.area.root, directoryHint: .isDirectory) }

    @discardableResult
    func send(_ data: Data, to path: String, ledgers: TestLedgers? = nil) async throws -> URL {
        let file = try bench.file("\(UUID().uuidString)", data)
        try await store(ledgers ?? self.ledgers).send(file, to: NASPath.join(destination.importFolder, path))
        return area.appending(path: path)
    }

    /// Every file and folder there, by path.
    func contents() throws -> Set<String> {
        Set(try FileManager.default.subpathsOfDirectory(atPath: real.path(percentEncoded: false)))
    }
}
