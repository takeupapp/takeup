// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI
import Testing
@testable import Takeup

@MainActor
struct NetworkSettingsTests {
    /// The Mac's Settings window stays open, so the page outlasts a folder being used for a while.
    @Test func anAddressChangedWhileAFolderWasInUseIsNotPutBack() async throws {
        let root = URL.testFolder.appending(path: "drive-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var nas = Destination()
        nas.smb.homeAddress = "127.0.0.1:9"
        nas.smb.awayAddress = "127.0.0.1:10"
        nas.smb.share = "Photos"
        let live = LiveDestination(nas, testMode: false) { _ in UnsetNAS() }
        let destinations = Destinations(live: live, defaults: try .forTesting(), passwords: .forTesting(), unfinished: { [] })
        let window = try TestWindow.showing(NetworkSettings(destinations: destinations), size: CGSize(width: 520, height: 560))
        defer { window.dismiss() }
        try await Task.sleep(for: .milliseconds(300))

        try destinations.apply(Destination(kind: .folder, smb: nas.smb, folder: FolderPlace(choosing: root, card: nil)))
        try await Task.sleep(for: .milliseconds(300))
        // Back to the NAS, with another device's change taken at once, as `NASSync` does.
        try destinations.apply(nas)
        nas.smb.awayAddress = "127.0.0.1:11"
        try destinations.apply(nas)
        // Edits apply once typing has paused for a second.
        try await Task.sleep(for: .milliseconds(1600))
        #expect(destinations.current == nas)
    }

}

/// Here as only one suite at a time can have elements made.
extension ShotAccessibilityTests {
    @Test func aSlowCheckOfAnEarlierAddressIsIgnored() async throws {
        var nas = Destination()
        nas.smb.homeAddress = "home.invalid"
        nas.smb.awayAddress = "slow.invalid"
        nas.smb.share = "Photos"
        let live = LiveDestination(nas, testMode: false) { _ in UnsetNAS() }
        let destinations = Destinations(live: live, defaults: try .forTesting(), passwords: .forTesting(), unfinished: { [] })
        let asked = Flag(), release = Flag(), ended = Flag()
        let window = try await AccessibleWindow(NetworkSettings(destinations: destinations) { address in
            guard address == "slow.invalid" else { return address == "away.invalid" }
            asked.set(true)
            await release.waitUntilSet()
            ended.set(true)
            return false
        })
        defer { window.close() }
        func isShown(_ text: String) -> Bool {
            window.elements.contains { $0.label?.contains(text) == true || $0.value?.contains(text) == true }
        }
        try await until("the address is checked", timeout: .seconds(5)) { asked.isSet && isShown("Checking…") }

        nas.smb.awayAddress = "away.invalid"
        try destinations.apply(nas)
        try await until("the new address is shown", timeout: .seconds(5)) { isShown("//away.invalid/Photos") }

        release.set(true)
        try await until("the slow check ends", timeout: .seconds(5)) { ended.isSet }
        // Long enough for its answer to have been shown, had it been taken.
        try await Task.sleep(for: .milliseconds(200))
        #expect(isShown("//away.invalid/Photos"))
    }
}
