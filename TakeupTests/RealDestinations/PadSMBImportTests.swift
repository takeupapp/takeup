// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(iOS)
import Foundation
import Synchronization
import Testing
@testable import Takeup

/// Whole imports from the iPad to a real SMB server, through `Tools/fault-proxy.py` for its faults.
/// Run by `Tools/test-destinations.sh ipad`.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(6)), .enabled(if: RealDestinations.value("TAKEUP_TEST_SMB_PROXY") != nil))
struct PadSMBImportTests {
    let proxy: FaultProxy
    let address: String
    let password = Password()

    nonisolated final class Password: Sendable {
        private let value = Mutex("test")
        var current: String { value.withLock { $0 } }
        func set(_ password: String) { value.withLock { $0 = password } }
    }

    init() async throws {
        proxy = try FaultProxy()
        address = try RealDestinations.local("TAKEUP_TEST_SMB_PROXY")
        try await proxy.reset()
        try await proxy.send("clear")
    }

    func importing(to share: String = "Photos", folder: String, erasing: Bool) async throws -> RealImport {
        let card = try await RealCard.make()
        let address = address, password = password
        let run = try RealImport(card, to: smbDestination(share: share, folder: folder)) { destination in
            SMBNAS(addresses: { [address] }, share: share, user: "test", importFolder: destination.importFolder, savedPassword: { password.current })
        }
        try await run.run(erasing: erasing)
        return run
    }

    func arrived(_ folder: String, in share: String = "/share") -> () async throws -> [ArrivedFile] {
        { [proxy] in try await proxy.files(in: share, folder: folder) }
    }

    /// The owner's NAS had the stream upload fail with EIO or end files early whenever sending caught
    /// up with reading, as it does on a fast link with a clip this size.
    @Test(arguments: [false, true])
    func `every file arrives whole`(erasing: Bool) async throws {
        let folder = try await proxy.freshFolder(in: "/share")
        let run = try await importing(folder: folder, erasing: erasing)
        try await run.untilDone(arrived: arrived(folder))
        let arrived = try await arrived(folder)()
        expectArrived(arrived, of: run.card, all: true)
        expectNoPartials(arrived)
        #expect(erasing ? run.card.isErased : run.card.isIntact)
        #expect(run.job?.card == (erasing ? .erased : .left))
        await run.retire()
    }

    /// The same failure, straight from a card slower to read than the link is to send: the volume of
    /// a disk image on a share the simulator reaches through the proxy.
    @Test(.enabled(if: RealDestinations.value("TAKEUP_TEST_SLOW_CARD") != nil))
    func `a clip read slowly from the card arrives whole`() async throws {
        let volume = try RealDestinations.folder("TAKEUP_TEST_SLOW_CARD")
        let made = try await RealCard.make()
        let dcim = volume.appending(path: "DCIM", directoryHint: .isDirectory)
        if dcim.fileExists { try FileManager.default.removeItem(at: dcim) }
        try FileManager.default.copyItem(at: made.url.appending(path: "DCIM"), to: dcim)
        // Not read back, which would leave it in memory to be read from there.
        let card = RealCard(url: volume, files: made.files)
        let folder = try await proxy.freshFolder(in: "/share")
        let direct = try RealDestinations.local("TAKEUP_TEST_SMB")
        let cardLink = try FaultProxy("TAKEUP_TEST_CARD_FAULTS")
        try await cardLink.reset()
        try await cardLink.send("rate-down 20000000")
        let read = try await cardLink.sentDown()
        let run = try RealImport(card, to: smbDestination(share: "Photos", folder: folder)) { destination in
            SMBNAS(addresses: { [direct] }, share: "Photos", user: "test", importFolder: destination.importFolder, password: "test")
        }
        try await run.run(erasing: false, readsCard: true)
        try await run.untilDone(arrived: arrived(folder))
        let arrived = try await arrived(folder)()
        expectArrived(arrived, of: card, all: true)
        expectNoPartials(arrived)
        #expect(run.job?.readsCard != nil)
        #expect(try await cardLink.sentDown() - read > Int64(RealCard.bigClipSize), "The card wasn't read through the slow link")
        try await cardLink.reset()
        await run.retire()
    }

    @Test func `a connection dropped partway is picked up again`() async throws {
        let folder = try await proxy.freshFolder(in: "/share")
        try await proxy.send("drop-after 30000000 3")
        let run = try await importing(folder: folder, erasing: true)
        try await run.untilDone(retrying: true, arrived: arrived(folder))
        let arrived = try await arrived(folder)()
        expectArrived(arrived, of: run.card, all: true)
        expectNoPartials(arrived)
        #expect(run.card.isErased)
        #expect(try await proxy.send("stats").contains("made 1 ") == false, "The connection was never dropped")
        await run.retire()
    }

    /// The clip never fits in what one connection carries, while the rest do.
    @Test func `a link cut after so many bytes stops with the card intact`() async throws {
        let folder = try await proxy.freshFolder(in: "/share")
        try await proxy.send("cut 20000000")
        let run = try await importing(folder: folder, erasing: true)
        try await run.untilStopped()
        let name = RealCard.bigClip
        let stopped = try await arrived(folder)()
        expectArrived(stopped, of: run.card, all: false)
        #expect(!stopped.contains { $0.name == name }, "\(name) has its name without having arrived whole")
        #expect(run.card.isIntact)

        try await proxy.reset()
        try await run.untilDone(retrying: true, arrived: arrived(folder))
        let arrived = try await arrived(folder)()
        expectArrived(arrived, of: run.card, all: true)
        expectNoPartials(arrived)
        #expect(run.card.isErased)
        await run.retire()
    }

    @Test func `a slow link gets there`() async throws {
        let folder = try await proxy.freshFolder(in: "/share")
        try await proxy.send("rate 8000000")
        let run = try await importing(folder: folder, erasing: true)
        try await run.untilDone(timeout: .seconds(300), arrived: arrived(folder))
        let arrived = try await arrived(folder)()
        expectArrived(arrived, of: run.card, all: true)
        expectNoPartials(arrived)
        #expect(run.card.isErased)
        await run.retire()
    }

    @Test func `a wrong password stops it until it's put right`() async throws {
        let folder = try await proxy.freshFolder(in: "/share")
        password.set("wrong")
        let run = try await importing(folder: folder, erasing: true)
        let problem = try await run.untilStopped()
        #expect(problem.needsUser, "\(problem)")
        #expect(try await arrived(folder)().isEmpty)
        #expect(run.card.isIntact)

        password.set("test")
        run.store.disconnect()
        try await run.untilDone(retrying: true, arrived: arrived(folder))
        expectArrived(try await arrived(folder)(), of: run.card, all: true)
        #expect(run.card.isErased)
        await run.retire()
    }

    /// The server's `Small` share has 40 MB, less than the clip.
    @Test func `a full share stops with the card intact`() async throws {
        let run = try await importing(to: "Small", folder: "Camera", erasing: true)
        let problem = try await run.untilStopped()
        #expect(problem.needsUser, "\(problem)")
        try await Task.sleep(for: .seconds(2))
        let arrived = try await arrived("Camera", in: "/small")()
        expectArrived(arrived, of: run.card, all: false)
        #expect(!arrived.contains { $0.name == RealCard.bigClip })
        expectNoPartials(arrived)
        #expect(run.card.isIntact)
        await run.retire()
    }

    @Test func `a read-only share stops with nothing written`() async throws {
        let run = try await importing(to: "Locked", folder: "Camera", erasing: true)
        let problem = try await run.untilStopped()
        #expect(problem.needsUser, "\(problem)")
        #expect(try await proxy.files(in: "/locked").isEmpty)
        #expect(run.card.isIntact)
        await run.retire()
    }
}
#endif
