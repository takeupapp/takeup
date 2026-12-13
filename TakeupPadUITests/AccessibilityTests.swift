// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import XCTest

/// Apple's accessibility audit of the main screens, on the sample shots. The `TakeupPad` scheme's
/// tests run it, in Xcode or with:
///
///     xcodebuild test -project Takeup.xcodeproj -scheme TakeupPad \
///         -destination 'platform=iOS Simulator,name=…' -only-testing:TakeupPadUITests/AccessibilityTests
final class AccessibilityTests: XCTestCase {
    /// Contrast, Dynamic Type and clipping are left out: they flag the system's own secondary text
    /// and whatever is under glass, and differ from run to run. Text detection reads what's in the photos.
    private static let checks: XCUIAccessibilityAuditType = [.hitRegion, .sufficientElementDescription, .trait]

    /// Nothing answers at a name ending in `.invalid`, so its check always fails.
    private static let nas = ["homeAddress": "nas.invalid", "share": "Photos", "user": "anna", "importFolder": "Imports"]

    @MainActor
    private func launch(setUp: Bool = false, sharing nas: [String: String]? = nil) throws -> XCUIApplication {
        let sandbox = "/tmp/takeup-tests/accessibility-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: sandbox, withIntermediateDirectories: true)
        let app = XCUIApplication(bundleIdentifier: "com.keeganjones.Takeup")
        app.launchEnvironment = ["TAKEUP_SANDBOX": sandbox]
        if setUp {
            let mine = try JSONSerialization.data(withJSONObject: ["smb": Self.nas])
            let settings = try PropertyListSerialization.data(fromPropertyList: ["destination": mine], format: .binary, options: 0)
            try settings.write(to: URL(fileURLWithPath: sandbox + "/settings.plist"))
        } else {
            app.launchEnvironment["TAKEUP_SETUP"] = "1"
        }
        if let nas {
            let shared: [String: Any] = ["version": 1, "id": UUID().uuidString, "changedOn": "Mac", "nas": ["smb": nas]]
            try JSONSerialization.data(withJSONObject: shared).write(to: URL(fileURLWithPath: sandbox + "/shared-nas.json"))
        }
        app.launch()
        return app
    }

    @MainActor
    private func audit(_ app: XCUIApplication, _ screen: String) throws {
        // Lets the last transition end, as elements halfway through one are flagged.
        Thread.sleep(forTimeInterval: 1.5)
        try XCTContext.runActivity(named: "Audit \(screen)") { _ in
            try app.performAccessibilityAudit(for: Self.checks) { issue in
                // A shot's name, such as "DSC_0113 · JPG", is what it's called.
                issue.auditType == .sufficientElementDescription && issue.element?.label.hasPrefix("DSC_") == true
            }
        }
    }

    @MainActor
    private func button(_ start: String, in app: XCUIApplication) throws -> XCUIElement {
        let button = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), "No button \(start)")
        return button
    }

    /// A segment of the tab picker, or where the toolbar hasn't room for them, an item of its menu.
    @MainActor
    private func showTab(_ name: String, in app: XCUIApplication) throws {
        let segment = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "\(name),")).firstMatch
        if !segment.waitForExistence(timeout: 2) {
            try button("Show", in: app).tap()
        }
        try button("\(name),", in: app).tap()
    }

    @MainActor
    func testSetup() throws {
        let app = try launch()
        try button("Get Started", in: app).tap()
        try audit(app, "kind")
        try button("A folder", in: app).tap()
        try button("Continue", in: app).tap()
        try audit(app, "folder")
        app.navigationBars.buttons.firstMatch.tap()
        try button("A NAS", in: app).tap()
        try button("Continue", in: app).tap()
        try audit(app, "server")
    }

    @MainActor
    func testSortingAndImporting() throws {
        let app = try launch()
        try button("Try with Sample Shots", in: app).tap()
        _ = try button("DSC_0113", in: app)
        try audit(app, "grid")

        try button("DSC_0113", in: app).tap()
        try audit(app, "full screen")
        try button("Reject", in: app).tap()
        try button("Close", in: app).tap()
        try audit(app, "grid with a reject")
        try showTab("Rejects", in: app)
        try audit(app, "Rejects tab")
        try showTab("All", in: app)

        try button("DSC_0107", in: app).tap()
        try audit(app, "clip")
        try button("Close", in: app).tap()

        try button("Import", in: app).tap()
        try audit(app, "import plan")
        // The sample card is erased after upload, which Import was the go-ahead for.
        try app.buttons["Import"].firstMatch.tap()
        _ = try button("Imports", in: app)
        try audit(app, "after importing")
    }

    @MainActor
    func testSettings() throws {
        let app = try launch()
        try button("Try with Sample Shots", in: app).tap()
        _ = try button("DSC_0113", in: app)
        try button("More", in: app).tap()
        try button("Settings", in: app).tap()
        try audit(app, "settings")
    }

    @MainActor
    func testSetupWithTheNASFromAnotherDevice() throws {
        let app = try launch(sharing: Self.nas)
        let use = try button("Use This NAS", in: app)
        try audit(app, "offer")
        use.tap()
        XCTAssertTrue(app.secureTextFields["Password"].waitForExistence(timeout: 10))
        try audit(app, "password")
    }

    @MainActor
    func testAnotherNASFromAnotherDevice() throws {
        let app = try launch(setUp: true, sharing: Self.nas.merging(["importFolder": "Camera"]) { $1 })
        let use = try button("Use This NAS", in: app)
        try audit(app, "shared NAS")
        use.tap()
        _ = try button("Try Again", in: app)
        try audit(app, "failed check")
        try button("Not Now", in: app).tap()

        try button("More", in: app).tap()
        try button("Settings", in: app).tap()
        try button("Destination", in: app).tap()
        _ = try button("Changed on your Mac", in: app)
        try audit(app, "destination")
    }
}
