// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(macOS)
import Foundation
import Testing
@testable import Takeup

/// Whole imports from the Mac to a real SMB share, mounted as the Mac mounts one, through
/// `Tools/fault-proxy.py` for its faults. Run by `Tools/test-destinations.sh mac`, which mounts the
/// share in `TAKEUP_TEST_SMB_MOUNTS`: `Photos` through the proxy, `Small` straight from the server.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(6)), .enabled(if: RealDestinations.value("TAKEUP_TEST_SMB_MOUNTS") != nil))
struct MacSMBImportTests {
    let proxy: FaultProxy
    let address: String
    let mounts: URL

    init() async throws {
        proxy = try FaultProxy()
        address = try RealDestinations.local("TAKEUP_TEST_SMB_PROXY")
        mounts = try RealDestinations.folder("TAKEUP_TEST_SMB_MOUNTS")
        try await proxy.reset()
        try await proxy.send("clear")
        if !isMounted { try mount() }
    }

    var share: URL { mounts.appending(path: "Photos", directoryHint: .isDirectory) }
    var isMounted: Bool { share.appending(path: "Camera").fileExists }

    /// As the Mac mounts it again once the server is back. The mount point can't be written to, so
    /// nothing meant for the share lands in it while the share isn't there.
    func mount() throws {
        let process = Process()
        process.executableURL = URL(filePath: "/sbin/mount_smbfs")
        process.arguments = ["-N", "-o", "nobrowse", "//test:test@\(address)/Photos", share.path(percentEncoded: false)]
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0 && isMounted, "Couldn't mount the share again")
    }

    func importing(at root: URL, folder: String, erasing: Bool) async throws -> RealImport {
        let card = try await RealCard.make()
        let run = try RealImport(card, to: smbDestination(share: root.lastPathComponent, folder: folder)) { destination in
            MountedNAS(root: root, importFolder: destination.importFolder)
        }
        try await run.run(erasing: erasing)
        return run
    }

    func arrived(_ folder: String, in share: String = "/share") -> () async throws -> [ArrivedFile] {
        { [proxy] in try await proxy.files(in: share, folder: folder) }
    }

    @Test(arguments: [false, true])
    func `every file arrives whole`(erasing: Bool) async throws {
        let folder = try await proxy.freshFolder(in: "/share")
        let run = try await importing(at: share, folder: folder, erasing: erasing)
        try await run.untilDone(arrived: arrived(folder))
        let arrived = try await arrived(folder)()
        expectArrived(arrived, of: run.card, all: true)
        expectNoPartials(arrived)
        #expect(erasing ? run.card.isErased : run.card.isIntact)
        await run.retire()
    }

    /// The Mac lets go of a share whose connection is reset, so it's mounted again once the server is back.
    @Test func `a connection dropped partway is picked up again once the share is back`() async throws {
        let folder = try await proxy.freshFolder(in: "/share")
        try await proxy.send("drop-after 30000000 2")
        let run = try await importing(at: share, folder: folder, erasing: true)
        let problem = try await run.untilStopped()
        #expect(!problem.needsUser, "\(problem)")
        let stopped = try await arrived(folder)()
        expectArrived(stopped, of: run.card, all: false)
        #expect(run.card.isIntact)

        try await Task.sleep(for: .seconds(2))
        if !isMounted { try mount() }
        try await run.untilDone(retrying: true, arrived: arrived(folder))
        let arrived = try await arrived(folder)()
        expectArrived(arrived, of: run.card, all: true)
        // `FileTransfer.copyVerified` can't remove its partial copy once the share has gone, and nothing on
        // the Mac remembers it to remove later, as `SMBNAS.Leftovers` does on the iPad.
        withKnownIssue("The Mac leaves the hidden partial copy it was writing when the share went") {
            expectNoPartials(arrived)
        }
        #expect(run.card.isErased)
        await run.retire()
    }

    /// The server's `Small` share has 40 MB, less than the clip.
    @Test func `a full share stops with the card intact`() async throws {
        let run = try await importing(at: mounts.appending(path: "Small", directoryHint: .isDirectory), folder: "Camera", erasing: true)
        let problem = try await run.untilStopped()
        #expect(problem.needsUser, "\(problem)")
        let arrived = try await arrived("Camera", in: "/small")()
        expectArrived(arrived, of: run.card, all: false)
        #expect(!arrived.contains { $0.name == RealCard.bigClip })
        expectNoPartials(arrived)
        #expect(run.card.isIntact)
        await run.retire()
    }
}
#endif
