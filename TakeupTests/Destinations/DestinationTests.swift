// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

struct DestinationTests {
    private func defaults() throws -> UserDefaults {
        try UserDefaults.forTesting()
    }

    private func destination(host: String = "nas.local", share: String = "Photos", folder: String = "Imports") -> Destination {
        var settings = NASSettings()
        settings.homeAddress = host
        settings.share = share
        settings.importFolder = folder
        return Destination(name: "Synology", smb: settings, layout: ImportLayout(levels: [.year, .month, .day]))
    }

    /// Stands in for the NAS without reaching anything.
    private func live(_ destination: Destination) -> LiveDestination {
        LiveDestination(destination, testMode: false) { _ in
            MountedNAS(root: URL.testFolder.appending(path: "nas-\(UUID().uuidString)"))
        }
    }

    @Test func aNameKeepsItsOwnCapitalsWhereASentenceBegins() {
        #expect(Destination(name: "iCloud Drive").sentenceStart == "iCloud Drive")
        #expect(Destination().sentenceStart == "The NAS")
    }

    /// A path starting with a slash wouldn't match the index's, which start at the share's top.
    @Test func importsToTheTopOfAShareHaveNoLeadingSlash() {
        let top = destination(folder: "")
        #expect(top.importFolder(for: Date(timeIntervalSince1970: 1_700_000_000), calendar: Calendar(identifier: .gregorian)).hasPrefix("2023/"))
        #expect(NASPath.join("", "DSCF0001.JPG") == "DSCF0001.JPG")
        #expect(NASPath.join("Imports", "") == "Imports")
    }

    @Test func aFileAddedAtTheTopIsSeenOnTheNextLook() async throws {
        let root = URL.testFolder.appending(path: "nas-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MountedNAS(root: root)
        let (empty, _) = await NASIndex.update([:], from: "", in: store)
        try Data([1]).write(to: root.appending(path: "DSCF0001.JPG"))
        let (found, _) = await NASIndex.update(empty, from: "", in: store)
        #expect(found[""]?.files == ["DSCF0001.JPG": 1])
    }

    @Test func savesTidiedAndReadsBack() throws {
        let defaults = try defaults()
        var saved = destination()
        saved.smb.share = " /Photos/ "
        saved.save(to: defaults)

        let read = Destination.saved(in: defaults)
        #expect(read == destination())
        #expect(read.layout.levels == [.year, .month, .day])
        #expect(read.displayName == "Synology")
    }

    /// The owner's own install has only these, saved before destinations existed.
    @Test func settingsSavedInTheOldFormatStillLoad() throws {
        let defaults = try defaults()
        let old = #"{"homeNetwork":"Home","homeAddress":"nas.local","awayAddress":"nas","share":"Photos","testShare":"Test","user":"me","importFolder":"Camera"}"#
        defaults.set(Data(old.utf8), forKey: "nasSettings")

        let read = Destination.saved(in: defaults)
        #expect(read.kind == .smb)
        #expect(read.smb.homeNetwork == "Home")
        #expect(read.smb.share == "Photos")
        #expect(read.smb.user == "me")
        #expect(read.importFolder == "Camera")
        #expect(read.layout == .standard)
        #expect(read.displayName == "NAS")
    }

    @Test func aFreshInstallIsNotSetUp() throws {
        let read = Destination.saved(in: try defaults())
        #expect(!read.isConfigured)
        #expect(read.problem != nil)
        #expect(read.summary == "Not set up")
    }

    /// Everything the owner's install saved before the defaults became empty, in both formats it
    /// may be in, still makes a destination that's set up, with nothing taken from the defaults.
    @Test func aFullySavedOldSettingStaysSetUp() throws {
        let nasSettings = #"{"homeNetwork":"Home","homeAddress":"nas.local","awayAddress":"nas","share":"Media","testShare":"Test","user":"me","importFolder":"Camera"}"#
        let oldDefaults = try defaults()
        oldDefaults.set(Data(nasSettings.utf8), forKey: "nasSettings")
        let destinationDefaults = try defaults()
        destinationDefaults.set(Data(#"{"kind":"smb","name":"","smb":\#(nasSettings),"layout":{"levels":["year","month"]}}"#.utf8), forKey: "destination")

        for defaults in [oldDefaults, destinationDefaults] {
            let read = Destination.saved(in: defaults)
            #expect(read.isConfigured)
            #expect(read.smb.homeAddress == "nas.local")
            #expect(read.smb.awayAddress == "nas")
            #expect(read.smb.testShare == "Test")
            #expect(read.importFolder == "Camera")
            #expect(read.layout == .standard)
            #expect(read.key(testMode: false) == "smb://nas.local/media/camera")
        }
    }

    @Test func onlyChangesToWhereImportsLandNeedACheck() {
        let current = destination()
        var away = current
        away.smb.awayAddress = "100.1.2.3"
        away.smb.homeNetwork = "Café"
        away.name = "Other"
        away.layout = ImportLayout(levels: [.date])
        #expect(!away.needsCheck(replacing: current, testMode: false))
        #expect(destination(host: "typo.local").needsCheck(replacing: current, testMode: false))
        #expect(destination(share: "Media").needsCheck(replacing: current, testMode: false))
        #expect(destination(folder: "Camera").needsCheck(replacing: current, testMode: false))
        var user = current
        user.smb.user = "someone"
        #expect(user.needsCheck(replacing: current, testMode: false))
        var testShare = current
        testShare.smb.testShare = "Other"
        #expect(!testShare.needsCheck(replacing: current, testMode: false))
        #expect(testShare.needsCheck(replacing: current, testMode: true))
    }

    @Test func theSummaryNamesTheServerAndPlace() {
        #expect(destination().summary == "Synology › Photos/Imports")
        #expect(destination(folder: "").summary == "Synology › Photos")
    }

    @Test func aDestinationWithMissingValuesKeepsTheirDefaults() throws {
        let read = try JSONDecoder().decode(Destination.self, from: Data(#"{"smb":{"share":"Photos"}}"#.utf8))
        #expect(read.kind == .smb)
        #expect(read.smb.share == "Photos")
        #expect(read.layout == .standard)
    }

    @Test func theKeyNamesThePlaceNotTheWayThere() {
        var other = destination()
        other.smb.awayAddress = "100.1.2.3"
        other.smb.user = "someone"
        other.smb.homeNetwork = "Café"
        other.name = "Elsewhere"
        #expect(other.key(testMode: false) == destination().key(testMode: false))
        #expect(destination(share: "Media").key(testMode: false) != destination().key(testMode: false))
        #expect(destination(folder: "Camera").key(testMode: false) != destination().key(testMode: false))
        #expect(destination(host: "other.local").key(testMode: false) != destination().key(testMode: false))
        #expect(destination().key(testMode: true) != destination().key(testMode: false))
    }

    @Test func eachImportFolderFollowsTheLayout() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31))!
        #expect(destination().importFolder(for: date, calendar: calendar) == "Imports/2026/12/31")
    }

    @MainActor
    @Test func aChangeAppliesAtOnceAndIsSaved() throws {
        let defaults = try defaults()
        let live = live(destination())
        let destinations = Destinations(live: live, defaults: defaults)
        var changed: [Destination] = []
        destinations.onChange = { changed.append($0) }

        try destinations.apply(destination(share: "Media"))

        #expect(destinations.current.smb.share == "Media")
        #expect(live.current.destination.smb.share == "Media")
        #expect(Destination.saved(in: defaults).smb.share == "Media")
        #expect(changed.count == 1)
    }

    @MainActor
    @Test func aChangeIsRefusedWhileACardIsBeingImported() throws {
        let defaults = try defaults()
        let live = live(destination())
        let destinations = Destinations(live: live, defaults: defaults)
        var importing = true
        destinations.isImporting = { importing }
        #expect(destinations.isChangeBlocked)

        #expect(throws: Destinations.Refusal.importInProgress) { try destinations.apply(destination(share: "Media")) }
        #expect(destinations.current.smb.share == "Photos")
        #expect(live.current.destination.smb.share == "Photos")
        #expect(defaults.data(forKey: "destination") == nil)

        importing = false
        #expect(!destinations.isChangeBlocked)
        try destinations.apply(destination(share: "Media"))
        #expect(live.current.destination.smb.share == "Media")
    }

    @MainActor
    @Test func anIncompleteDestinationIsRefused() throws {
        let destinations = Destinations(live: live(destination()), defaults: try defaults())
        #expect(throws: Destinations.Refusal.self) { try destinations.apply(destination(share: " ")) }
        var nowhere = destination(host: "")
        nowhere.smb.awayAddress = ""
        #expect(throws: Destinations.Refusal.self) { try destinations.apply(nowhere) }
        #expect(destinations.current == destination())
    }

    @Test func importsHeadedElsewhereKeepTheirOwnStore() {
        let live = live(destination())
        let before = live.current
        live.set(destination(share: "Media"))

        let old = live.target(for: destination())
        #expect(old.key == before.key)
        #expect((old.store as? MountedNAS)?.root == (before.store as? MountedNAS)?.root)
        #expect(live.target(for: nil).key == live.current.key)
        var corrected = destination(share: "Media")
        corrected.smb.user = "someone"
        #expect(live.target(for: corrected).destination.smb.user == NASSettings().user)
    }
}
