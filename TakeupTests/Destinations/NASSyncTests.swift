// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization
import Testing
@testable import Takeup

/// iCloud Keychain as one person's devices see it, or one that can't be read.
private nonisolated final class FakeCloud: SharedNASStore, @unchecked Sendable {
    var item: SharedNAS?
    var problem: SharedNASError?
    private(set) var writes = 0

    func read() throws -> SharedNAS? {
        if let problem { throw problem }
        return item
    }

    func write(_ shared: SharedNAS) throws {
        if let problem { throw problem }
        item = shared
        writes += 1
    }
}

/// One whose answer to a read off the main thread comes late, as what was there when it was asked.
private nonisolated final class SlowCloud: SharedNASStore {
    private let item = Mutex<SharedNAS?>(nil)
    private let waiting = Mutex(0)
    private let answer = DispatchSemaphore(value: 0)

    var isAsked: Bool { waiting.withLock { $0 > 0 } }
    func letAnswer() { answer.signal() }

    func read() throws -> SharedNAS? {
        let found = item.withLock { $0 }
        guard !Thread.isMainThread else { return found }
        waiting.withLock { $0 += 1 }
        answer.wait()
        return found
    }

    func write(_ shared: SharedNAS) throws {
        item.withLock { $0 = shared }
    }
}

private final class Probe: ConnectionCheck.Probe {
    let failing: ConnectionCheck.Step?
    init(failing: ConnectionCheck.Step? = nil) { self.failing = failing }
    func run(_ step: ConnectionCheck.Step) async throws -> String {
        if step == failing { throw ConnectionCheck.Failure("No") }
        return "Yes"
    }
    func finish() async {}
}

/// One device with Takeup on it, wired up as `AppModel` does.
@MainActor
private final class TestDevice {
    let cloud: FakeCloud
    let defaults: UserDefaults
    let destinations: Destinations
    let sync: NASSync
    var password: String? {
        get { destinations.passwords.password(for: nas.smb) }
        set { destinations.passwords.save(newValue, for: nas.smb) }
    }
    var isImporting = false

    /// `keepsPassword` as the iPad does, and the Mac doesn't.
    init(_ destination: Destination, cloud: FakeCloud, password: String? = nil, keepsPassword: Bool = true, defaults: UserDefaults? = nil) throws {
        self.cloud = cloud
        let defaults = try defaults ?? .forTesting()
        self.defaults = defaults
        let live = LiveDestination(destination, testMode: false) { _ in
            MountedNAS(root: URL.testFolder.appending(path: "nas-\(UUID().uuidString)"))
        }
        destinations = Destinations(live: live, defaults: defaults, passwords: keepsPassword ? .forTesting() : .none)
        sync = NASSync(destinations: destinations, store: cloud, defaults: defaults)
        if let password { self.password = password }
        destinations.isImporting = { [self] in isImporting }
        destinations.onChange = { [self] _ in sync.refresh(edited: true) }
    }

    var nas: Destination { destinations.current }

    func change(_ change: (inout Destination) -> Void) throws {
        var new = nas
        change(&new)
        try destinations.apply(new)
    }

    func review(_ shared: SharedNAS, failing: ConnectionCheck.Step? = nil, passwordsAreKept: Bool = true) -> SharedNASReview {
        SharedNASReview(shared, sync: sync, passwordsAreKept: passwordsAreKept) { _, _ in Probe(failing: failing) }
    }
}

@MainActor
struct NASSyncTests {
    private let cloud = FakeCloud()

    private func nas(share: String = "Photos", user: String = "anna") -> Destination {
        var settings = NASSettings()
        settings.homeAddress = "nas.local"
        settings.share = share
        settings.user = user
        settings.importFolder = "Imports"
        return Destination(name: "Synology", smb: settings)
    }

    private func folder() throws -> (FolderPlace, URL) {
        let root = URL.testFolder.appending(path: "drive-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (try FolderPlace(choosing: root, card: nil), root)
    }

    /// Two devices that already share a NAS.
    private func pair() throws -> (TestDevice, TestDevice) {
        let first = try TestDevice(nas(), cloud: cloud, password: "secret")
        first.sync.refresh()
        let second = try TestDevice(nas(), cloud: cloud, password: "secret")
        second.sync.refresh()
        return (first, second)
    }

    // MARK: Sharing

    @Test func theFirstDeviceSharesItsNASAndPassword() throws {
        var own = nas()
        own.smb.testShare = "Test"
        let (place, root) = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        own.folder = place
        let device = try TestDevice(own, cloud: cloud, password: "secret")
        device.sync.refresh()
        #expect(cloud.item?.nas == nas())
        #expect(cloud.item?.password == "secret")
        device.sync.refresh()
        #expect(cloud.writes == 1)
    }

    @Test func nothingIsSharedBeforeSetupOrForAFolder() throws {
        try TestDevice(Destination(), cloud: cloud).sync.refresh()
        let (place, root) = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try TestDevice(Destination(kind: .folder, folder: place), cloud: cloud).sync.refresh()
        #expect(cloud.item == nil)
    }

    /// Signed out of iCloud, or with nothing readable, every device just keeps what it has.
    @Test func anItemThatGoesMissingChangesNothing() throws {
        let (first, _) = try pair()
        cloud.item = nil
        first.sync.refresh()
        #expect(first.nas == nas())
        #expect(cloud.item == nil)
        try first.change { $0.name = "Attic" }
        #expect(cloud.item?.nas?.name == "Attic")
    }

    @Test func anUnreadableItemIsNeverWrittenOver() throws {
        cloud.problem = .newerVersion
        let device = try TestDevice(nas(), cloud: cloud)
        device.sync.refresh()
        #expect(cloud.writes == 0)
        cloud.problem = .unavailable
        device.sync.refresh()
        #expect(!device.sync.isAvailable)
    }

    @Test func anItemFromALaterVersionIsRefused() throws {
        let data = try JSONEncoder().encode(SharedNAS(version: SharedNAS.currentVersion + 1, nas: nas()))
        #expect(throws: SharedNASError.newerVersion) { try SharedNASStores.decode(data) }
        let current = SharedNAS(nas: nas(), password: "secret")
        #expect(try SharedNASStores.decode(JSONEncoder().encode(current)) == current)
    }

    // MARK: Changes from elsewhere

    @Test func changesThatLandInTheSamePlaceComeQuietly() throws {
        let (first, second) = try pair()
        try first.change {
            $0.name = "Attic"
            $0.smb.awayAddress = "100.1.2.3"
            $0.smb.homeNetwork = "Home"
        }
        second.sync.refresh()
        #expect(second.sync.offer == nil)
        #expect(second.nas == first.nas)
        let writes = cloud.writes
        first.sync.refresh()
        second.sync.refresh()
        #expect(cloud.writes == writes)
    }

    @Test func aNewPasswordComesQuietly() throws {
        let (first, second) = try pair()
        var reconnected = 0
        second.destinations.onChange = { _ in reconnected += 1 }
        first.password = "changed"
        first.destinations.reconnect()
        second.sync.refresh()
        #expect(second.password == "changed")
        #expect(reconnected == 1)
    }

    @Test(arguments: ["share", "folder", "server", "user", "layout"])
    func whereShotsLandWaitsForTheUser(changing part: String) throws {
        let (first, second) = try pair()
        try first.change {
            switch part {
            case "share": $0.smb.share = "Media"
            case "folder": $0.smb.importFolder = "Camera"
            case "server": $0.smb.homeAddress = "other.local"
            case "user": $0.smb.user = "ben"
            default: $0.layout = ImportLayout(levels: [.date])
            }
        }
        second.sync.refresh()
        #expect(second.nas == nas())
        #expect(second.sync.prompt == cloud.item)
        #expect(second.review(try #require(second.sync.offer)).changes.count == 1)
    }

    @Test func usingAChangeChecksItFirst() async throws {
        let (first, second) = try pair()
        try first.change { $0.smb.share = "Media" }
        second.sync.refresh()
        let offer = try #require(second.sync.offer)

        #expect(await !second.review(offer, failing: .reach).use())
        #expect(second.nas == nas())
        #expect(second.sync.offer != nil)

        #expect(await second.review(offer).use())
        #expect(second.nas.smb.share == "Media")
        #expect(second.sync.offer == nil)
        let writes = cloud.writes
        second.sync.refresh()
        #expect(cloud.writes == writes)
    }

    /// Away from home, say, where no check could pass.
    @Test func aNewLayoutNeedsNoCheck() async throws {
        let (first, second) = try pair()
        try first.change { $0.layout = ImportLayout(levels: [.date]) }
        second.sync.refresh()
        #expect(await second.review(try #require(second.sync.offer), failing: .reach).use())
        #expect(second.nas.layout == ImportLayout(levels: [.date]))
    }

    @Test func nothingChangesDuringAnImport() async throws {
        let (first, second) = try pair()
        second.isImporting = true
        try first.change { $0.name = "Attic" }
        second.sync.refresh()
        #expect(second.nas.name == "Synology")
        try first.change { $0.smb.share = "Media" }
        second.sync.refresh()
        #expect(second.sync.prompt == nil)
        #expect(await !second.review(try #require(second.sync.offer)).use())
        #expect(second.nas == nas())

        second.isImporting = false
        second.sync.refresh()
        #expect(second.sync.prompt != nil)
    }

    @Test func notNowAsksAgainOnlyWhenTakeupReopensOrItChanges() throws {
        let (first, second) = try pair()
        try first.change { $0.smb.share = "Media" }
        second.sync.refresh()
        second.sync.notNow(try #require(second.sync.prompt))
        #expect(second.sync.prompt == nil)
        #expect(second.sync.offer != nil)
        let reopened = try TestDevice(second.nas, cloud: cloud, defaults: second.defaults)
        reopened.sync.refresh()
        #expect(reopened.sync.prompt != nil)
        try first.change { $0.smb.share = "Other" }
        second.sync.refresh()
        #expect(second.sync.prompt != nil)
    }

    /// Both changed it offline, and iCloud kept the second's.
    @Test func theDeviceWhoseChangeLostIsAsked() throws {
        let (first, second) = try pair()
        let before = cloud.item
        try first.change { $0.smb.share = "Media" }
        cloud.item = before
        try second.change { $0.smb.share = "Other" }
        first.sync.refresh()
        second.sync.refresh()
        #expect(first.nas.smb.share == "Media")
        #expect(first.sync.offer?.nas?.smb.share == "Other")
        #expect(second.sync.offer == nil)
        #expect(cloud.item?.nas?.smb.share == "Other")
    }

    /// Changing something small here mustn't share this device's old folder over another's new one.
    @Test func anEditHereDoesNotUndoAChangeStillWaiting() throws {
        let (first, second) = try pair()
        try first.change { $0.smb.share = "Media" }
        try second.change { $0.name = "Attic" }
        #expect(cloud.item?.nas?.smb.share == "Media")
        #expect(second.sync.offer != nil)
    }

    @Test func aChangeThatCouldNotBeSharedIsSharedLater() throws {
        let (first, second) = try pair()
        cloud.problem = .keychain(-1)
        try first.change { $0.name = "Attic" }
        cloud.problem = nil
        first.sync.refresh()
        second.sync.refresh()
        #expect(second.nas.name == "Attic")
    }

    // MARK: Devices set up apart

    @Test func twoDevicesWithTheSameNASJoinAndFillEachOthersGaps() throws {
        var firstNAS = nas()
        firstNAS.smb.homeNetwork = "Home"
        let first = try TestDevice(firstNAS, cloud: cloud, password: "secret")
        first.sync.refresh()
        var secondNAS = nas(user: "")
        secondNAS.smb.awayAddress = "100.1.2.3"
        let second = try TestDevice(secondNAS, cloud: cloud, keepsPassword: false)
        second.sync.refresh()
        first.sync.refresh()
        #expect(first.nas == second.nas)
        #expect(first.nas.smb.homeNetwork == "Home")
        #expect(first.nas.smb.awayAddress == "100.1.2.3")
        #expect(first.nas.smb.user == "anna")
        #expect(cloud.item?.password == "secret")
    }

    @Test func twoDevicesWithDifferentNASesKeepThemUntilAsked() throws {
        try TestDevice(nas(), cloud: cloud).sync.refresh()
        let second = try TestDevice(nas(share: "Media"), cloud: cloud)
        second.sync.refresh()
        #expect(second.nas.smb.share == "Media")
        #expect(second.sync.prompt != nil)
        #expect(cloud.writes == 1)
    }

    // MARK: Passwords

    @Test func theMacKeepsThePasswordOthersKnowOnlyForTheSameServerAndUser() throws {
        try TestDevice(nas(), cloud: cloud, password: "secret").sync.refresh()
        let mac = try TestDevice(nas(), cloud: cloud, keepsPassword: false)
        mac.sync.refresh()
        try mac.change { $0.smb.importFolder = "Camera" }
        #expect(cloud.item?.password == "secret")
        try mac.change { $0.smb.homeAddress = "other.local" }
        #expect(cloud.item?.nas?.smb.homeAddress == "other.local")
        #expect(cloud.item?.password == nil)
    }

    @Test func aPasswordNoDeviceKnewIsAskedForAndThenShared() async throws {
        try TestDevice(nas(), cloud: cloud, keepsPassword: false).sync.refresh()
        let pad = try TestDevice(nas(share: "Other", user: "ben"), cloud: cloud, password: "bens")
        pad.sync.refresh()
        let review = pad.review(try #require(pad.sync.offer))
        #expect(review.needsPassword)
        #expect(!review.canUse)
        review.password = "secret"
        #expect(await review.use())
        #expect(pad.password == "secret")
        #expect(cloud.item?.password == "secret")
    }

    @Test func aRefusedPasswordCanBeTypedAgain() async throws {
        let (first, second) = try pair()
        try first.change { $0.smb.homeAddress = "other.local" }
        second.sync.refresh()
        let review = second.review(try #require(second.sync.offer), failing: .signIn)
        #expect(!review.needsPassword)
        #expect(await !review.use())
        #expect(review.needsPassword)
        review.password = "n"
        #expect(!review.check.hasRun)
        #expect(review.needsPassword)
        #expect(second.password == "secret")
    }

    /// The NAS's password was changed, and the device that shared it never heard.
    @Test(arguments: [false, true])
    func aPasswordJustCheckedIsKeptAndShared(comingFromAFolder: Bool) async throws {
        cloud.item = SharedNAS(nas: nas(), password: "old")
        let (place, root) = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let before = comingFromAFolder ? Destination(kind: .folder, smb: nas().smb, folder: place) : Destination()
        let device = try TestDevice(before, cloud: cloud)
        device.sync.refresh()
        let editor = DestinationEditor(destinations: device.destinations, sync: device.sync, testMode: false) { _, _ in Probe() }
        editor.choose(.smb)
        editor.draft.smb = nas().smb
        editor.password = "new"
        #expect(await editor.connect())

        #expect(device.password == "new")
        device.sync.refresh()
        #expect(cloud.item?.password == "new")
        #expect(device.password == "new")
    }

    /// With the destination as it was, and before a change of the name made elsewhere has arrived.
    @Test func aPasswordJustCheckedOutlastsAChangeNotSeenYet() async throws {
        let (first, second) = try pair()
        try first.change { $0.name = "Attic" }
        let editor = DestinationEditor(destinations: second.destinations, sync: second.sync, testMode: false) { _, _ in Probe() }
        editor.password = "new"
        #expect(await editor.connect())
        #expect(second.password == "new")
        second.sync.refresh()
        first.sync.refresh()
        #expect(second.nas.name == "Attic")
        #expect(first.password == "new")
    }

    /// An edit that needs no check says nothing about the password kept here.
    @Test func anEditWithoutACheckTakesTheSharedPassword() throws {
        let (first, second) = try pair()
        first.password = "changed"
        first.destinations.reconnect()
        try second.change { $0.smb.homeNetwork = "Home" }
        #expect(second.password == "changed")
    }

    /// As the Mac shares it when its User is left empty.
    @Test func aNASSharedWithoutAUserKeepsThisDevicesOwn() async throws {
        let (_, second) = try pair()
        let mac = try TestDevice(nas(), cloud: cloud, keepsPassword: false)
        mac.sync.refresh()
        try mac.change {
            $0.smb.share = "Media"
            $0.smb.user = ""
        }
        #expect(cloud.item?.password == nil)
        second.sync.refresh()
        var checked: Destination?
        let review = SharedNASReview(try #require(second.sync.offer), sync: second.sync, passwordsAreKept: true) { destination, _ in
            checked = destination
            return Probe()
        }
        #expect(!review.needsPassword)
        #expect(await review.use())
        #expect(checked?.smb.user == "anna")
        #expect(second.nas.smb.user == "anna")
        #expect(second.nas.smb.share == "Media")
        #expect(second.password == "secret")
    }

    // MARK: Going its own way

    @Test func aDeviceKeptAsItIsNeitherFollowsNorShares() throws {
        let (first, second) = try pair()
        try first.change { $0.smb.share = "Media" }
        second.sync.refresh()
        second.sync.keepOwn()
        #expect(second.sync.offer == nil)
        let writes = cloud.writes
        try second.change { $0.smb.share = "Mine" }
        #expect(cloud.writes == writes)
        let reopened = try TestDevice(second.nas, cloud: cloud, defaults: second.defaults)
        #expect(!reopened.sync.isOn)
    }

    @Test func turningItBackOnShowsTheSharedNASFirst() async throws {
        let (first, second) = try pair()
        second.sync.keepOwn()
        try second.change { $0.smb.share = "Mine" }
        let other = try #require(second.sync.turnOn())
        #expect(!second.sync.isOn)
        #expect(second.nas.smb.share == "Mine")
        let review = second.review(other)
        #expect(await review.use())
        #expect(review.isOver)
        #expect(second.sync.isOn)
        #expect(second.nas == first.nas)
    }

    @Test func turningItBackOnWithTheSameNASNeedsNoReview() throws {
        let (_, second) = try pair()
        second.sync.keepOwn()
        #expect(second.sync.turnOn() == nil)
        #expect(second.sync.isOn)
        #expect(second.sync.offer == nil)
    }

    @Test func aFolderOnOneDeviceLeavesTheOthersAlone() throws {
        let (first, second) = try pair()
        let (place, root) = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let writes = cloud.writes
        try second.change {
            $0.kind = .folder
            $0.folder = place
        }
        #expect(cloud.writes == writes)
        try first.change { $0.smb.awayAddress = "100.1.2.3" }
        second.sync.refresh()
        #expect(second.nas.kind == .folder)
        #expect(second.sync.offer == nil)

        // Back to the NAS, with what it still has of it.
        try second.change { $0.kind = .smb }
        #expect(second.nas.smb.awayAddress == "100.1.2.3")
        #expect(cloud.item?.nas?.smb.awayAddress == "100.1.2.3")
    }

    @Test func stoppingRemovesTheNASAndPasswordAndLeavesEveryDeviceItsOwn() throws {
        let (first, second) = try pair()
        first.sync.keepOwn()
        first.sync.stopSharing()
        #expect(cloud.item?.nas == nil)
        #expect(cloud.item?.password == nil)
        second.sync.refresh()
        #expect(!second.sync.isOn)
        #expect(second.nas == nas())
        #expect(second.password == "secret")
        #expect(cloud.item?.nas == nil)

        #expect(second.sync.turnOn() == nil)
        #expect(cloud.item?.nas == nas())
    }

    /// With another NAS, and still to be asked about the shared one.
    @Test func stoppingIsNotUndoneByADeviceThatNeverShared() throws {
        let first = try TestDevice(nas(), cloud: cloud, password: "secret")
        first.sync.refresh()
        let second = try TestDevice(nas(share: "Private", user: "ben"), cloud: cloud, password: "bens")
        second.sync.refresh()
        first.sync.keepOwn()
        first.sync.stopSharing()
        second.sync.refresh()
        #expect(cloud.item?.nas == nil)
        #expect(cloud.item?.password == nil)
        #expect(!second.sync.isOn)
        #expect(second.nas.smb.share == "Private")
    }

    @Test func stoppingIsNotUndoneByADeviceComingBackFromAFolder() throws {
        let (first, second) = try pair()
        let (place, root) = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try second.change {
            $0.kind = .folder
            $0.folder = place
        }
        second.sync.refresh()
        first.sync.keepOwn()
        first.sync.stopSharing()
        second.sync.refresh()
        try second.change { $0.kind = .smb }
        second.sync.refresh()
        #expect(cloud.item?.nas == nil)
        #expect(cloud.item?.password == nil)
        #expect(second.password == "secret")
    }

    @Test func aDeviceSetUpAfterStoppingSharesItsNAS() throws {
        let (first, _) = try pair()
        first.sync.keepOwn()
        first.sync.stopSharing()
        let new = try TestDevice(Destination(), cloud: cloud, password: "secret")
        new.sync.refresh()
        try new.change { $0 = nas() }
        #expect(cloud.item?.nas == nas())
    }

    /// Away from home, where only the away address answers.
    @Test func comingBackFromAFolderTriesTheSharedAwayAddress() async throws {
        var shared = nas()
        shared.smb.awayAddress = "nas.ts.net"
        shared.smb.homeNetwork = "Home"
        cloud.item = SharedNAS(nas: shared, password: "secret")
        let (place, root) = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let device = try TestDevice(Destination(kind: .folder, folder: place), cloud: cloud)
        device.sync.refresh()
        var checked: Destination?
        let editor = DestinationEditor(destinations: device.destinations, sync: device.sync, testMode: false) { destination, _ in
            checked = destination
            return Probe()
        }
        editor.choose(.smb)
        #expect(await editor.connect())
        #expect(checked?.smb == shared.smb)
        #expect(device.nas.smb == shared.smb)

        // Another server's isn't reached there.
        try device.change { $0.kind = .folder; $0.folder = place; $0.smb = NASSettings() }
        editor.discard()
        editor.choose(.smb)
        editor.draft.smb.homeAddress = "other.local"
        #expect(await editor.connect())
        #expect(checked?.smb.homeAddress == "other.local")
        #expect(checked?.smb.awayAddress == "")
    }

    /// This device's own away address isn't lost when the others have none.
    @Test func comingBackFromAFolderKeepsTheAwayAddressOnlyThisDeviceHas() async throws {
        cloud.item = SharedNAS(nas: nas(), password: "secret")
        let (place, root) = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        var own = nas()
        own.smb.awayAddress = "nas.ts.net"
        let device = try TestDevice(Destination(kind: .folder, smb: own.smb, folder: place), cloud: cloud, password: "secret")
        device.sync.refresh()
        let editor = DestinationEditor(destinations: device.destinations, sync: device.sync, testMode: false) { _, _ in Probe() }
        editor.choose(.smb)
        #expect(await editor.connect())
        #expect(device.nas.smb.awayAddress == "nas.ts.net")
        device.sync.refresh()
        #expect(cloud.item?.nas?.smb.awayAddress == "nas.ts.net")
    }

    /// One just typed has to answer itself, or the away address would let a typo through.
    @Test func aServerAnotherDeviceUsesIsAlsoTriedAtItsAwayAddress() {
        var shared = nas()
        shared.smb.awayAddress = "nas.ts.net"
        func tried(_ destination: Destination, _ shared: SharedNAS?) -> [String] {
            DestinationProbe(destination, testMode: false, shared: shared).addresses(on: .unknown)
        }
        #expect(tried(shared, SharedNAS(nas: shared)) == ["nas.local", "nas.ts.net"])
        #expect(tried(shared, nil) == ["nas.local"])
        #expect(tried(shared, SharedNAS(nas: nas())) == ["nas.local"])
        var typo = shared
        typo.smb.homeAddress = "nsa.local"
        #expect(tried(typo, SharedNAS(nas: shared)) == ["nsa.local"])
    }

    // MARK: Setup

    @Test func aNewDeviceIsOfferedTheNASAndOnlyChecksIt() throws {
        let (first, _) = try pair()
        let new = try TestDevice(Destination(), cloud: cloud)
        new.sync.refresh()
        #expect(new.sync.prompt == nil)
        let flow = OnboardingFlow(destinations: new.destinations, sync: new.sync, testMode: false)
        flow.use(try #require(new.sync.shared))
        #expect(flow.path == [.check])
        #expect(flow.draft == first.nas)
        #expect(flow.password == "secret")
        #expect(!flow.asksForPassword)
        #expect(!new.nas.isConfigured)
        #expect(!flow.finish())
    }

    @Test func aNewIPadAsksForTheUserOfANASSharedWithoutOne() throws {
        cloud.item = SharedNAS(nas: nas(user: ""))
        let new = try TestDevice(Destination(), cloud: cloud)
        new.sync.refresh()
        let flow = OnboardingFlow(destinations: new.destinations, sync: new.sync, testMode: false)
        flow.use(try #require(new.sync.shared))
        #expect(flow.asksForUser == NASPasswords.areKept)
        #expect(flow.asksForPassword == NASPasswords.areKept)
        #expect(flow.canCheck == !NASPasswords.areKept)
        flow.password = "secret"
        #expect(flow.canCheck == !NASPasswords.areKept)
        flow.draft.smb.user = "anna"
        #expect(flow.canCheck)
        #expect(flow.asksForUser == NASPasswords.areKept)
    }

    @Test func settingUpByHandAfterAllStartsAfresh() throws {
        _ = try pair()
        let new = try TestDevice(Destination(), cloud: cloud)
        new.sync.refresh()
        let flow = OnboardingFlow(destinations: new.destinations, sync: new.sync, testMode: false)
        flow.use(try #require(new.sync.shared))
        flow.path = []
        flow.setUpByHand()
        #expect(flow.using == nil)
        #expect(flow.draft == Destination())
        #expect(flow.password.isEmpty)
        #expect(flow.path == [.kind])
    }

    // MARK: Watching

    @Test func watchingTakesInWhatChangedElsewhere() async throws {
        let (first, second) = try pair()
        try first.change { $0.name = "Attic" }
        let watching = Task { await second.sync.watch(every: .milliseconds(10)) }
        defer { watching.cancel() }
        try await until("the change is taken in", timeout: .seconds(5)) { second.nas.name == "Attic" }
    }

    /// The watch reads off the main actor, and what it was told before a change here is older than the change.
    @Test func whatWasReadBeforeAChangeHereIsntTakenAfterIt() async throws {
        let slow = SlowCloud()
        let device = try TestDevice(nas(), cloud: cloud, password: "secret")
        let sync = NASSync(destinations: device.destinations, store: slow, defaults: device.defaults)
        let watching = Task { await sync.watch(every: .seconds(60)) }
        defer { watching.cancel() }
        try await until("the watch asks", timeout: .seconds(5)) { slow.isAsked }
        sync.refresh()
        let shared = try #require(sync.shared)
        slow.letAnswer()
        try await Task.sleep(for: .milliseconds(200))
        #expect(sync.shared == shared)
    }

    // MARK: What can't be shared

    /// Erasing, rejects and folders stay on each device, whatever arrives.
    @Test func onlyTheNASIsShared() throws {
        let (first, second) = try pair()
        EraseMode.now.save(to: first.defaults)
        try first.change { $0.name = "Attic" }
        second.sync.refresh()
        #expect(EraseMode.saved(in: second.defaults) == .never)
        let fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(cloud.item)) as? [String: Any])
        #expect(Set(fields.keys) == ["version", "id", "changedOn", "nas", "password"])
        let nas = try #require(fields["nas"] as? [String: Any])
        #expect(Set(nas.keys) == ["kind", "name", "smb", "layout"])
    }

    /// The tests run in the sandbox, whose file stands in for iCloud Keychain.
    @Test func theSandboxNeverUsesICloudKeychain() {
        #expect(SharedNASStores.current is SharedNASFile)
    }
}
