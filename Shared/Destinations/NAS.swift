import Foundation
import Network
import Synchronization

/// Where imports go now (see `Destinations`), and how this device reaches it.
nonisolated enum NAS {
    static var live: LiveDestination { perPlace.value }

    /// Sample shots have their own, which reaches only their folder, whatever it's asked for and
    /// whether or not they're still on. The other never reaches that folder.
    private static let perPlace = PerPlace {
        guard let visit = SampleShots.visit else {
            return LiveDestination(Destination.saved(), testMode: Sandbox.isTestMode, makeStore: makeLaunchStore)
        }
        return LiveDestination(Destination.saved(), testMode: false) { sampleStore(for: $0, in: visit) }
    }

    private static func sampleStore(for destination: Destination, in visit: SampleShots.Visit) -> any NASStore {
        MountedNAS(root: visit.nas, importFolder: destination.importFolder)
    }

    static var destination: Destination { live.current.destination }
    static var settings: NASSettings { destination.smb }

    /// The share in use: Test Mode's own, or the real one.
    static var share: String { settings.share(testMode: Sandbox.isTestMode) }
    /// Where imported shots go, relative to the share.
    static var importFolder: String { destination.importFolder }

    /// The sandbox and sample shots stand in for the NAS with a folder; Test Mode uses a real share.
    static var usesSandboxFolder: Bool { SampleShots.isOn || launchedWithSandboxFolder }
    private static var launchedWithSandboxFolder: Bool { Sandbox.folder != nil }

    /// How this device reaches the destination in use.
    static var store: any NASStore { live.current.store }

    /// `destination` with the store that reaches it, or the one in use when that's nil.
    static func target(for destination: Destination?) -> Target { live.target(for: destination) }

    /// A destination with the store that reaches it, taken together so that one piece of work
    /// never mixes two destinations.
    struct Target: Sendable {
        let destination: Destination
        /// `Destination.key(testMode:)`.
        let key: String
        let store: any NASStore
    }

    /// How this device reaches `destination`.
    static func makeStore(for destination: Destination) -> any NASStore {
        if let visit = SampleShots.visit { return sampleStore(for: destination, in: visit) }
        return makeLaunchStore(for: destination)
    }

    /// The same outside sample shots.
    private static func makeLaunchStore(for destination: Destination) -> any NASStore {
        // A folder chosen in the sandbox is used as it is, so choosing one can be tried there.
        guard launchedWithSandboxFolder, destination.kind == .smb else { return makeStore(for: destination, testMode: Sandbox.launchedInTestMode) }
        return inTestMode(sandboxStore(for: destination), destination, testMode: Sandbox.launchedInTestMode)
    }

    /// What stands in for the NAS `destination` in the sandbox, as it is outside Test Mode.
    static func standIn(for destination: Destination) -> any NASStore {
        if let visit = SampleShots.visit { return sampleStore(for: destination, in: visit) }
        return sandboxStore(for: destination)
    }

    /// Whether or not sample shots are on.
    private static func sandboxStore(for destination: Destination) -> any NASStore {
        guard let sandbox = Sandbox.folder, destination.kind == .smb else { return makeStore(for: destination, testMode: false) }
        #if os(iOS) && TEST_MODE
        // `host:port` of a throwaway SMB server, to try the iPad's SMB code against in the sandbox.
        if let server = ProcessInfo.processInfo.environment["TAKEUP_TEST_SMB"] {
            let passwords = NASPasswords.device
            return SMBNAS(addresses: { [server] }, share: destination.smb.share(testMode: false), user: "test", importFolder: destination.importFolder,
                          savedPassword: { passwords.password(for: destination.smb) })
        }
        #endif
        let share = destination.smb.share(testMode: Sandbox.launchedInTestMode) == destination.smb.share ? "NAS" : "NAS Test Share"
        return MountedNAS(root: sandbox.appending(path: share, directoryHint: .isDirectory), importFolder: destination.importFolder)
    }

    private static func inTestMode(_ store: any NASStore, _ destination: Destination, testMode: Bool) -> any NASStore {
        #if TEST_MODE
        // Test Mode's imports go to its own stand-in for Photos (`TestPhotos`) instead.
        guard testMode, !(store is PhotosStore) else { return store }
        // What can't be cleaned up after isn't written to.
        guard let store = store as? any TestFilesStore else { return UnsetNAS() }
        return TestStore(store, for: destination)
        #else
        return store
        #endif
    }

    /// The same outside the sandbox.
    static func makeStore(for destination: Destination, testMode: Bool, passwords: NASPasswords = .device) -> any NASStore {
        inTestMode(makeRealStore(for: destination, testMode: testMode, passwords: passwords), destination, testMode: testMode)
    }

    private static func makeRealStore(for destination: Destination, testMode: Bool, passwords: NASPasswords) -> any NASStore {
        if destination.kind == .folder {
            guard let place = destination.folder else { return UnsetNAS() }
            return FolderStore(place: place)
        }
        if destination.kind == .photos { return PhotosStore(testMode: testMode) }
        let settings = destination.smb
        let share = settings.share(testMode: testMode)
        guard !share.trimmingCharacters(in: .whitespaces).isEmpty else { return UnsetNAS() }
        #if os(macOS)
        return mountedShare(settings, testMode: testMode, importFolder: destination.importFolder)
        #else
        return SMBNAS(addresses: { settings.addresses(on: await WiFi.current()) }, share: share, user: settings.user, importFolder: settings.trimmed.importFolder,
                      savedPassword: { passwords.password(for: settings) })
        #endif
    }

    #if os(macOS)
    /// The share as this Mac mounts it. With `address`, only as that server's: while a server is being
    /// entered, the away address must not stand in for it.
    static func mountedShare(_ settings: NASSettings, testMode: Bool, importFolder: String = "", at address: String? = nil) -> MountedShare {
        let settings = settings.trimmed
        return MountedShare(
            share: settings.share(testMode: testMode),
            addresses: address.map { [$0] } ?? [settings.homeAddress, settings.awayAddress].filter { !$0.isEmpty },
            user: settings.user, importFolder: importFolder,
            addressesToTry: { if let address { [address] } else { settings.addresses(on: await WiFi.current()) } },
            mount: {
                try await MountedNAS.mount(settings.shareURL(address: $0, testMode: testMode), user: settings.user,
                                           sharedPassword: SharedNAS.password(for: settings))
            }
        )
    }
    #endif

    /// e.g. `Camera/2026/11`.
    static func importFolder(for date: Date, calendar: Calendar = .filing) -> String {
        destination.importFolder(for: date, calendar: calendar)
    }

    static var isConnected: Bool { store.isConnected }

    /// How long an upload may go without moving any data, or one SMB request take, before it's
    /// given up on and retried. Each 4 MB chunk normally takes well under a second; during a
    /// backup on the NAS, folder listings were measured taking 16–23 s.
    static let stallLimit: Duration = .seconds(60)

    /// Whether `address` (optionally with a port) answers on the SMB port, so connecting won't sit
    /// waiting on a NAS that isn't there (away from home, say).
    static func isReachable(_ address: String) async -> Bool {
        // `host(percentEncoded: false)` is in punycode, which Bonjour names aren't.
        guard let url = SMBMount.Server.url(address: address), let host = url.host()?.removingPercentEncoding,
              let port = UInt16(exactly: url.port ?? 445).flatMap(NWEndpoint.Port.init(rawValue:))
        else { return false }
        let connection = NWConnection(host: .init(host), port: port, using: .tcp)
        let answered = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let once = ResumeOnce(continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: once.resume(returning: true)
                case .failed, .cancelled, .waiting: once.resume(returning: false)
                default: break
                }
            }
            connection.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 4) { once.resume(returning: false) }
        }
        connection.cancel()
        return answered
    }
}

/// The destination in use and the store reaching it, readable from any thread, as uploads and
/// the NAS index work away from the main actor. `Destinations` changes it.
nonisolated final class LiveDestination: Sendable {
    private struct State {
        var current: NAS.Target
        /// Stores for other destinations that imports were headed to, by key.
        var others: [String: any NASStore] = [:]
    }

    private let state: Mutex<State>
    private let testMode: Bool
    private let makeStore: @Sendable (Destination) -> any NASStore

    init(_ destination: Destination, testMode: Bool, makeStore: @escaping @Sendable (Destination) -> any NASStore) {
        self.testMode = testMode
        self.makeStore = makeStore
        state = Mutex(State(current: NAS.Target(destination: destination, key: destination.key(testMode: testMode), store: makeStore(destination))))
    }

    var current: NAS.Target { state.withLock { $0.current } }

    func set(_ destination: Destination) {
        let target = NAS.Target(destination: destination, key: destination.key(testMode: testMode), store: makeStore(destination))
        state.withLock { state in
            let old = state.current
            // Imports still uploading to the old place keep its connection.
            if old.key != target.key { state.others[old.key] = old.store }
            state.others[target.key] = nil
            state.current = target
        }
    }

    /// The destination in use stands in for one recorded before destinations were. A recorded
    /// destination at the same place as the one in use is reached as that one is now, so a
    /// corrected address or user also reaches imports already headed there.
    func target(for destination: Destination?) -> NAS.Target {
        guard let destination else { return current }
        let key = destination.key(testMode: testMode)
        return state.withLock { state in
            if key == state.current.key { return state.current }
            if let store = state.others[key] { return NAS.Target(destination: destination, key: key, store: store) }
            let store = makeStore(destination)
            state.others[key] = store
            return NAS.Target(destination: destination, key: key, store: store)
        }
    }
}
