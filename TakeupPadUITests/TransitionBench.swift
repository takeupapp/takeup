// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import XCTest

/// Full screen's transitions, measured by the app's `FrameProbe` while `TransitionScript` runs a
/// sequence on exact timers, and two with real gestures, which the script can't make. Each writes
/// `frames.jsonl` in a sandbox of its own under `TAKEUP_BENCH_DIR`. Skipped without it, so running
/// the scheme's tests ends; run by `Tools/bench-transitions.sh`.
final class TransitionBench: XCTestCase {
    private static let root = "/tmp/takeup-bench/"

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TAKEUP_BENCH_DIR"] != nil, "Only run from Tools/bench-transitions.sh")
        continueAfterFailure = false
    }

    @MainActor func testOpenClose() throws { try runScript("open-close") }
    @MainActor func testLanding() throws { try runScript("landing") }
    @MainActor func testLandingStacks() throws { try runScript("landing", named: "landing-stacks", card: "bursts") }
    @MainActor func testInterrupt() throws { try runScript("interrupt") }
    @MainActor func testClip() throws { try runScript("clip") }
    @MainActor func testStep() throws { try runScript("step") }
    @MainActor func testStepDuringOpen() throws { try runScript("step-during-open") }
    @MainActor func testEndOfCard() throws { try runScript("end-of-card") }
    @MainActor func testBig() throws { try runScript("big", card: "large", timeout: 900) }
    @MainActor func testGridStep() throws { try runScript("grid-step", card: "large", timeout: 900) }

    /// Flinging the large card's grid down and back up, as the script asks; see
    /// `TransitionScript.gridScroll`.
    @MainActor
    func testGridScroll() throws {
        let app = try launch("grid-scroll", card: "large", script: "grid-scroll")
        // Placed on the home screen's app, which the touches pass straight through to ours: XCTest
        // reads through the app a gesture is placed on before each one, which held up the app's
        // main thread for 55 ms just as each fling began.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let middle = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
        for (direction, distance) in [("down", -300.0), ("up", 300.0)] {
            try waitFor("ready-\(direction)", in: app, timeout: 900)
            for _ in 0..<6 {
                middle.press(forDuration: 0.02, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: distance)), withVelocity: .fast, thenHoldForDuration: 0)
                Thread.sleep(forTimeInterval: 0.4)
            }
            // For the last fling to come to rest.
            Thread.sleep(forTimeInterval: 1.5)
            FileManager.default.createFile(atPath: sandbox(of: app) + "/flung-\(direction)", contents: Data())
        }
        try waitFor("script-done", in: app)
        try finish(app)
    }

    /// Pulling the photo down fast to close, which on the phone hung for 117–133 ms before the
    /// photo flew back.
    @MainActor
    func testSwipeDownToClose() throws {
        let app = try launch("swipe-close", card: "mixed", script: nil)
        try waitFor("ready", in: app)
        for number in 1...5 {
            try open(String(format: "TST_%04d", number), in: app)
            let photo = app.descendants(matching: .any)["full-screen-shot"]
            let start = photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 350)), withVelocity: .fast, thenHoldForDuration: 0)
            XCTAssertTrue(photo.waitForNonExistence(timeout: 3), "Swiping down didn't close full screen")
            Thread.sleep(forTimeInterval: 1)
        }
        try finish(app)
    }

    /// Swiping sideways on the photo to step, through the end of the card and back.
    @MainActor
    func testSwipeToStep() throws {
        let app = try launch("swipe-step", card: "mixed", script: nil)
        try waitFor("ready", in: app)
        try open("TST_0012", in: app)
        let photo = app.descendants(matching: .any)["full-screen-shot"]
        for _ in 0..<6 {
            photo.swipeLeft(velocity: .fast)
            Thread.sleep(forTimeInterval: 0.6)
        }
        for _ in 0..<6 {
            photo.swipeRight(velocity: .fast)
            Thread.sleep(forTimeInterval: 0.6)
        }
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(photo.waitForNonExistence(timeout: 3))
        try finish(app)
    }

    // MARK: Helpers

    @MainActor
    private func runScript(_ script: String, named name: String? = nil, card: String = "mixed", timeout: TimeInterval = 300) throws {
        let app = try launch(name ?? script, card: card, script: script)
        try waitFor("script-done", in: app, timeout: timeout)
        // Whatever the script did, the grid takes a tap: nothing invisible is left over it.
        // One in the middle of the screen, clear of the bars over the grid.
        let screen = app.frame
        let tile = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'TST_' OR identifier BEGINSWITH 'GX'"))
            .allElementsBoundByIndex.prefix(30).first { $0.isHittable && abs($0.frame.midY - screen.midY) < screen.height / 4 }
        let found = try XCTUnwrap(tile, "No tile to tap after the script")
        found.tap()
        let photo = app.descendants(matching: .any)["full-screen-shot"]
        XCTAssertTrue(photo.waitForExistence(timeout: 5), "A tap on a tile after the script didn't open full screen")
        Thread.sleep(forTimeInterval: 1)
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(photo.waitForNonExistence(timeout: 3), "Close didn't close full screen after the script")
        try finish(app)
    }

    @MainActor
    private func launch(_ name: String, card: String, script: String?) throws -> XCUIApplication {
        let environment = ProcessInfo.processInfo.environment
        let bench = (environment["TAKEUP_BENCH_DIR"] ?? "") + "/"
        guard bench.hasPrefix(Self.root), bench.count > Self.root.count + 1 else {
            throw XCTSkip("TAKEUP_BENCH_DIR must be a folder in \(Self.root), as the app runs in a sandbox there")
        }
        let sandbox = bench + name
        try? FileManager.default.removeItem(atPath: sandbox)
        // Stands in for the NAS, as `Tools/ipad-sandbox.sh` makes it.
        try FileManager.default.createDirectory(atPath: sandbox + "/NAS/Camera", withIntermediateDirectories: true)
        let app = XCUIApplication(bundleIdentifier: "com.keeganjones.Takeup")
        app.launchEnvironment = [
            "TAKEUP_SANDBOX": sandbox,
            "TAKEUP_FRAME_PROBE": "1",
            "TAKEUP_BENCH_CARD": card,
            "TAKEUP_BENCH_CARDS": environment["TAKEUP_BENCH_CARDS"] ?? Self.root + "cards",
        ]
        if let script { app.launchEnvironment["TAKEUP_SCRIPT"] = script }
        app.launch()
        return app
    }

    private func sandbox(of app: XCUIApplication) -> String { app.launchEnvironment["TAKEUP_SANDBOX"] ?? "" }

    @MainActor
    private func waitFor(_ file: String, in app: XCUIApplication, timeout: TimeInterval = 300) throws {
        let path = sandbox(of: app) + "/" + file
        let deadline = Date.now.addingTimeInterval(timeout)
        while !FileManager.default.fileExists(atPath: path) {
            guard Date.now < deadline else { return XCTFail("No \(file) after \(Int(timeout)) s") }
            guard app.state == .runningForeground else { return XCTFail("The app stopped before \(file)") }
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    @MainActor
    private func open(_ tile: String, in app: XCUIApplication) throws {
        let element = app.descendants(matching: .any).matching(identifier: tile).firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 10), "No tile \(tile)")
        element.tap()
        XCTAssertTrue(app.descendants(matching: .any)["full-screen-shot"].waitForExistence(timeout: 3), "\(tile) didn't open")
        // For the photo to land, as a person would wait before swiping.
        Thread.sleep(forTimeInterval: 1)
    }

    /// Lets the last transitions be written before the app goes.
    @MainActor
    private func finish(_ app: XCUIApplication) throws {
        Thread.sleep(forTimeInterval: 1.5)
        app.terminate()
    }
}
