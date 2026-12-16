// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

extension ImporterEraseTests {
    @Test(arguments: [true, false]) func aCardLeftHasAReceiptSayingItCanBeRemoved(ejects: Bool) async throws {
        let importer = importer(ejected: Ejected(), ejects: ejects, setting: { .never })
        try await copyCard(importer, .never)
        #expect(importer.cardReceipt == nil)
        importer.finish(.leave)
        let receipt = try #require(importer.cardReceipt)
        #expect(receipt.importID == importer.jobs.first?.id)
        #expect(receipt.card == card)
        #expect(receipt.cardName == "SANDCARD")
        #expect(receipt.shots == 2)
        #expect(receipt.rejectsSetAside == 1)
        #expect(receipt.unread.isEmpty)
        #expect(receipt.unreadWarning == nil)
        #expect(receipt.safety == .safeToRemove(isEjected: ejects))
        #expect(receipt.title == CardState(.safeToRemove(isEjected: ejects), cardName: "SANDCARD").title)
        #expect(receipt.detail.hasPrefix("2 shots and 1 reject are copied to this \(Device.name) and checked."))
        #expect(receipt.detail.hasSuffix("Nothing on SANDCARD was changed."))
        // It's for showing alone.
        #expect(!importer.isBusy)

        importer.dismissCardReceipt()
        #expect(importer.cardReceipt == nil)
    }

    @Test func aCardErasedOnceUploadedHasAReceiptThatFollowsIt() async throws {
        try connectNAS()
        let importer = importer()
        try await copyCard(importer, .afterUpload)
        importer.finish(.eraseWhenUploaded)
        #expect(importer.cardReceipt?.safety == .neededUntilErased)
        #expect(importer.cardReceipt?.cardState.sentence == "Keep SANDCARD in until it's erased")
        #expect(importer.cardReceipt?.detail.contains("It's erased once every shot is confirmed") == true)
        importer.startWorking()
        try await until("the card is erased") { importer.history.first?.card == .erased }
        try await until("it's safe to remove") { importer.cardReceipt?.safety.isSafeToRemove == true }
        #expect(importer.cardReceipt?.outcome == .erased)
        #expect(importer.cardReceipt?.detail.hasSuffix("SANDCARD is erased.") == true)
        #expect(importer.uploadReceipt?.arrivals.first?.importID == importer.history.first?.id)
        await importer.retire()
    }

    @Test func aNewImportClearsBothReceipts() async throws {
        try connectNAS()
        let importer = importer(setting: { .never })
        try await copyCard(importer, .never)
        importer.finish(.leave)
        importer.startWorking()
        try await until("the import arrives") { importer.uploadReceipt != nil }
        let arrival = try #require(importer.uploadReceipt?.arrivals.first)
        #expect(arrival.claim == .checked)
        #expect(arrival.shots == 2)
        #expect(importer.uploadReceipt?.title == "All 2 shots from SANDCARD are \(NAS.destination.located)")
        #expect(importer.uploadReceipt?.shortTitle == "All 2 shots \(NAS.destination.located)")
        #expect(importer.cardReceipt != nil)

        let session = CardSession(library: NASIndex(), rejects: rejects)
        await session.open(card)
        importer.start(ImportPlan(session: session), eraseMode: .never)
        #expect(importer.step == .copying)
        #expect(importer.cardReceipt == nil)
        #expect(importer.uploadReceipt == nil)
        try await until("the card is copied") { importer.step != .copying }
        await importer.retire()
    }

    @Test func aFailedImportHasNoReceipt() async throws {
        let importer = Importer(retryDelay: .milliseconds(5), copyFile: { _, _, _ in throw POSIXError(.ENOSPC) }, eraseSetting: { .never }) { _, _ in }
        let session = CardSession(library: NASIndex(), rejects: rejects)
        await session.open(card)
        importer.start(ImportPlan(session: session), eraseMode: .never, asks: false)
        try await until("the import fails") { if case .failed = importer.step { true } else { false } }
        #expect(importer.cardReceipt == nil)
    }

    @Test func aCardReadFromHasAReceiptSayingToLeaveItIn() async throws {
        let importer = importer(setting: { .never })
        try await copyCard(importer, .never)
        let id = try #require(importer.jobs.first?.id)
        // As if it had been read rather than copied.
        try importer.update(id) { $0.readsCard = card }
        importer.readsCard = true
        importer.finish(.leave)
        #expect(importer.cardReceipt?.safety == .neededUntilUploaded)
        #expect(importer.cardReceipt?.cardState.sentence == "Keep SANDCARD in until it's uploaded")
        #expect(importer.cardReceipt?.detail.contains("straight from the card") == true)

        // Another card opened clears it, through `ImportFlow`; dismissing it does the same.
        importer.dismissCardReceipt()
        #expect(importer.cardReceipt == nil)
    }
}

/// What an upload receipt claims of each kind of destination.
@MainActor
struct UploadReceiptTests {
    nonisolated struct Unreadable: ForwardingNAS {
        let base: MountedNAS
        var canReadBack: Bool { false }
    }

    func arrival(at destination: Destination, store: any NASStore = MountedNAS(root: URL.testFolder)) -> UploadReceipt.Arrival? {
        let importer = Importer(target: { NAS.Target(destination: $0 ?? destination, key: "test", store: store) }, eraseSetting: { .never }) { _, _ in }
        var record = ImportRecord(id: UUID(), started: .now, cardName: "SANDCARD", shots: 4, rejectedShots: 0, entries: [])
        record.destination = destination
        importer.noteArrived(record)
        return importer.uploadReceipt?.arrivals.first
    }

    @Test func eachDestinationIsClaimedOnlyAsFarAsItCanBeKnown() throws {
        #expect(arrival(at: NAS.destination)?.claim == .checked)
        #expect(arrival(at: Destination(kind: .photos))?.claim == .addedToPhotos)
        #expect(arrival(at: NAS.destination, store: Unreadable(base: MountedNAS(root: URL.testFolder)))?.claim == .unchecked)
        let dropbox = CloudService(name: "Dropbox")
        let place = try FolderBench().place().stored(.cloud, service: dropbox, name: "Dropbox", named: .service)
        let cloud = Destination(kind: .folder, folder: place)
        let copied = try #require(arrival(at: cloud))
        #expect(copied.claim == .inCloudFolder(dropbox))
        let receipt = UploadReceipt(arrivals: [copied])
        #expect(receipt.title == "All 4 shots from SANDCARD are copied to Dropbox")
        #expect(receipt.shortTitle == "All 4 shots copied to Dropbox")
        #expect(receipt.detail.contains("Takeup can't tell when that's done"))
    }

    @Test func theLatestArrivalComesFirst() {
        let importer = Importer(eraseSetting: { .never }) { _, _ in }
        let first = ImportRecord(id: UUID(), started: .now, cardName: "ONE", shots: 1, rejectedShots: 0, entries: [])
        let second = ImportRecord(id: UUID(), started: .now, cardName: "TWO", shots: 2, rejectedShots: 0, entries: [])
        importer.noteArrived(first)
        importer.noteArrived(second)
        #expect(importer.uploadReceipt?.arrivals.map(\.cardName) == ["TWO", "ONE"])
        #expect(importer.uploadReceipt?.title == "All 3 shots from 2 cards are \(NAS.destination.located)")
        importer.dismissUploadReceipt()
        #expect(importer.uploadReceipt == nil)
    }
}
