// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(iOS)
import Foundation
import Synchronization
import Testing
@testable import Takeup

/// With made-up answers; nothing is connected to.
struct SMBSignInTests {
    nonisolated private final class Servers: Sendable {
        /// What signing in at each address throws, by address; nil lets it in.
        let refusals: Mutex<[String: POSIXErrorCode]>
        let tried = Mutex<[String]>([])
        let isClosed = Mutex(false)
        let echoes = Mutex(0)
        /// What's at the top of the share, by address.
        let folders = Mutex<[String: [String]]>([:])

        init(_ refusals: [String: POSIXErrorCode] = [:]) { self.refusals = Mutex(refusals) }

        func nas(importFolder: String = "", savedPassword: @escaping @Sendable () -> String? = { "secret" }) -> SMBNAS {
            SMBNAS(addresses: { ["home", "away"] }, share: "Media", user: "me", importFolder: importFolder, savedPassword: savedPassword, network: .init(
                isReachable: { _ in true },
                signIn: { _, _, address in
                    self.tried.withLock { $0.append(address) }
                    if let code = self.refusals.withLock({ $0[address] }) { throw POSIXError(code) }
                    self.isClosed.withLock { $0 = false }
                },
                echo: { _ in
                    self.echoes.withLock { $0 += 1 }
                    if self.isClosed.withLock({ $0 }) { throw POSIXError(.EPERM) }
                },
                hasFolder: { _, folder, address in self.folders.withLock { $0[address]?.contains(folder) == true } },
                names: { _, _, address in self.folders.withLock { $0[address] ?? [] } }
            ))
        }
    }

    private func problem(_ refusals: [String: POSIXErrorCode]) async -> (any Error)? {
        do {
            try await Servers(refusals).nas().connect()
            return nil
        } catch {
            return error
        }
    }

    /// Away from home, another machine answers at the home address.
    @Test(arguments: [POSIXErrorCode.EPERM, .ECONNREFUSED, .ENOENT, .ECONNRESET, .ETIMEDOUT])
    func theNextAddressIsTriedWhenOneFails(code: POSIXErrorCode) async throws {
        let servers = Servers(["home": code])
        let nas = servers.nas()
        try await nas.connect()
        #expect(nas.isConnected)
        #expect(servers.tried.withLock { $0 } == ["home", "away"])
    }

    @Test func aRefusedPasswordIsSaidBeforeAnythingElse() async {
        #expect(await problem(["home": .ECONNREFUSED, "away": .ETIMEDOUT]) is SMBNAS.SignInFailed)
        #expect(await problem(["home": .ETIMEDOUT, "away": .ECONNREFUSED]) is SMBNAS.SignInFailed)
        #expect(await problem(["home": .ENOENT, "away": .EACCES]) is SMBNAS.SignInFailed)
    }

    @Test func onlyARefusalIsCalledOne() async {
        #expect(await problem(["home": .ECONNRESET, "away": .ENETRESET]) is UploadProblem.NotConnected)
        #expect(await problem(["home": .ENOENT, "away": .ECONNRESET]) is SMBNAS.CouldNotOpen)
    }

    /// As after the iPad sleeps.
    @Test func aConnectionClosedWhileIdleIsMadeAgain() async throws {
        let servers = Servers()
        let nas = servers.nas()
        try await nas.connect()
        servers.isClosed.withLock { $0 = true }
        await nas.connectForReading()
        #expect(nas.isConnected)
        #expect(servers.tried.withLock { $0 } == ["home", "home"])
    }

    @Test func aConnectionThatAnswersIsKept() async throws {
        let servers = Servers()
        let nas = servers.nas()
        try await nas.connect()
        try await nas.connect()
        #expect(servers.tried.withLock { $0 } == ["home"])
        // Asked when work begins, and not again for each request in it.
        _ = try await nas.perform { _ in true }
        #expect(servers.echoes.withLock { $0 } == 1)
    }

    @Test func aShareTheNASDroppedIsSignedInToAgain() async throws {
        let servers = Servers()
        let nas = servers.nas()
        try await nas.connect()
        await #expect(throws: POSIXError.self) { try await nas.perform { _ in throw POSIXError(.ENETRESET) } }
        #expect(!nas.isConnected)
        _ = try await nas.perform { _ in true }
        #expect(servers.tried.withLock { $0 } == ["home", "home"])
    }

    @Test func aNASThatHasGoneIsNotConnected() async throws {
        let servers = Servers()
        let nas = servers.nas()
        try await nas.connect()
        servers.isClosed.withLock { $0 = true }
        servers.refusals.withLock { $0 = ["home": .ETIMEDOUT, "away": .ETIMEDOUT] }
        await #expect(throws: UploadProblem.NotConnected.self) { try await nas.connect() }
        #expect(!nas.isConnected)
    }

    @Test func partialCopiesAreRemovedOnceTheNASIsBack() async {
        let leftovers = Leftovers<String>(lostConnection: SMBNAS.lostConnection)
        var removed: [String] = []
        leftovers.add("Camera/.a.MOV.1.part")
        await leftovers.remove { _ in throw POSIXError(.ETIMEDOUT) }
        leftovers.add("Camera/.a.MOV.2.part")
        await leftovers.remove { path in
            removed.append(path)
            if path.contains(".1.") { throw POSIXError(.ENOENT) }
        }
        #expect(removed == ["Camera/.a.MOV.1.part", "Camera/.a.MOV.2.part"])
        leftovers.add("Camera/.b.MOV.1.part")
        leftovers.add("Camera/.b.MOV.2.part")
        await leftovers.remove { path in if path.contains(".1.") { throw POSIXError(.ETXTBSY) } }
        removed = []
        await leftovers.remove { removed.append($0) }
        #expect(removed == ["Camera/.b.MOV.1.part"])
        await leftovers.remove { path in Issue.record("\(path) was already removed") }
    }

    /// Some NASes block a device after a few wrong passwords, and uploads keep trying.
    @Test(arguments: [POSIXErrorCode.EPERM, .ECONNREFUSED, .EACCES])
    func aRefusedPasswordIsNotSentAgainByItself(code: POSIXErrorCode) async throws {
        let servers = Servers(["home": code, "away": code])
        let nas = servers.nas()
        for _ in 0..<3 { await #expect(throws: SMBNAS.SignInFailed.self) { try await nas.connect() } }
        #expect(servers.tried.withLock { $0 } == ["home", "away"])

        // As Connect does.
        nas.disconnect()
        servers.refusals.withLock { $0 = [:] }
        try await nas.connect()
        #expect(nas.isConnected)
    }

    @Test func aNewPasswordIsTriedAtOnce() async throws {
        let servers = Servers(["home": .ECONNREFUSED, "away": .ECONNREFUSED])
        let password = Mutex("old")
        let nas = servers.nas(savedPassword: { password.withLock { $0 } })
        await #expect(throws: SMBNAS.SignInFailed.self) { try await nas.connect() }
        password.withLock { $0 = "new" }
        servers.refusals.withLock { $0 = [:] }
        try await nas.connect()
        #expect(nas.isConnected)
    }

    @Test func aNASThatDidNotAnswerIsTriedEveryTime() async {
        let servers = Servers(["home": .ETIMEDOUT, "away": .ENOENT])
        let nas = servers.nas()
        for _ in 0..<2 { await #expect(throws: (any Error).self) { try await nas.connect() } }
        #expect(servers.tried.withLock { $0 } == ["home", "away", "home", "away"])
    }

    /// Another machine can have a share of the same name and let anyone in.
    @Test func aServerWithoutTheImportFolderIsNotTheNAS() async throws {
        let servers = Servers()
        servers.folders.withLock { $0 = ["home": ["Theirs"], "away": ["Camera"]] }
        let nas = servers.nas(importFolder: "Camera")
        try await nas.connect()
        #expect(nas.isConnected)
        #expect(servers.tried.withLock { $0 } == ["home", "away"])
    }

    @Test func aMissingImportFolderIsSaid() async {
        let servers = Servers()
        servers.folders.withLock { $0 = ["home": ["Renamed"], "away": ["Renamed"]] }
        let nas = servers.nas(importFolder: "Camera")
        await #expect(throws: MissingImportFolder.self) { try await nas.connect() }
        #expect(!nas.isConnected)
        // Its disk may not be ready.
        servers.folders.withLock { $0 = [:] }
        await #expect(throws: UploadProblem.NotConnected.self) { try await nas.connect() }
    }

    @Test func theWholeShareNeedsNoFolder() async throws {
        let nas = Servers().nas()
        try await nas.connect()
        #expect(nas.isConnected)
    }

    @Test func onlyFoldersInTheImportFolderAreMade() {
        func mayMake(_ folder: String, _ importFolder: String = "Photos/Imports") -> Bool { SMBNAS.mayMake(folder, importFolder: importFolder) }
        #expect(!mayMake("Photos"))
        #expect(!mayMake("photos/imports"))
        #expect(mayMake("Photos/Imports/2026"))
        #expect(mayMake("Photos/Imports/2026/11"))
        #expect(mayMake("2026", ""))
    }

    /// A share that's gone gives the error of a file that isn't there, which says nothing of the file.
    @Test func aShareThatIsGoneIsNotAMissingFile() async {
        let nas = Servers(["home": .ENOENT, "away": .ENOENT]).nas()
        await #expect(throws: SMBNAS.CouldNotOpen.self) { _ = try await nas.item(at: "Camera/a.RAF") }
    }
}
#endif
