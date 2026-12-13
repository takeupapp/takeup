// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization
import Testing
@testable import Takeup

struct SMBMountTests {
    private func mount(_ remote: String, at path: String = "/Volumes/Media") throws -> SMBMount {
        SMBMount(mountPoint: URL(filePath: path, directoryHint: .isDirectory), remote: try #require(URL(string: remote)))
    }

    private func isFound(_ remote: String, share: String = "Media", at addresses: [String] = ["annasnas.local", "annasnas"]) throws -> Bool {
        SMBMount.mountPoint(of: share, at: addresses, user: "Anna", among: [try mount(remote)]) != nil
    }

    @Test(arguments: [
        // The owner's own.
        "smb://Anna@annasnas.local/Media",
        "smb://Anna@annasnas/Media",
        // From Finder's sidebar.
        "smb://Anna@annasnas._smb._tcp.local/Media",
        "smb://Anna@AnnasNAS._smb._tcp.local/Media/",
        "smb://ANNASNAS.local./media",
        "smb://WORKGROUP;Anna@annasnas.local:445/Media",
        "SMB://someone@annasnas.local/Media",
    ])
    func aMountThroughAnyOfTheNASsNamesIsFound(remote: String) throws {
        #expect(try isFound(remote))
    }

    @Test(arguments: [
        "smb://Anna@othernas.local/Media",
        "smb://Anna@othernas._smb._tcp.local/Media",
        "smb://Anna@192.168.1.20/Media",
        // The same first name elsewhere is another machine.
        "smb://Anna@annasnas.example.com/Media",
        "smb://Anna@annasnas.local:4450/Media",
        "smb://Anna@annasnas.local/Media2",
        "smb://Anna@annasnas.local/Photos",
        // A folder of the share mounted by itself holds only part of it.
        "smb://Anna@annasnas.local/Media/Camera",
        "smb://Anna@annasnas.local/Other/Media",
        "smb://Anna@annasnas.local",
        "afp://Anna@annasnas.local/Media",
        "nfs://annasnas.local/Media",
    ])
    func anyOtherMountIsNot(remote: String) throws {
        #expect(try !isFound(remote))
    }

    @Test func aMountIsFromItsOwnServerOnly() throws {
        let diskStation = try mount("smb://anna@diskstation._smb._tcp.local/My%20Share")
        #expect(diskStation.isFrom("DiskStation.local"))
        #expect(!diskStation.isFrom("other.local"))
        #expect(!diskStation.isFrom(""))
        #expect(diskStation.share == "My Share")
        #expect(try mount("smb://anna@192.168.1.20/Media").isFrom("192.168.1.20"))
        #expect(try !mount("smb://anna@192.168.1.20/Media").isFrom("192.168.1.21"))
    }

    /// `nas` away from home, through a VPN say, isn't whatever calls itself `nas` on this network.
    @Test func aBonjourNameOnlyStandsForTheLocalName() throws {
        #expect(try !isFound("smb://nas._smb._tcp.local/Media", at: ["192.168.1.5", "nas"]))
        #expect(try isFound("smb://nas._smb._tcp.local/Media", at: ["192.168.1.5", "nas.local"]))
    }

    @Test func addressesAndNamesAreComparedAsTheyAreMeant() throws {
        #expect(try isFound("smb://My%20NAS._smb._tcp.local/My%20Share", share: "My Share", at: ["My-NAS.local"]))
        #expect(try isFound("smb://nas.local/Fotografi%CC%81as", share: "Fotograf\u{ed}as", at: ["nas.local"]))
        #expect(try isFound("smb://192.168.1.5/Media", at: ["192.168.1.5"]))
        #expect(try !isFound("smb://192.168.1.50/Media", at: ["192.168.1.5"]))
        #expect(try isFound("smb://nas.local:4450/Media", at: ["nas.local:4450"]))
        #expect(try !isFound("smb://nas.local/Media", at: ["nas.local:4450"]))
        #expect(try isFound("smb://[fe80::1]/Media", at: ["fe80::1"]))
        #expect(try isFound("smb://[fe80::1]/Media", at: ["[fe80::1]"]))
    }

    /// For a folder chosen on a share, known by where the share was mounted from.
    @Test func aChosenFoldersShareIsKnownByAnyOfItsServersNames() {
        let saved = "//nas.local/photos"
        for other in ["//nas._smb._tcp.local/photos", "//nas.local./photos", "//nas.local:445/photos", saved] {
            #expect(FolderPlace.isSameVolume(other, saved))
            #expect(FolderPlace.isSameVolume(saved, other))
        }
        for other in [
            "//other._smb._tcp.local/photos", "//nas/photos", "//nas.example.com/photos", "//nas.local:4450/photos",
            "//nas.local/media", "//nas.local/photos/2026", "//nas.local", "//192.168.1.5/photos", "nas.local:/photos", "", nil,
        ] {
            #expect(!FolderPlace.isSameVolume(other, saved))
        }
        #expect(FolderPlace.isSameVolume("//my%20nas._smb._tcp.local/my%20share", "//my-nas.local/my%20share"))
        #expect(!FolderPlace.isSameVolume("//nas.local/photos#1", "//nas.local/photos#2"))
        #expect(!FolderPlace.isSameVolume("//nas.local/", "//nas._smb._tcp.local/"))
        #expect(!FolderPlace.isSameVolume("6D0F3C1A-0000-0000-0000-000000000001", "6D0F3C1A-0000-0000-0000-000000000002"))
    }

    @Test func nothingIsFoundWithoutAnAddressOrAShare() throws {
        #expect(try !isFound("smb://nas.local/Media", at: []))
        #expect(try !isFound("smb://nas.local/Media", at: [""]))
        #expect(try !isFound("smb://nas.local/", share: "", at: ["nas.local"]))
        #expect(SMBMount.mountPoint(of: "Media", at: ["nas.local"], user: "", among: []) == nil)
    }

    @Test func theMountPointIsTheNASsOwnEvenWhenAnotherHasTheName() throws {
        let mounts = [
            try mount("smb://me@other.local/Media", at: "/Volumes/Media"),
            try mount("smb://guest@nas.local/Media", at: "/Volumes/Media-1"),
            try mount("smb://Me@nas.local/Media", at: "/Volumes/Media-2"),
        ]
        func found(_ user: String) -> String? {
            SMBMount.mountPoint(of: "Media", at: ["nas.local"], user: user, among: mounts)?.path(percentEncoded: false)
        }
        #expect(found("me") == "/Volumes/Media-2/")
        #expect(found("nobody") == "/Volumes/Media-1/")
    }
}

#if os(macOS)
/// With made-up mounts; nothing is mounted.
struct MountedShareTests {
    nonisolated private final class Table: Sendable {
        let mounts = Mutex<[SMBMount]>([])
        let tried = Mutex<[String]>([])
        func add(_ remote: String, at folder: URL) {
            mounts.withLock { $0.append(SMBMount(mountPoint: folder, remote: URL(string: remote)!)) }
        }
    }

    private func folder() throws -> URL {
        let root = URL.testFolder.appending(path: "mount-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root.appending(path: "Camera"), withIntermediateDirectories: true)
        return root
    }

    private func share(_ table: Table, importFolder: String = "Camera", answering: Set<String> = ["nas.local"], mounting: @escaping @Sendable (String) throws -> Void = { _ in }) -> MountedShare {
        MountedShare(
            share: "Media", addresses: ["nas.local", "nas"], user: "me", importFolder: importFolder,
            addressesToTry: { ["nas", "nas.local"] },
            mount: { address in
                table.tried.withLock { $0.append(address) }
                try mounting(address)
            },
            isReachable: { answering.contains($0) },
            mounts: { table.mounts.withLock { $0 } }
        )
    }

    @Test func anotherNASsShareOfTheSameNameIsRefused() async throws {
        let table = Table()
        let other = try folder()
        table.add("smb://me@other.local/Media", at: other)
        let share = share(table)

        #expect(!share.isConnected)
        #expect(share.fileURL(of: "Camera") == nil)
        await #expect(throws: MountedShare.OtherServer.self) { try await share.connect() }
        await #expect(throws: UploadProblem.NotConnected.self) { _ = try await share.item(at: "Camera") }
        await #expect(throws: UploadProblem.NotConnected.self) {
            try await share.upload(other.appending(path: "a"), to: "Camera/a", hash: "") { _ in }
        }
        #expect(table.tried.withLock { $0 } == ["nas.local"])
    }

    @Test func itsOwnShareIsUsedWhereverItWasMounted() async throws {
        let table = Table()
        let other = try folder(), own = try folder()
        table.add("smb://me@other.local/Media", at: other)
        let share = share(table) { table.add("smb://me@\($0)/Media", at: own) }
        try await share.connect()
        #expect(share.isConnected)
        #expect(share.fileURL(of: "Camera/a")?.path(percentEncoded: false) == own.appending(path: "Camera/a").path(percentEncoded: false))

        let source = own.appending(path: "source")
        try Data([1, 2, 3]).write(to: source)
        try await share.upload(source, to: "Camera/a", hash: try FileTransfer.hash(of: source)) { _ in }
        #expect(own.appending(path: "Camera/a").fileExists)
        #expect(!other.appending(path: "Camera/a").fileExists)

        table.mounts.withLock { _ = $0.removeLast() }
        #expect(!share.isConnected)
    }

    @Test func nothingIsMissingFromAShareThatHasJustGone() async throws {
        let table = Table()
        let root = try folder()
        table.add("smb://me@nas.local/Media", at: root)
        let share = share(table)
        #expect(try await share.item(at: "Camera/a") == nil)

        // Unmounted once it was found, which takes its folder with it.
        let looks = Mutex(0)
        var going = share
        going.mounts = {
            looks.withLock { $0 += 1 }
            return looks.withLock { $0 } == 1 ? table.mounts.withLock { $0 } : []
        }
        await #expect(throws: UploadProblem.NotConnected.self) { _ = try await going.item(at: "Camera/a") }
        try FileManager.default.removeItem(at: root)
        await #expect(throws: UploadProblem.NotConnected.self) { _ = try await share.item(at: "Camera/a") }
    }

    @Test func aShareAlreadyMountedIsNotMountedAgain() async throws {
        let table = Table()
        table.add("smb://me@nas._smb._tcp.local/Media", at: try folder())
        let share = share(table)
        try await share.connect()
        #expect(table.tried.withLock { $0 }.isEmpty)
    }

    @Test func aMissingImportFolderIsSaidWithoutMountingAgain() async throws {
        let table = Table()
        let root = try folder()
        try FileManager.default.moveItem(at: root.appending(path: "Camera"), to: root.appending(path: "Renamed"))
        table.add("smb://me@nas.local/Media", at: root)
        await #expect(throws: MissingImportFolder.self) { try await share(table).connect() }
        #expect(table.tried.withLock { $0 }.isEmpty)
    }

    @Test func aMissingImportFolderIsSaidOnceTheShareIsMounted() async throws {
        let table = Table()
        let root = try folder()
        try FileManager.default.moveItem(at: root.appending(path: "Camera"), to: root.appending(path: "Renamed"))
        let share = share(table, answering: ["nas", "nas.local"]) { table.add("smb://me@\($0)/Media", at: root) }
        await #expect(throws: MissingImportFolder.self) { try await share.connect() }
        #expect(table.tried.withLock { $0 } == ["nas"])
    }

    /// As when the NAS is restarting, or its disk isn't ready: the folder may be there yet.
    @Test(arguments: ["gone", "empty", "empty inside", "unreadable"])
    func aShareThatDoesNotAnswerProperlyIsWaitedFor(how: String) async throws {
        let table = Table()
        let root = try folder()
        let path = root.path(percentEncoded: false)
        switch how {
        case "gone": try FileManager.default.removeItem(at: root)
        case "empty": try FileManager.default.removeItem(at: root.appending(path: "Camera"))
        case "empty inside": break
        default: try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        }
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path) }
        table.add("smb://me@nas.local/Media", at: root)
        await #expect(throws: UploadProblem.NotConnected.self) { try await share(table, importFolder: how == "empty inside" ? "Camera/Imports" : "Camera").connect() }
    }

    /// Away from home, another machine answers at the home address.
    @Test func theNextAddressIsTriedWhenOneFails() async throws {
        let table = Table()
        let own = try folder()
        let share = share(table, answering: ["nas", "nas.local"]) { address in
            if address == "nas" { throw UploadProblem.NotConnected() }
            table.add("smb://me@\(address)/Media", at: own)
        }
        try await share.connect()
        #expect(share.isConnected)
        #expect(table.tried.withLock { $0 } == ["nas", "nas.local"])
    }

    @Test func theMostUsefulProblemIsTheOneGiven() async throws {
        let table = Table()
        let share = share(table, answering: ["nas", "nas.local"]) { address in
            if address == "nas" { throw UploadProblem.NotConnected() }
            throw POSIXError(.EACCES)
        }
        await #expect(throws: POSIXError.self) { try await share.connect() }
        // Nothing was mounted, so nothing can be said of a share that already was.
        table.add("smb://me@other.local/Media", at: try folder())
        await #expect(throws: UploadProblem.NotConnected.self) {
            try await self.share(table) { _ in throw UploadProblem.NotConnected() }.connect()
        }
    }

    /// Away from the NAS, with some other `Media` mounted, there's nothing for the user to fix.
    @Test func aNASOutOfReachIsWaitedFor() async throws {
        let table = Table()
        table.add("smb://me@other.local/Media", at: try folder())
        await #expect(throws: UploadProblem.NotConnected.self) { try await share(table, answering: []).connect() }
    }
}
#endif
