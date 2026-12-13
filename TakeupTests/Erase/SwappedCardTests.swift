// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

/// Another card put in the reader in place of the one that was imported.
extension ImporterEraseTests {
    /// Puts another card in the reader under the same name, with shots numbered alike.
    private func swapCard() throws {
        try FileManager.default.moveItem(at: card, to: card.deletingLastPathComponent().appending(path: "pulled"))
        try FileManager.default.createDirectory(at: card.appending(path: "DCIM/100_FUJI"), withIntermediateDirectories: true)
        for n in 1...3 { try Bench.bytes(UInt8(100 + n)).write(to: shot(n)) }
    }

    @Test func aCardSwappedWhileErasingNowChecksTheFirstIsNotErased() async throws {
        // Already on the NAS, where comparing it whole is held for the swap.
        try connectNAS()
        for url in [card.appending(path: "DCIM/100_FUJI/DSCF0009.JPG"), nas.appending(path: "\(NAS.importFolder)/DSCF0009.JPG")] {
            try Bench.bytes(9).write(to: url)
        }
        let library = NASIndex()
        await library.refresh()
        let comparing = Flag(), release = Flag()
        defer { release.set(true) }
        let store = BusyNAS(base: MountedNAS(root: nas, importFolder: NAS.importFolder), onHash: {
            comparing.set(true)
            await release.waitUntilSet()
        })
        let importer = Importer(target: { destination in
            let destination = destination ?? NAS.destination
            return NAS.Target(destination: destination, key: destination.key(testMode: false), store: store)
        }, retryDelay: .milliseconds(20), eraseSetting: { .afterUpload }, notify: { _, _ in })
        try await copyCard(importer, .now, library: library)
        importer.finish(.eraseNow)
        try await until("the first shots are checked") { (comparing.isSet && importer.filesChecked >= 3) || importer.step != .cleaning }
        try #require(importer.step == .cleaning)
        importer.volumeUnmounted(card)
        try swapCard()
        try #require(importer.step == .cleaning)
        release.set(true)

        try await until("erasing ends") { importer.step != .cleaning }
        #expect(left == [1, 2, 3])
    }

    /// Pulled once its last file was read, while the sheet still said it was copying.
    @Test func aCardSwappedBeforeItsFateIsAskedIsNotErased() async throws {
        let held = try HeldNAS()
        defer { held.release() }
        let (plan, target) = try await planHeld(at: held)
        let said = Said()
        let importer = Importer(target: { _ in target }, eraseSetting: { .now }, notify: { title, _ in said.titles.append(title) })
        importer.start(plan, eraseMode: .now)
        // Its record is saved after its last file is copied.
        try await until("everything is copied") { held.isHeld.isSet && !ImportRecord.all().isEmpty }
        try #require(importer.step == .copying)
        importer.volumeUnmounted(card)
        try swapCard()
        held.release()

        try await until("the import ends") { importer.step != .copying }
        #expect(importer.step == .idle)
        #expect(said.titles == ["SANDCARD wasn't erased"])
        #expect(importer.jobs.map(\.id) == ImportRecord.all().map(\.id))
        #expect(importer.jobs.first?.hasStaged == true)
        importer.finish(.eraseNow)
        try await until("erasing ends") { importer.step != .cleaning }
        #expect(left == [1, 2, 3])
    }

    /// Swapped while Takeup wasn't running, so nothing saw the first card go.
    @Test func anotherCardUnderTheSameNameAtTheNextLaunchIsNotErased() async throws {
        let first = importer()
        try await copyCard(first, .afterUpload)
        first.finish(.eraseWhenUploaded)
        let job = try #require(first.jobs.first)
        let volume = try #require(job.pendingErase?.volume)
        let file = ImportRecord.folder.appending(path: "\(job.id.uuidString).json")
        let json = try String(contentsOf: file, encoding: .utf8)
        try Data(json.replacingOccurrences(of: volume, with: "another card's").utf8).write(to: file)

        try connectNAS()
        let second = importer()
        second.startWorking()
        try await until("the upload finishes") { !second.history.isEmpty && second.activity == .idle }
        second.offerCardChoice(for: card, shots: await openedShots(), nasCopies: [:])
        #expect(second.step == .idle)
        #expect(second.history.first?.notErased == .interrupted)
        #expect(left == [1, 2, 3])
    }
}
