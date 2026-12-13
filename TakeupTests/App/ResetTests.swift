// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import XCTest
@testable import Takeup

/// XCTest for the same reason as `SampleShotsTests`: resetting changes the destination of the whole process.
nonisolated final class ResetTests: XCTestCase {
    @MainActor private var host: AppHost!
    @MainActor private var saved: [URL] = []
    private let shared = SharedNAS(changedOn: "iPad", nas: nas("shared.invalid"), password: "theirs")

    private static func nas(_ address: String) -> Destination {
        var nas = Destination()
        nas.smb.homeAddress = address
        nas.smb.share = "Photos"
        nas.smb.user = "anna"
        return nas
    }

    private static let sharedFile = Sandbox.launchRoot!.appending(path: "shared-nas.json")

    @MainActor override func setUp() async throws {
        XCTAssertTrue(Sandbox.isOn)
        var own = Self.nas("own.invalid")
        own.smb.testShare = "Test"
        own.save()
        EraseMode.now.save()
        try SharedNASFile(url: Self.sharedFile).write(shared)
        // Has the destination in use read again.
        SampleShots.set(nil)
        host = AppHost()
        host.model.sync.refresh()
        host.model.sync.keepOwn()
        host.model.destinations.passwords.save("mine", for: own.smb)
    }

    @MainActor override func tearDown() async throws {
        await host.model.retire()
        for url in saved + [Self.sharedFile] { try? FileManager.default.removeItem(at: url) }
        Sandbox.defaults.removeObject(forKey: EraseMode.key)
        Destination().save()
        NASSync.reset()
        NASPasswords.device.removeAll()
        SampleShots.set(nil)
    }

    @MainActor private func record(_ state: ImportRecord.State) throws -> ImportRecord {
        let entry = ImportRecord.Entry(shot: "/CARD/DCIM/A", folder: "2026/11", originalName: "A.JPG", size: 3, hash: "x", state: state)
        var record = ImportRecord(id: UUID(), started: .now, cardName: "CARD", shots: 1, rejectedShots: 0, entries: [entry])
        record.destination = Self.nas("own.invalid")
        if state == .uploaded { record.finished = .now }
        try record.save()
        saved.append(ImportRecord.folder.appending(path: "\(record.id.uuidString).json"))
        return record
    }

    @MainActor func testSettingsGoBackAndTheSharedNASIsOffered() async throws {
        let old = host.model
        XCTAssertTrue(old.destinations.current.isConfigured)
        XCTAssertFalse(old.sync.isOn)

        await host.reset()

        let model = host.model
        XCTAssertFalse(model === old)
        XCTAssertFalse(model.destinations.current.isConfigured)
        XCTAssertFalse(NAS.destination.isConfigured)
        XCTAssertEqual(EraseMode.saved(), .default)
        XCTAssertNil(NASPasswords.device.own(Self.nas("own.invalid").smb))
        XCTAssertEqual(model.destinations.current.smb.testShare, "Test")
        XCTAssertTrue(model.sync.isOn)
        model.sync.refresh()
        XCTAssertEqual(model.sync.shared, shared)
        XCTAssertFalse(model.destinations.current.isConfigured)
        XCTAssertEqual(try SharedNASFile(url: Self.sharedFile).read(), shared)

        let flow = OnboardingFlow(destinations: model.destinations, sync: model.sync)
        flow.use(shared)
        XCTAssertEqual(flow.path, [.check])
        XCTAssertEqual(flow.draft.smb.homeAddress, "shared.invalid")
        flow.setUpByHand()
        XCTAssertEqual(flow.draft.smb.homeAddress, "")
    }

    /// Saved by versions before there were destinations, and read when there's no newer one.
    @MainActor func testOlderSettingsDontComeBack() async throws {
        Sandbox.defaults.set(try JSONEncoder().encode(Self.nas("old.invalid").smb), forKey: NASSettings.key)
        await host.reset()
        XCTAssertNil(Sandbox.defaults.data(forKey: NASSettings.key))
        XCTAssertFalse(Destination.saved().isConfigured)
    }

    @MainActor func testPastImportsAndRejectsStay() async throws {
        let job = try record(.uploaded)
        let reject = RejectedBin.root.appending(path: "2026-11-19 14.05 CARD/DCIM/B.JPG")
        try FileManager.default.createDirectory(at: reject.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: reject)
        saved.append(RejectedBin.root.appending(path: "2026-11-19 14.05 CARD"))
        host.model.importer.startWorking()

        await host.reset()

        XCTAssertTrue(host.model.importer.history.contains { $0.id == job.id })
        XCTAssertTrue(reject.fileExists)
    }

    /// Its uploads need the NAS's password.
    @MainActor func testNotWhileAnImportIsUnfinished() async throws {
        _ = try record(.staged)
        host.model.importer.startWorking()
        let model = host.model
        XCTAssertNotNil(model.resetBlockedReason)

        await host.reset()

        XCTAssertTrue(host.model === model)
        XCTAssertTrue(Destination.saved().isConfigured)
        XCTAssertEqual(EraseMode.saved(), .now)
    }
}
