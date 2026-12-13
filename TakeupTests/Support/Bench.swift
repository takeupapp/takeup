// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

/// A card, this device's staging and bins, and a destination, as folders.
struct Bench {
    let root = URL.testFolder.appending(path: "erase-\(UUID().uuidString)", directoryHint: .isDirectory)
    var card: URL { root.appending(path: "CARD", directoryHint: .isDirectory) }
    var staging: URL { root.appending(path: "Staging", directoryHint: .isDirectory) }
    var bin: URL { root.appending(path: "2026-11-19 14.05 CARD", directoryHint: .isDirectory) }
    var nas: URL { root.appending(path: "NAS", directoryHint: .isDirectory) }

    init() throws {
        for folder in [card, staging, bin, nas] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    }

    /// Bigger than what a sample reads, so a difference can hide from one.
    static func bytes(_ seed: UInt8, differingBetweenSamples: Bool = false) -> Data {
        var data = Data.counting(1_000_000, from: seed)
        if differingBetweenSamples { data[200_000] ^= 0xFF }
        return data
    }

    @discardableResult
    func write(_ data: Data, to path: String, in folder: URL) throws -> URL {
        let url = folder.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    @discardableResult
    func cardFile(_ name: String, _ data: Data) throws -> CardFile {
        CardFile(url: try write(data, to: "DCIM/100_FUJI/\(name)", in: card), size: Int64(data.count))
    }

    func entry(_ file: CardFile, state: ImportRecord.State, checkedWhole: Bool? = nil) throws -> ImportRecord.Entry {
        var entry = ImportRecord.Entry(
            shot: file.url.deletingPathExtension().path(percentEncoded: false), folder: "Camera",
            originalName: file.url.lastPathComponent, size: file.size, hash: try FileTransfer.hash(of: file.url), state: state
        )
        if state == .uploaded { entry.nasName = entry.originalName }
        entry.checkedWhole = checkedWhole
        return entry
    }

    /// Everything in `shots` confirmed as it is now.
    func verdict(_ shots: [[URL]]) -> CardEraser.Verdict {
        CardEraser.Verdict(erasable: shots, stamps: Dictionary(uniqueKeysWithValues: shots.joined().compactMap { url in FileStamp(of: url).map { (url, $0) } }))
    }

    func delete(_ shots: [[URL]], volume: String? = nil, gone: Flag = Flag()) async -> CardEraser.Deletion {
        await CardEraser.delete(verdict(shots), from: card, volume: volume, gone: gone)
    }

    func check(
        _ shots: [[CardFile]], _ mode: EraseMode, entries: [ImportRecord.Entry] = [], rereads: Bool = false,
        store: (any NASStore)? = nil, basis: [URL: CardErase.Basis]
    ) async -> CardEraser.Verdict {
        let erase = CardErase(card: card, mode: mode, destination: Destination(), shots: shots, checksCardFiles: rereads) { basis[$0.url] ?? .nowhere }
        let store = store ?? MountedNAS(root: nas)
        return await CardEraser.check(erase, against: .init(entries: entries, staging: staging, uploads: store, destination: store, bins: [bin]))
    }
}
