// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Observation

/// Setting up a destination the first time, a step at a time. Nothing is saved until the last
/// step's check passes: the destination, and on the iPad the password, are kept only then.
@Observable
final class OnboardingFlow {
    enum Step: Hashable {
        case welcome, kind, server, signIn, share, folder, chooseFolder, check

        /// The filing and the card's fate have defaults most people keep, so the check step shows
        /// them to change rather than each taking a step.
        static func steps(for kind: Destination.Kind) -> [Step] {
            switch kind {
            case .smb: [.welcome, .kind, .server, .signIn, .share, .folder, .check]
            case .folder: [.welcome, .kind, .chooseFolder, .check]
            case .photos: [.welcome, .kind, .check]
            }
        }
    }

    let destinations: Destinations
    let sync: NASSync?
    /// The NAS from another device being set up here, which leaves only the check and erasing.
    private(set) var using: SharedNAS?
    /// Another device's NAS was offered and turned down.
    private var declinedShared = false
    /// The NAS refused the password. Kept once true, as typing another clears the check.
    private var wasRefused = false
    /// Steps shown after Welcome, as a navigation path.
    var path: [Step] = []
    var draft: Destination {
        didSet { if Self.checkedPart(draft) != Self.checkedPart(oldValue) { check.reset() } }
    }
    var password = "" {
        didSet { check.reset() }
    }
    let browser = NASBrowser()
    let check = ConnectionCheck()

    /// The shares to choose from, once signed in.
    var shares: [NASShare] = []
    private(set) var isSigningIn = false
    private(set) var signInProblem: String?
    /// What the last check was of, so nothing else is applied on the strength of it.
    private var checked: (draft: Destination, password: String)?

    /// Whether what's entered now has passed the check.
    var isChecked: Bool { check.passed && checked?.draft == Self.checkedPart(draft) && checked?.password == password }

    /// What the check depends on: how shots are filed doesn't change whether they can be written,
    /// so it can still be chosen once the check has passed.
    private static func checkedPart(_ destination: Destination) -> Destination {
        var destination = destination.trimmed
        destination.layout = .standard
        return destination
    }

    /// Why the destination couldn't be applied after the check passed.
    private(set) var refusal: String?

    @ObservationIgnored private let testMode: Bool

    init(destinations: Destinations, sync: NASSync? = nil, testMode: Bool = Sandbox.isTestMode) {
        self.destinations = destinations
        self.sync = sync
        self.testMode = testMode
        draft = destinations.current
    }

    var settings: NASSettings { draft.smb.trimmed }
    var address: String { settings.homeAddress }

    /// Does nothing once another step is on screen, as after a second tap, or Back while signing in.
    func next(after step: Step) {
        guard step == path.last ?? .welcome else { return }
        let steps = Step.steps(for: draft.kind)
        guard let index = steps.firstIndex(of: step), index + 1 < steps.count else { return }
        var following = steps[index + 1]
        // Nothing to choose, as when the Mac's own sign-in window was just used to pick it.
        if following == .share, shares.count == 1 {
            choose(shares[0])
            following = .folder
        }
        path.append(following)
    }

    /// Goes straight to the check with another device's NAS.
    func use(_ shared: SharedNAS) {
        guard let nas = shared.nas else { return }
        using = shared
        wasRefused = false
        declinedShared = false
        draft = destinations.current.adopting(nas)
        password = shared.password ?? ""
        path = [.check]
    }

    /// Sets something up by hand, whether or not another device's NAS was on offer.
    func setUpByHand() {
        if using != nil {
            using = nil
            draft = destinations.current
            password = ""
        }
        declinedShared = sync?.shared?.nas != nil
        next(after: .welcome)
    }

    /// The iPad signs in itself, and no other device knew the password or the NAS refused it.
    var asksForPassword: Bool {
        guard NASPasswords.areKept, let using else { return false }
        return wasRefused || asksForUser || using.password == nil
    }

    /// The Mac can do without a user name, so the NAS may have been shared without one.
    var asksForUser: Bool { NASPasswords.areKept && using?.nas?.smb.user.isEmpty == true }

    /// Whether there's enough to check with.
    var canCheck: Bool { (!asksForUser || !settings.user.isEmpty) && (!asksForPassword || !password.isEmpty) }

    func choose(_ kind: Destination.Kind) {
        guard kind != draft.kind else { return }
        draft.kind = kind
        // Named after the NAS, if at all.
        draft.name = ""
    }

    /// A server found on the network, as the one to use, once its address is known.
    func choose(_ server: NASBrowser.Server) {
        guard let host = server.host else { return }
        draft.smb.homeAddress = host
    }

    /// Calls the destination by its server's own name; one typed in has none.
    func nameAfterServer() {
        draft.name = browser.servers.first { $0.host == address }?.name ?? ""
    }

    func choose(_ share: NASShare) {
        draft.smb.share = share.name
    }

    /// Where shots go inside the share, suggested before one is chosen.
    var suggestedFolder: String {
        settings.share.caseInsensitiveCompare("Photos") == .orderedSame ? "Imports" : "Photos/Imports"
    }

    // MARK: Signing in

    /// Signs in to the server and finds its shares: over SMB on the iPad, and on the Mac by
    /// mounting the server as Finder does, which asks for the password and a share itself.
    func signIn() async -> Bool {
        isSigningIn = true
        defer { isSigningIn = false }
        signInProblem = nil
        if NAS.usesSandboxFolder {
            shares = [NASShare(name: "Sandbox", comment: "")]
            return true
        }
        guard await NAS.isReachable(address) else {
            signInProblem = "Nothing answers at \(address). Check the address, and that the NAS is on."
            return false
        }
        #if os(iOS)
        do {
            shares = try await SMBShares.list(host: address, user: settings.user, password: password)
            if shares.isEmpty { signInProblem = "\(address) offers no shares to \(settings.user)." }
            return !shares.isEmpty
        } catch is SMBNAS.SignInFailed {
            signInProblem = DestinationProbe.signInRefused(at: address, user: settings.user)
        } catch {
            signInProblem = "\(address) answers, but Takeup couldn't list its shares. Check that SMB (file sharing) is turned on there, then try again."
        }
        return false
        #else
        try? await MountedNAS.mount(settings.serverURL(address: address))
        let mounted = SMBMount.current().filter { $0.isFrom(address) && !$0.share.isEmpty }
        if let user = mounted.compactMap({ $0.remote.user(percentEncoded: false) }).first { draft.smb.user = user }
        shares = mounted.map { NASShare(name: $0.share, comment: "") }
        if shares.isEmpty { signInProblem = "No share from \(address) is connected. Sign in and choose a share in the window the Mac shows, then try again." }
        return !shares.isEmpty
        #endif
    }

    // MARK: The folder

    /// Reaches the chosen share with what's been entered, for browsing its folders.
    func makeStore() -> any NASStore {
        if NAS.usesSandboxFolder { return NAS.standIn(for: draft.trimmed) }
        #if os(iOS)
        let address = address
        return SMBNAS(addresses: { [address] }, share: settings.share, user: settings.user, password: password)
        #else
        return NAS.mountedShare(settings, testMode: false, at: address)
        #endif
    }

    // MARK: Finishing

    /// Checks the destination as entered, as Settings' Connect does.
    func runCheck() async {
        guard !check.isRunning else { return }
        refusal = nil
        checked = (Self.checkedPart(draft), password)
        await check.run(DestinationProbe(draft, password: password, testMode: testMode), for: draft.kind)
        if check.failedToSignIn { wasRefused = true }
    }

    /// Makes the checked destination the one in use and keeps the password. True when done.
    func finish() -> Bool {
        guard isChecked else { return false }
        if declinedShared, let nas = sync?.shared?.nas, draft.kind == .smb, draft.trimmed.landsElsewhere(than: nas) { sync?.keepOwn() }
        let passwords = destinations.passwords, previous = passwords.own(draft.smb)
        let isNew = draft.kind == .smb && !password.isEmpty
        if isNew { passwords.save(password, for: draft.smb) }
        do {
            try destinations.apply(draft, checked: true)
            if isNew { passwords.replace(previous, with: password, like: draft.smb) }
            ActivityLog.note("settings", "Set up \(draft.trimmed.summary)")
            return true
        } catch {
            if isNew { passwords.save(previous, for: draft.smb) }
            refusal = error.localizedDescription
            return false
        }
    }
}

/// Making folders on the NAS, as when choosing where imports go.
nonisolated enum NASFolders {
    /// Makes `path` and any folders above it that are missing, off the main actor, as a mounted share
    /// can stop answering.
    @concurrent
    static func make(_ path: String, in store: any NASStore) async throws {
        if let url = store.fileURL(of: path) {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return
        }
        #if os(iOS)
        if let smb = store as? SMBNAS {
            var made = ""
            for component in path.split(separator: "/") {
                made = made.isEmpty ? String(component) : "\(made)/\(component)"
                let folder = made
                if try await smb.item(at: folder) != nil { continue }
                try await smb.perform { try await $0.createDirectory(atPath: folder) }
            }
            return
        }
        #endif
        preconditionFailure("Can't make folders in \(type(of: store))")
    }
}
