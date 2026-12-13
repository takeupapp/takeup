// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

struct LayoutPresetTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    @Test func eachPresetFilesByItsOwnFolders() {
        let expected = [
            "", "2026", "2026/11", "2026/11/30", "2026/2026-11-30", "2026-11-30",
        ]
        #expect(ImportLayout.presets.map { $0.subfolder(for: date(2026, 11, 30), calendar: calendar) } == expected)
        #expect(ImportLayout.presets.contains(.standard))
    }

    @Test func theNewYearStartsNewFolders() {
        let eve = date(2026, 12, 31, hour: 23), day = date(2027, 1, 1, hour: 0)
        let pairs = ImportLayout.presets.map { ($0.subfolder(for: eve, calendar: calendar), $0.subfolder(for: day, calendar: calendar)) }
        #expect(pairs.map(\.0) == ["", "2026", "2026/12", "2026/12/31", "2026/2026-12-31", "2026-12-31"])
        #expect(pairs.map(\.1) == ["", "2027", "2027/01", "2027/01/01", "2027/2027-01-01", "2027-01-01"])
    }

    @Test func theExampleShowsWhereAShotLands() {
        let when = date(2026, 12, 2)
        #expect(ImportLayout.standard.examplePath(folder: "Photos/Imports", date: when, calendar: calendar) == "Photos/Imports/2026/12/DSC_0412.NEF")
        #expect(ImportLayout(levels: []).examplePath(folder: "Photos/Imports", date: when, calendar: calendar) == "Photos/Imports/DSC_0412.NEF")
        #expect(ImportLayout(levels: [.date]).examplePath(folder: "", date: when, calendar: calendar) == "2026-12-02/DSC_0412.NEF")
    }

    @Test func namesAndSummaries() {
        #expect(ImportLayout.presets.map(\.title) == ["All in one folder", "Year", "Year › Month", "Year › Month › Day", "Year › Date", "Date"])
        #expect(ImportLayout(levels: [.year, .date]).summary(example: date(2026, 11, 30), calendar: calendar) == "Sorted into year and date folders, like 2026/2026-11-30")
    }

    @Test func aLayoutRoundTrips() throws {
        let layout = ImportLayout(levels: [.year, .date])
        let read = try JSONDecoder().decode(ImportLayout.self, from: JSONEncoder().encode(layout))
        #expect(read == layout)
    }

    /// The index matches by name and size anywhere in the import folder, so shots filed under the
    /// old layout are found after the layout changes, and aren't uploaded again.
    @Test func shotsImportedUnderAnotherLayoutAreStillFound() async throws {
        let root = URL.testFolder.appending(path: "nas-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let old = root.appending(path: "Imports/2026/11/DSCF0001.RAF")
        try FileManager.default.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: old)
        var destination = Destination()
        destination.smb.importFolder = "Imports"
        destination.layout = ImportLayout(levels: [.date])
        let store = MountedNAS(root: root, importFolder: "Imports")

        let (folders, _) = await NASIndex.update([:], from: destination.importFolder, in: store)

        let byKey = NASIndex.byKey(folders)
        #expect(byKey[MatchKey.make(stem: "DSCF0001", size: 3)] == ["Imports/2026/11/DSCF0001.RAF"])
        #expect(destination.importFolder(for: date(2026, 11, 30), calendar: calendar) == "Imports/2026-11-30")
    }
}

/// Answers each step as told, without reaching anything.
private final class FakeProbe: ConnectionCheck.Probe {
    let failing: ConnectionCheck.Step?
    private(set) var ran: [ConnectionCheck.Step] = []
    private(set) var finished = false

    init(failing: ConnectionCheck.Step? = nil) { self.failing = failing }

    func run(_ step: ConnectionCheck.Step) async throws -> String {
        ran.append(step)
        if step == failing { throw ConnectionCheck.Failure("Fix \(step.title)") }
        return "\(step.title) passed"
    }

    func finish() async { finished = true }
}

@MainActor
struct ConnectionCheckTests {
    @Test func everyStepPasses() async {
        let check = ConnectionCheck()
        let probe = FakeProbe()
        #expect(await check.run(probe))
        #expect(check.passed)
        #expect(probe.ran == ConnectionCheck.Step.steps(for: .smb))
        #expect(probe.finished)
    }

    @Test func itStopsAtTheFirstFailureAndSaysWhatToFix() async {
        let check = ConnectionCheck()
        let probe = FakeProbe(failing: .signIn)
        #expect(await !check.run(probe))
        #expect(!check.passed)
        #expect(probe.ran == [.reach, .signIn])
        #expect(check.status(of: .reach) == .passed("Reach the server passed"))
        #expect(check.status(of: .signIn) == .failed("Fix Sign in"))
        #expect(check.status(of: .openFolder) == .skipped)
        #expect(check.status(of: .write) == .skipped)
        #expect(probe.finished)
    }

    @Test func theLogLeavesOutTheNamesOfOtherShares() {
        let failure = DestinationProbe.noShare(named: "Photo", offered: ["Photos", "Accounts"], user: "anna")
        #expect(failure.localizedDescription == "There's no share named “Photo” on the NAS. It offers Photos and Accounts.")
        #expect(failure.logged == "There's no share named “Photo” on the NAS. It offers 2.")
        #expect(ConnectionCheck.Failure("No").logged == "No")
    }

    @Test func aReadOnlyFolderFailsTheWriteStep() async {
        let check = ConnectionCheck()
        #expect(await !check.run(FakeProbe(failing: .write)))
        #expect(check.status(of: .openFolder) == .passed("Open the folder passed"))
        if case .failed = check.status(of: .write) {} else { Issue.record("The write step should fail") }
    }
}

@MainActor
struct OnboardingFlowTests {
    private func flow() throws -> OnboardingFlow {
        let live = LiveDestination(Destination(), testMode: false) { _ in UnsetNAS() }
        return OnboardingFlow(destinations: Destinations(live: live, defaults: try .forTesting(), passwords: .forTesting(), unfinished: { [] }), testMode: false)
    }

    @Test func aSecondTapGoesOnOnlyOnce() throws {
        let flow = try flow()
        flow.setUpByHand()
        flow.setUpByHand()
        #expect(flow.path == [.kind])
        flow.path = [.kind, .server, .signIn, .share, .folder]
        flow.next(after: .folder)
        flow.next(after: .folder)
        #expect(flow.path == [.kind, .server, .signIn, .share, .folder, .check])
    }

    @Test func theOnlyShareIsChosenWithoutAsking() throws {
        let flow = try flow()
        flow.path = [.kind, .server, .signIn]
        flow.shares = [NASShare(name: "Photos", comment: "")]
        flow.next(after: .signIn)
        #expect(flow.path == [.kind, .server, .signIn, .folder])
        #expect(flow.settings.share == "Photos")
    }

    @Test func severalSharesAreOfferedToChooseFrom() throws {
        let flow = try flow()
        flow.path = [.kind, .server, .signIn]
        flow.shares = [NASShare(name: "Photos", comment: ""), NASShare(name: "Video", comment: "")]
        flow.next(after: .signIn)
        #expect(flow.path == [.kind, .server, .signIn, .share])
        #expect(flow.settings.share.isEmpty)
    }

    /// The layout is chosen on the check's own page, once it has passed.
    @Test func choosingTheLayoutKeepsTheCheck() async throws {
        let flow = try flow()
        flow.draft.smb.homeAddress = "nas.local"
        flow.draft.smb.share = "Photos"
        #expect(await flow.check.run(FakeProbe()))
        flow.draft.layout = ImportLayout(levels: [.date])
        #expect(flow.check.passed)
        flow.draft.smb.share = "Video"
        #expect(!flow.check.passed)
    }

    @Test func signingInAfterGoingBackLeavesTheStepOnScreen() throws {
        let flow = try flow()
        flow.path = [.kind, .server]
        flow.next(after: .signIn)
        #expect(flow.path == [.kind, .server])
    }
}

/// Each test has a defaults suite of its own, deleted afterwards.
@MainActor
final class DestinationEditorTests {
    private func destination(share: String = "Photos") -> Destination {
        var settings = NASSettings()
        settings.homeAddress = "nas.local"
        settings.share = share
        settings.user = "anna"
        settings.importFolder = "Imports"
        return Destination(smb: settings)
    }

    private func destinations() throws -> Destinations {
        let live = LiveDestination(destination(), testMode: false) { _ in
            MountedNAS(root: URL.testFolder.appending(path: "nas-\(UUID().uuidString)"))
        }
        return Destinations(live: live, defaults: try .forTesting(), passwords: .forTesting())
    }

    @Test func aFailedCheckChangesNothing() async throws {
        let destinations = try destinations()
        let editor = DestinationEditor(destinations: destinations, testMode: false) { _, _ in FakeProbe(failing: .openFolder) }
        editor.draft.smb.share = "Typo"
        #expect(editor.needsConnect)

        #expect(await !editor.connect())

        #expect(destinations.current == destination())
        #expect(editor.draft.smb.share == "Typo")
        #expect(editor.needsConnect)
    }

    @Test func discardingDropsEditsNeverConnected() throws {
        let destinations = try destinations()
        let editor = DestinationEditor(destinations: destinations, testMode: false) { _, _ in FakeProbe() }
        editor.draft.smb.share = "Typo"
        editor.password = "secret"

        editor.discard()

        #expect(editor.draft == destinations.current)
        #expect(editor.password.isEmpty)
        #expect(!editor.needsConnect)
    }

    @Test func aPassedCheckApplies() async throws {
        let destinations = try destinations()
        let editor = DestinationEditor(destinations: destinations, testMode: false) { _, _ in FakeProbe() }
        editor.draft.smb.share = "Media"

        #expect(await editor.connect())

        #expect(destinations.current.smb.share == "Media")
        #expect(!editor.needsConnect)
    }

    /// The Mac keeps both panes open, so the Destination pane's draft can be older.
    @Test func connectKeepsWhatTheNetworkPaneChangedMeanwhile() async throws {
        let destinations = try destinations()
        let editor = DestinationEditor(destinations: destinations, testMode: false) { _, _ in FakeProbe() }
        editor.draft.smb.share = "Media"
        var network = destinations.current
        network.smb.awayAddress = "100.1.2.3"
        try destinations.apply(network)

        #expect(await editor.connect())

        #expect(destinations.current.smb.share == "Media")
        #expect(destinations.current.smb.awayAddress == "100.1.2.3")
    }

    @Test func theNetworkPaneCannotChangeTheOnlyAddress() throws {
        let destinations = try destinations()
        var settings = destinations.current.smb
        settings.awayAddress = "nas.ts.net"
        settings.homeNetwork = "Home"
        try destinations.applyNetwork(of: settings)
        #expect(destinations.current.smb == settings)

        var onlyAway = destinations.current
        onlyAway.smb.homeAddress = ""
        try destinations.apply(onlyAway)
        // As it's being typed.
        settings.awayAddress = "nas.ts"
        #expect(throws: Destinations.Refusal.onlyAddress) { try destinations.applyNetwork(of: settings) }
        #expect(destinations.current == onlyAway)
        settings.awayAddress = "nas.ts.net"
        settings.homeNetwork = "Other"
        try destinations.applyNetwork(of: settings)
        #expect(destinations.current.smb.homeNetwork == "Other")
    }

    @Test func nothingIsCheckedOrChangedDuringAnImport() async throws {
        let destinations = try destinations()
        destinations.isImporting = { true }
        let probe = FakeProbe()
        let editor = DestinationEditor(destinations: destinations, testMode: false) { _, _ in probe }
        editor.draft.smb.share = "Media"

        #expect(await !editor.connect())

        #expect(probe.ran.isEmpty)
        #expect(editor.refusal == Destinations.Refusal.importInProgress.errorDescription)
        #expect(destinations.current == destination())
    }

    @Test func theLayoutAppliesAtOnceAndLeavesOtherEditsWaiting() throws {
        let destinations = try destinations()
        let editor = DestinationEditor(destinations: destinations, testMode: false) { _, _ in FakeProbe(failing: .reach) }
        editor.draft.smb.share = "Typo"

        editor.applyAtOnce { $0.layout = ImportLayout(levels: [.date]) }

        #expect(destinations.current.layout == ImportLayout(levels: [.date]))
        #expect(destinations.current.smb.share == "Photos")
        #expect(editor.draft.layout == ImportLayout(levels: [.date]))
        #expect(editor.draft.smb.share == "Typo")
    }

    /// Return applies it, or leaving the page.
    @Test func aNameBeingTypedOutlastsOtherChanges() throws {
        let destinations = try destinations()
        let editor = DestinationEditor(destinations: destinations, testMode: false) { _, _ in FakeProbe() }
        editor.draft.name = "Attic"
        var old = destinations.current
        editor.applyAtOnce { $0.layout = ImportLayout(levels: [.date]) }
        editor.follow(destinations.current, replacing: old)
        #expect(editor.draft.name == "Attic")
        #expect(editor.draft.layout == ImportLayout(levels: [.date]))

        // Once it's applied, it follows as the rest does.
        old = destinations.current
        editor.applyAtOnce { $0.name = "Attic" }
        editor.follow(destinations.current, replacing: old)
        old = destinations.current
        var renamed = old
        renamed.name = "Cellar"
        try destinations.apply(renamed)
        editor.follow(renamed, replacing: old)
        #expect(editor.draft == renamed)
    }

    @Test func aNameAndLayoutChangedElsewhereAreFollowedWithOtherEditsWaiting() throws {
        let destinations = try destinations()
        let editor = DestinationEditor(destinations: destinations, testMode: false) { _, _ in FakeProbe() }
        editor.draft.smb.share = "Typo"
        let old = destinations.current
        var new = old
        new.name = "Studio"
        new.layout = ImportLayout(levels: [.date])
        try destinations.apply(new)
        editor.follow(new, replacing: old)
        #expect(editor.draft.name == "Studio")
        #expect(editor.draft.layout == new.layout)
        #expect(editor.draft.smb.share == "Typo")

        // One being typed stays here too.
        editor.draft.name = "Attic"
        var renamed = new
        renamed.name = "Cellar"
        try destinations.apply(renamed)
        editor.follow(renamed, replacing: new)
        #expect(editor.draft.name == "Attic")
    }

    /// As after entering only a new password, when the app still thinks the NAS is unreachable.
    @Test func aPassedCheckOfTheSameDestinationReconnects() async throws {
        let destinations = try destinations()
        var reconnected: [Destination] = []
        destinations.onChange = { reconnected.append($0) }
        let editor = DestinationEditor(destinations: destinations, testMode: false) { _, _ in FakeProbe() }

        #expect(await editor.connect())

        #expect(reconnected == [destination()])
    }

    @Test func aFailedCheckOfTheSameDestinationDoesNotReconnect() async throws {
        let destinations = try destinations()
        destinations.onChange = { _ in Issue.record("Nothing was reached") }
        let editor = DestinationEditor(destinations: destinations, testMode: false) { _, _ in FakeProbe(failing: .signIn) }
        #expect(await !editor.connect())
    }

    @Test func aPassedCheckStaysUntilThePageIsLeft() async throws {
        let destinations = try destinations()
        let editor = DestinationEditor(destinations: destinations, testMode: false) { _, _ in FakeProbe() }
        editor.password = "secret"

        #expect(await editor.connect())

        #expect(destinations.passwords.own(destination().smb) == "secret")
        #if os(iOS)
        #expect(editor.password.isEmpty)
        #endif
        #expect(editor.check.passed)
        editor.discard()
        #expect(!editor.check.hasRun)
    }

    @Test func editingAfterACheckClearsIt() async throws {
        let editor = DestinationEditor(destinations: try destinations(), testMode: false) { _, _ in FakeProbe(failing: .reach) }
        editor.draft.smb.share = "Media"
        await editor.connect()
        #expect(editor.check.hasRun)
        editor.draft.smb.share = "Other"
        #expect(!editor.check.hasRun)
    }
}

struct UnsetDestinationTests {
    /// An unset share would name `/Volumes` itself on the Mac, which is always there.
    @Test func nothingIsReachedBeforeADestinationIsSetUp() async {
        let store = NAS.makeStore(for: Destination(), testMode: false)
        #expect(!store.isConnected)
        #expect(store.fileURL(of: "") == nil)
        await #expect(throws: UploadProblem.NotConnected.self) { try await store.connect() }
        await #expect(throws: UploadProblem.NotConnected.self) { try await store.contents(of: "") }
    }
}

struct FilingCalendarTests {
    @Test func foldersAreNamedByTheStandardCalendarWhateverThisDeviceUses() throws {
        #expect(Calendar.filing.identifier == .gregorian)
        let date = try #require(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 12)))
        #expect(ImportLayout.standard.subfolder(for: date) == "2026/11")
    }
}
