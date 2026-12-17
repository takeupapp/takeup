// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization
import Testing
@testable import Takeup

/// A share that fails what it's told to, counting each time it's asked.
nonisolated final class FlakyNAS: ForwardingNAS {
    enum Fault {
        /// Takes part of each file, then loses the connection.
        case drops
        /// Can't be reached at all.
        case unreachable
        /// Refuses files from staged copies whose path holds this, as of one import alone.
        case refuses(String)
        /// Refuses to let Takeup log in, which only the user can put right.
        case refusesLogin
    }

    struct LoginRefused: NeedsUser {
        var errorDescription: String? { "The NAS refused the login. Check the password in Settings." }
    }

    let base: MountedNAS
    private let fault: Mutex<Fault?>
    private let counts = Mutex((connects: 0, uploads: 0))
    /// Runs as each upload begins, as the system might cut it short.
    let duringUpload = Mutex<(@Sendable () async -> Void)?>(nil)

    init(_ base: MountedNAS, _ fault: Fault?) {
        self.base = base
        self.fault = Mutex(fault)
    }

    var connects: Int { counts.withLock { $0.connects } }
    var uploads: Int { counts.withLock { $0.uploads } }
    func heal() { fault.withLock { $0 = nil } }
    func set(_ fault: Fault) { self.fault.withLock { $0 = fault } }

    var isConnected: Bool {
        if case .unreachable = fault.withLock({ $0 }) { return false }
        return base.isConnected
    }

    func connect() async throws {
        counts.withLock { $0.connects += 1 }
        switch fault.withLock({ $0 }) {
        case .unreachable: throw UploadProblem.NotConnected()
        case .refusesLogin: throw LoginRefused()
        default: try await base.connect()
        }
    }

    func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {
        counts.withLock { $0.uploads += 1 }
        if let during = duringUpload.withLock({ $0 }) { await during() }
        switch fault.withLock({ $0 }) {
        case .drops:
            progress(1000)
            throw POSIXError(.ECONNRESET)
        case .unreachable:
            throw POSIXError(.ENOTCONN)
        case .refuses(let marker) where file.path(percentEncoded: false).contains(marker):
            throw POSIXError(.EIO)
        case .refuses, .refusesLogin, nil:
            try await base.upload(file, to: path, hash: hash, progress: progress)
        }
    }
}

extension ImporterEraseTests {
    private static let quickly: [Duration] = [.milliseconds(40)]

    private func importer(to store: any NASStore, said: Said) -> Importer {
        Importer(target: { destination in
            let destination = destination ?? NAS.destination
            return NAS.Target(destination: destination, key: destination.key(testMode: false), store: store)
        }, retryDelay: .milliseconds(5), backoff: Self.quickly, eraseSetting: { .afterUpload }, notify: { title, _ in said.titles.append(title) })
    }

    private func staged(_ importer: Importer) -> [String] {
        importer.jobs.first?.entries.filter { $0.state == .staged }.map(\.originalName) ?? []
    }

    @Test func aProblemForTheUserIsGivenUpOnAfterThreeRoundsWithNothingArriving() async throws {
        try connectNAS()
        let store = PickyNAS(MountedNAS(root: nas, importFolder: NAS.importFolder), failing: Dictionary(uniqueKeysWithValues: (1...3).map { ("DSCF000\($0).JPG", .EIO) }))
        let said = Said()
        let importer = importer(to: store, said: said)
        try await copyCard(importer, .afterUpload, rejecting: false)
        importer.finish(.eraseWhenUploaded)
        let id = try #require(importer.jobs.first?.id)
        importer.startWorking()
        try await until("it's given up on") { importer.trouble(with: id)?.hasGivenUp == true }
        let trouble = try #require(importer.trouble(with: id))
        #expect(trouble.attempt == 3)
        #expect(trouble.attempts == 3)
        #expect(trouble.problem.needsUser)
        #expect(trouble.failedFiles.contains("DSCF0001.JPG"))
        #expect(said.titles == ["Uploads have stopped"])
        try await until("it's shown as stopped") { importer.activity == .stopped(trouble.problem) }
        #expect(!importer.hasWorkLeft)
        #expect(!importer.isKeepingAwake)
        #expect(importer.givenUp == [id])

        // Nothing but the user tries it again: not the network coming back, nor the time going by.
        let tried = store.attempts.count
        importer.nudge()
        try await Task.sleep(for: .milliseconds(400))
        #expect(store.attempts.count == tried)
        #expect(said.titles.count == 1)
        // The card waits as it is, and may come out.
        #expect(importer.waitsToErase)
        #expect(left == [1, 2, 3])
        #expect(importer.safety(of: card) == .eraseStopped)

        for n in 1...3 { store.accept("DSCF000\(n).JPG") }
        importer.tryAgain(id)
        #expect(importer.trouble(with: id) == nil)
        try await until("the card is erased") { importer.history.first?.card != nil }
        #expect(left == [])
        await importer.retire()
    }

    /// A card waiting to be erased for an import given up on can come out, which calls off erasing it
    /// and leaves both the card and the import as they are.
    @Test func aCardWaitingOnAnImportGivenUpOnCanComeOut() async throws {
        try connectNAS()
        let store = PickyNAS(MountedNAS(root: nas, importFolder: NAS.importFolder), failing: ["DSCF0001.JPG": .EIO])
        let importer = importer(to: store, said: Said())
        try await copyCard(importer, .afterUpload, rejecting: false)
        importer.finish(.eraseWhenUploaded)
        let id = try #require(importer.jobs.first?.id)
        importer.startWorking()
        try await until("it's given up on") { importer.hasGivenUp(on: id) }
        #expect(importer.safety(of: card) == .eraseStopped)
        #expect(importer.cardState(of: try #require(importer.job(id)))?.tone == .safe)

        importer.cardRemoved(card)
        let job = try #require(importer.job(id))
        #expect(job.pendingErase == nil)
        #expect(job.notErased == .cardRemoved)
        #expect(staged(importer) == ["DSCF0001.JPG"])
        #expect(left == [1, 2, 3])
        #expect(importer.hasGivenUp(on: id))
        await importer.retire()
    }

    @Test func erasingThatNeedsTheUserIsGivenUpOnAfterThreeRounds() async throws {
        try connectNAS()
        let store = FlakyNAS(MountedNAS(root: nas, importFolder: NAS.importFolder), nil)
        let said = Said()
        let importer = importer(to: store, said: said)
        // Once uploading has connected, so only erasing finds the login refused.
        store.duringUpload.withLock { $0 = { [store] in store.set(.refusesLogin) } }
        try await copyCard(importer, .afterUpload, rejecting: false)
        importer.finish(.eraseWhenUploaded)
        let id = try #require(importer.jobs.first?.id)
        importer.startWorking()
        try await until("erasing is given up on") { importer.hasGivenUp(on: id) }
        #expect(importer.history.first?.id == id)
        let trouble = try #require(importer.trouble(with: id))
        #expect(trouble.isErasing)
        #expect(trouble.attempt == Importer.roundsBeforeGivingUp)
        // Once. The arrival is told only while Takeup is away, as it is under the Mac's test runner but not the iPad's.
        #expect(said.titles.filter { $0.contains("erased") } == ["SANDCARD wasn't erased"])
        #expect(left == [1, 2, 3])
        try await until("it's shown as stopped") { importer.activity == .stopped(trouble.problem) }
        #expect(importer.uploadStatus?.text == "Stopped before erasing SANDCARD")
        #expect(importer.troubleNote(for: try #require(importer.history.first))?.title == "Stopped before erasing SANDCARD")
        #expect(importer.safety(of: card) == .eraseStopped)
        #expect(!importer.hasWorkLeft)

        // Left as it is until asked.
        store.duringUpload.withLock { $0 = nil }
        let connects = store.connects
        importer.nudge()
        // Nor does a change of settings, which may come from another device.
        importer.destinationChanged()
        try await Task.sleep(for: .milliseconds(300))
        #expect(store.connects == connects)
        #expect(said.titles.filter { $0.contains("erased") }.count == 1)

        store.heal()
        importer.tryAgain(id)
        try await until("the card is erased") { importer.history.first?.card == .erased }
        #expect(importer.trouble(with: id) == nil)
        await importer.retire()
    }

    @Test func callingOffAnEraseGivenUpOnLeavesNoTroubleShowing() async throws {
        try connectNAS()
        let store = FlakyNAS(MountedNAS(root: nas, importFolder: NAS.importFolder), nil)
        let importer = importer(to: store, said: Said())
        store.duringUpload.withLock { $0 = { [store] in store.set(.refusesLogin) } }
        try await copyCard(importer, .afterUpload, rejecting: false)
        importer.finish(.eraseWhenUploaded)
        let id = try #require(importer.jobs.first?.id)
        importer.startWorking()
        try await until("erasing is given up on") { importer.hasGivenUp(on: id) }
        try await until("it's shown as stopped") { if case .stopped = importer.activity { true } else { false } }
        importer.stopErasing(try #require(importer.job(id)))
        try await until("nothing is shown as stopped") { importer.activity == .idle }
        #expect(left == [1, 2, 3])
        await importer.retire()
    }

    @Test func removingAnImportLeavesAnotherGivenUpOnAsItIs() async throws {
        try connectNAS()
        let store = PickyNAS(MountedNAS(root: nas, importFolder: NAS.importFolder), failing: Dictionary(uniqueKeysWithValues: (1...3).map { ("DSCF000\($0).JPG", .EIO) }))
        let said = Said()
        let importer = importer(to: store, said: said)
        try await copyCard(importer, .never, rejecting: false)
        importer.finish(.leave)
        let first = try #require(importer.jobs.first?.id)
        for n in 1...3 { try Bench.bytes(UInt8(n + 10)).write(to: shot(n)) }
        try await copyCard(importer, .never, rejecting: false)
        importer.finish(.leave)
        let second = try #require(importer.jobs.first?.id)
        importer.startWorking()
        try await until("both are given up on") { importer.givenUp.count == 2 }
        let told = said.titles.count
        let tried = store.attempts.count

        importer.remove(second)
        try await Task.sleep(for: .milliseconds(300))
        #expect(importer.hasGivenUp(on: first))
        #expect(store.attempts.count == tried)
        #expect(said.titles.count == told)
        await importer.retire()
    }

    @Test func aRoundWhereAFileArrivesStartsTheCountAgain() async throws {
        try connectNAS()
        let store = PickyNAS(MountedNAS(root: nas, importFolder: NAS.importFolder), failing: ["DSCF0001.JPG": .EIO])
        let importer = importer(to: store, said: Said())
        try await copyCard(importer, .never, rejecting: false)
        importer.finish(.leave)
        let id = try #require(importer.jobs.first?.id)
        importer.startWorking()
        try await until("it's given up on") { importer.trouble(with: id)?.hasGivenUp == true }
        // The first round got the others there, so three more were let go by.
        #expect(store.attempts.filter { $0 == "DSCF0001.JPG" }.count == 4 * Importer.attempts)
        #expect(importer.trouble(with: id)?.failedFiles == ["DSCF0001.JPG"])
        #expect(staged(importer) == ["DSCF0001.JPG"])
        await importer.retire()
    }

    /// The Mac sleeping, the iPad app leaving the foreground or the network changing ends a round
    /// as a dropping destination would.
    @Test func roundsTheSystemCutShortDontCountAsDropping() async throws {
        try connectNAS()
        let store = FlakyNAS(MountedNAS(root: nas, importFolder: NAS.importFolder), .drops)
        let importer = importer(to: store, said: Said())
        store.duringUpload.withLock { $0 = { await MainActor.run { importer.noteInterruption() } } }
        try await copyCard(importer, .never, rejecting: false)
        importer.finish(.leave)
        let id = try #require(importer.jobs.first?.id)
        importer.startWorking()
        try await until("many rounds have gone by") { store.uploads > 3 * Importer.roundsBeforeGivingUp * Importer.attempts }
        #expect(importer.trouble(with: id)?.hasGivenUp == false)
        #expect(importer.trouble(with: id)?.dropped == 0)

        store.duringUpload.withLock { $0 = nil }
        try await until("it's given up on") { importer.trouble(with: id)?.hasGivenUp == true }
        #expect(importer.trouble(with: id)?.problem == .needsAttention(NAS.destination.droppingMessage))
        await importer.retire()
    }

    @Test func aDestinationThatKeepsDroppingPartwayIsGivenUpOn() async throws {
        try connectNAS()
        let store = FlakyNAS(MountedNAS(root: nas, importFolder: NAS.importFolder), .drops)
        let said = Said()
        let importer = importer(to: store, said: said)
        try await copyCard(importer, .never, rejecting: false)
        importer.finish(.leave)
        let id = try #require(importer.jobs.first?.id)
        importer.startWorking()
        try await until("it's given up on") { importer.trouble(with: id)?.hasGivenUp == true }
        #expect(importer.trouble(with: id)?.problem == .needsAttention(NAS.destination.droppingMessage))
        #expect(said.titles == ["Uploads have stopped"])
        try await until("the round ends") { !importer.hasWorkLeft }

        let tried = store.uploads
        importer.nudge()
        try await Task.sleep(for: .milliseconds(300))
        #expect(store.uploads == tried)

        store.heal()
        importer.tryAgain(id)
        try await until("the import finishes") { importer.history.count == 1 }
        await importer.retire()
    }

    @Test func aDestinationThatCantBeReachedIsWaitedForAsLongAsItTakes() async throws {
        try connectNAS()
        let store = FlakyNAS(MountedNAS(root: nas, importFolder: NAS.importFolder), .unreachable)
        let said = Said()
        let importer = importer(to: store, said: said)
        try await copyCard(importer, .never, rejecting: false)
        importer.finish(.leave)
        let id = try #require(importer.jobs.first?.id)
        importer.startWorking()
        try await until("many rounds have gone by") { store.connects > 3 * Importer.roundsBeforeGivingUp }
        let trouble = try #require(importer.trouble(with: id))
        #expect(!trouble.hasGivenUp)
        #expect(trouble.problem == .waiting(for: NAS.destination))
        #expect(importer.hasWorkLeft)
        #expect(said.titles.isEmpty)

        store.heal()
        try await until("the import finishes") { importer.history.count == 1 }
        #expect(importer.trouble(with: id) == nil)
        await importer.retire()
    }

    @Test func oneImportGivenUpOnDoesNotHoldUpAnother() async throws {
        try connectNAS()
        let store = FlakyNAS(MountedNAS(root: nas, importFolder: NAS.importFolder), nil)
        let importer = importer(to: store, said: Said())
        try await copyCard(importer, .never, rejecting: false)
        importer.finish(.leave)
        let first = try #require(importer.jobs.first?.id)
        // Shots of their own, or the second's arriving would count for the first too.
        for n in 1...3 { try Bench.bytes(UInt8(n + 10)).write(to: shot(n)) }
        try await copyCard(importer, .never, rejecting: false)
        importer.finish(.leave)
        let second = try #require(importer.jobs.first?.id)
        try #require(first != second)
        store.set(.refuses(first.uuidString))
        importer.startWorking()
        try await until("the first is given up on") { importer.hasGivenUp(on: first) }
        try await until("the second arrives") { importer.job(second)?.isFinished == true }
        #expect(importer.trouble(with: second) == nil)
        #expect(importer.givenUp == [first])
        // The round that finished the second goes on to erase and tidy up before it settles.
        try await until("nothing is left to do") { !importer.hasWorkLeft }
        await importer.retire()
    }

    @Test func aUserChangeTriesWhatWasGivenUpOnAgain() async throws {
        try connectNAS()
        let store = FlakyNAS(MountedNAS(root: nas, importFolder: NAS.importFolder), .drops)
        let importer = importer(to: store, said: Said())
        try await copyCard(importer, .never, rejecting: false)
        importer.finish(.leave)
        let id = try #require(importer.jobs.first?.id)
        importer.startWorking()
        try await until("it's given up on") { importer.hasGivenUp(on: id) }
        store.heal()
        importer.retryAll()
        try await until("the import finishes") { importer.history.count == 1 }
        await importer.retire()
    }
}

extension CardReadingTests {
    @Test func anImportReadFromItsCardWaitsForItAsLongAsItTakes() async throws {
        try connectNAS()
        let said = ImporterEraseTests.Said()
        let importer = Importer(retryDelay: .milliseconds(5), backoff: [.milliseconds(30)], eraseSetting: { .afterUpload }) { title, _ in said.titles.append(title) }
        importer.start(await plan(free: 3_000_000_000), eraseMode: .never, asks: false)
        try await until("the card is read") { importer.step == .choosing }
        importer.finish(.leave)
        let id = try #require(importer.jobs.first?.id)
        #expect(importer.safety(of: card) == .neededUntilUploaded)

        let away = base.appending(path: "away", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: card, to: away)
        importer.startWorking()
        try await until("uploading waits for the card") { importer.trouble(with: id)?.waitsForCard == true }
        try await Task.sleep(for: .milliseconds(500))
        #expect(importer.trouble(with: id)?.hasGivenUp == false)
        #expect(said.titles.filter { $0 == "Uploads have stopped" }.count == 1)

        try FileManager.default.moveItem(at: away, to: card)
        importer.cardAvailable()
        try await until("the import finishes") { importer.history.first?.isFinished == true }
        #expect(importer.safety(of: card) == .safeToRemove(isEjected: false))
        await importer.retire()
    }
}
