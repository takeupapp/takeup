// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// For trying imports end to end without touching anything real. With `TAKEUP_SANDBOX` set to
/// a folder, the app keeps its data and log there, uses its `NAS` folder as the NAS, and only sees
/// cards whose names start with `SANDCARD`.
///
/// Test Mode in Settings keeps its data apart the same way, but uses the real destination, where it keeps
/// to a folder or share of its own (`TestArea`) and takes its files away again (`TestCleaner`). It can be
/// tried in the sandbox too, with the sandbox's own destination.
///
/// Both are compiled only with `TEST_MODE` (Debug and Internal builds). Without the `SANDCARD`
/// rule the sandbox would open real cards, so it goes too, and a Release build is never in either.
///
/// Sample shots (`SampleShots`), which every build has, take the place of either while they're on.
nonisolated enum Sandbox {
    #if TEST_MODE
    static let folder: URL? = {
        let folder = ProcessInfo.processInfo.environment["TAKEUP_SANDBOX"]
        // Every folder and setting is found through here, so this stops tests before they reach real ones.
        if ProcessInfo.isRunningTests {
            precondition(folder?.hasPrefix("/tmp/") == true, "Tests must run with TAKEUP_SANDBOX set to a folder in /tmp")
        }
        return folder.map { URL(filePath: $0, directoryHint: .isDirectory) }
    }()

    static let testModeKey = "testMode"

    /// Read once at launch, as the NAS and the data folder are fixed for as long as the app runs.
    static let launchedInTestMode = launchDefaults.bool(forKey: testModeKey)

    static let launchRoot: URL? = launchedInTestMode ? folder?.appending(path: "Test Mode", directoryHint: .isDirectory) ?? testModeFolder : folder

    #if os(iOS)
    private static let testModeFolder = URL.libraryDirectory.appending(path: "Sandbox", directoryHint: .isDirectory)
    #else
    private static let testModeFolder = URL.applicationSupportDirectory.appending(path: "Takeup Test Mode", directoryHint: .isDirectory)
    #endif

    /// The sandbox's own settings, so nothing tried there changes the real ones. Test Mode shares the real
    /// settings, which say how to reach the NAS. `UserDefaults` is documented as thread-safe.
    nonisolated(unsafe) private static let launchDefaults = folder.flatMap {
        UserDefaults(suiteName: $0.appending(path: "settings").path(percentEncoded: false))
    } ?? .standard

    /// Set to try setup in the sandbox, whose folder otherwise stands in for a NAS already set up.
    static let showsSetup = ProcessInfo.processInfo.environment["TAKEUP_SETUP"] != nil

    static let cardPrefix = "SANDCARD"

    /// Test cards open only in the sandbox or Test Mode, and only test cards open there, so a test
    /// import can't reach the real NAS, nor a real card the test share.
    static func allows(_ volume: URL) -> Bool {
        !SampleShots.isOn && !isOutsideSandbox(volume) && isOn == volume.lastPathComponent.hasPrefix(cardPrefix)
    }

    /// The same for a card picked in Files; see `CardScanner.name(of:)` for when this can be asked.
    static func allowsPicked(_ card: URL) -> Bool {
        !SampleShots.isOn && !isOutsideSandbox(card) && isOn == CardScanner.name(of: card).hasPrefix(cardPrefix)
    }

    /// Whether `volume` is one of the sandbox's own cards, which are hidden from any other copy of Takeup.
    static func holds(_ volume: URL) -> Bool {
        folder.map { volume.isInside($0) } ?? false
    }

    /// The sandbox's own cards are mounted in its folder, so one in `/Volumes` is Test Mode's, however it's named.
    private static func isOutsideSandbox(_ card: URL) -> Bool {
        folder != nil && card.path(percentEncoded: false).hasPrefix("/Volumes/")
    }
    #else
    static var folder: URL? { nil }
    static var launchedInTestMode: Bool { false }
    static var launchRoot: URL? { nil }
    private static var launchDefaults: UserDefaults { .standard }
    static func holds(_ volume: URL) -> Bool { false }
    static func allows(_ volume: URL) -> Bool { !SampleShots.isOn }
    static func allowsPicked(_ card: URL) -> Bool { !SampleShots.isOn }
    static var showsSetup: Bool { false }
    #endif

    /// The sandbox or Test Mode, whichever the app was launched in.
    static var isOn: Bool { launchRoot != nil }
    static var isTestMode: Bool { launchedInTestMode && !SampleShots.isOn }

    /// What the app keeps its data in, in place of its usual folders.
    static var root: URL? { SampleShots.visit?.root ?? launchRoot }
    static var defaults: UserDefaults { SampleShots.isOn ? SampleShots.defaults : launchDefaults }
}
