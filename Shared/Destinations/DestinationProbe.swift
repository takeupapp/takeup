// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The connection check's steps for a destination as entered, before it's used: the Mac mounts
/// the share as Finder does, the iPad signs in over SMB with the password typed (or the one
/// saved), a folder is looked at directly, and the sandbox checks its stand-in folder.
final class DestinationProbe: ConnectionCheck.Probe {
    private let destination: Destination
    private let password: String?
    private let testMode: Bool
    /// The server was just entered, so it has to answer itself: the away address answering would
    /// let a typo through. Not when another device already uses it with that away address.
    private let isNewServer: Bool
    /// The address that answered.
    private var address: String?
    /// Where the folder is checked, once signed in.
    private var store: (any NASStore)?
    #if os(iOS)
    private var shares: [NASShare] = []
    #endif

    /// `password` is used in place of the saved one when given. `shared` is the other devices' NAS.
    init(_ destination: Destination, password: String? = nil, testMode: Bool = Sandbox.isTestMode,
         shared: SharedNAS? = try? SharedNASStores.current?.read()) {
        self.destination = destination.trimmed
        self.password = password.flatMap { $0.isEmpty ? nil : $0 }
        self.testMode = testMode
        let server = destination.trimmed.smb.homeAddress
        let isShared = shared?.nas.map {
            $0.isSameServer(as: destination.trimmed) && $0.smb.awayAddress == destination.trimmed.smb.awayAddress
        } ?? false
        isNewServer = !server.isEmpty && server != NAS.settings.homeAddress && !isShared
    }

    private var settings: NASSettings { destination.smb }
    private var share: String { settings.share(testMode: testMode) }
    private var folder: String { destination.importFolder }
    private var place: String { folder.isEmpty ? share : "\(share)/\(folder)" }

    func run(_ step: ConnectionCheck.Step) async throws -> String {
        if destination.kind == .photos { return try await Self.allowPhotos() }
        if destination.kind == .folder {
            guard let place = destination.folder else { throw ConnectionCheck.Failure("Choose a folder.") }
            return try await Self.run(step, on: place)
        }
        if NAS.usesSandboxFolder { return try await runInSandbox(step) }
        switch step {
        case .reach: return try await reach()
        case .signIn: return try await signIn()
        case .openFolder: return try await openFolder()
        case .write:
            guard let store else { throw ConnectionCheck.Failure("Open the folder first.") }
            try await WriteCheck.run(on: store, folder: folder)
            return "Wrote and deleted a test file in \(place)"
        case .space, .allowPhotos: return ""
        }
    }

    /// Asks for access to add to Photos, which is all Takeup asks for. A sandbox never reaches the
    /// library, and Test Mode adds to a folder of its own instead.
    private static func allowPhotos() async throws -> String {
        #if TEST_MODE
        if Sandbox.isTestMode, !TestPhotos.shared.usesRealLibrary { return "Test Mode adds to a folder of its own instead" }
        #endif
        if Sandbox.root != nil || ProcessInfo.isRunningTests { return PhotosLibrary.Unavailable().localizedDescription }
        guard await PhotosLibrary.requestAccess() else { throw ConnectionCheck.Failure(PhotosLibrary.NotAllowed().localizedDescription) }
        return "Takeup may add shots to Photos. It can't see what's there."
    }

    func finish() async {
        store?.disconnect()
    }

    func addresses(on network: WiFi.Network) -> [String] {
        isNewServer ? [settings.homeAddress] : settings.addresses(on: network)
    }

    private func reach() async throws -> String {
        let addresses = addresses(on: await WiFi.current())
        guard !addresses.isEmpty else { throw ConnectionCheck.Failure("Enter the NAS's address.") }
        for address in addresses where await NAS.isReachable(address) {
            self.address = address
            return "\(address) answers"
        }
        let tried = addresses.formatted(.list(type: .or))
        throw ConnectionCheck.Failure("Nothing answers at \(tried). Check the address, that the NAS is on, and that this \(Device.name) is on the same network or connected to its VPN.")
    }

    #if os(iOS)
    private func signIn() async throws -> String {
        guard let address else { throw ConnectionCheck.Failure("Reach the server first.") }
        guard !settings.user.isEmpty else { throw ConnectionCheck.Failure("Enter the user name you sign in to the NAS with.") }
        guard let password = password ?? NASPasswords.device.password(for: settings, replacing: NAS.settings) else { throw ConnectionCheck.Failure("Enter the password for \(settings.user).") }
        do {
            shares = try await SMBShares.list(host: address, user: settings.user, password: password)
        } catch is SMBNAS.SignInFailed {
            throw ConnectionCheck.Failure(Self.signInRefused(at: address, user: settings.user))
        } catch is UploadProblem.NotConnected {
            throw ConnectionCheck.Failure("\(address) stopped answering. Try again.")
        } catch {
            throw ConnectionCheck.Failure(Self.noSMB(at: address, to: "sign in"))
        }
        store = SMBNAS(addresses: { [address] }, share: share, user: settings.user, password: password)
        return "Signed in as \(settings.user)"
    }

    private func openFolder() async throws -> String {
        guard let store else { throw ConnectionCheck.Failure("Sign in first.") }
        // A share can be hidden from the list and still open.
        if !shares.contains(where: { $0.name.caseInsensitiveCompare(share) == .orderedSame }), await (try? store.connect()) == nil {
            throw Self.noShare(named: share, offered: shares.map(\.name), user: settings.user)
        }
        try await checkFolder(in: store)
        return "Opened \(place)"
    }
    #else
    private func signIn() async throws -> String {
        guard let address else { throw ConnectionCheck.Failure("Reach the server first.") }
        let mounted = NAS.mountedShare(settings, testMode: testMode, at: isNewServer ? address : nil)
        do {
            try await mounted.connect()
        } catch let other as MountedShare.OtherServer {
            throw ConnectionCheck.Failure(other.localizedDescription, logged: "The share of that name connected to this Mac is from another server.")
        } catch {
            throw ConnectionCheck.Failure("The Mac couldn't connect to “\(share)”. Check the share's name, and the user name and password when the Mac asks for them.")
        }
        store = mounted
        return "Connected to \(share)"
    }

    private func openFolder() async throws -> String {
        guard let store else { throw ConnectionCheck.Failure("Sign in first.") }
        try await checkFolder(in: store)
        return "Opened \(place)"
    }
    #endif

    static func signInRefused(at address: String, user: String) -> String {
        "\(address) didn't accept the user name and password. Check them, and that \(user) may use SMB (file sharing) on the NAS. Takeup needs SMB 2 or later, and can't sign in as a guest."
    }

    /// When the server answers and the sign-in fails some other way than a refusal, as with one that
    /// speaks only SMB 1 or takes only guests, which can't be told from other failures.
    static func noSMB(at address: String, to act: String) -> String {
        "\(address) answers, but Takeup couldn't \(act). It needs SMB 2 or later turned on there, and a user with a password."
    }

    static func noShare(named share: String, offered: [String], user: String) -> ConnectionCheck.Failure {
        let missing = "There's no share named “\(share)” on the NAS."
        let names = offered.isEmpty ? "none to \(user)" : offered.formatted(.list(type: .and))
        return ConnectionCheck.Failure("\(missing) It offers \(names).", logged: "\(missing) It offers \(offered.count).")
    }

    private func checkFolder(in store: any NASStore) async throws {
        guard !folder.isEmpty else { return }
        let item: NASItem?
        do {
            item = try await store.item(at: folder)
        } catch {
            throw ConnectionCheck.Failure("Couldn't open \(place): \(error.localizedDescription)")
        }
        guard let item else {
            throw ConnectionCheck.Failure(MissingImportFolder.message(folder: folder, share: share))
        }
        guard item.isDirectory else { throw ConnectionCheck.Failure("“\(folder)” in \(share) is a file, not a folder.") }
    }

    /// Off the main actor, as a drive spinning up can take many seconds to answer.
    @concurrent
    nonisolated private static func run(_ step: ConnectionCheck.Step, on place: FolderPlace) async throws -> String {
        let store = FolderStore(place: place)
        guard store.isConnected, let url = store.fileURL(of: "") else {
            throw ConnectionCheck.Failure(place.storage == .drive
                ? "\(place.name) isn't plugged in, or is another drive of the same name. Plug it in and try again, or choose another folder."
                : "\(place.place) isn't there any more. Choose it again, or choose another folder.")
        }
        switch step {
        case .reach, .signIn, .allowPhotos: return ""
        case .openFolder:
            if let refusal = FolderPlace.refusal(for: url, card: nil) { throw ConnectionCheck.Failure(refusal.localizedDescription) }
            _ = try await store.contents(of: "")
            return "Opened \(place.place)"
        case .write:
            try await WriteCheck.run(in: url, isNAS: false)
            return "Wrote and deleted a test file in \(place.place)"
        case .space:
            guard let room = store.room else { throw ConnectionCheck.Failure("Couldn't find out how much space \(place.phrase) has.") }
            let free = room.free.formatted(.byteCount(style: .file))
            guard room.free > 100_000_000 else { throw ConnectionCheck.Failure("There's no room there: only \(free) is free.") }
            guard let limit = room.largestFile else { return "\(free) free" }
            return "\(free) free. This drive's format can't hold files over \(limit.formatted(.byteCount(style: .binary))), as long clips can be."
        }
    }

    /// The sandbox's stand-in folder needs no server or sign-in.
    private func runInSandbox(_ step: ConnectionCheck.Step) async throws -> String {
        let store = store ?? NAS.standIn(for: destination)
        self.store = store
        switch step {
        case .reach, .signIn, .space, .allowPhotos: return "The sandbox's own folder"
        case .openFolder:
            try await checkFolder(in: store)
            return "Opened \(place)"
        case .write:
            try await WriteCheck.run(on: store, folder: folder)
            return "Wrote and deleted a test file in \(place)"
        }
    }
}
