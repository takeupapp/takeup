// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import StoreKitTest
import XCTest

/// Drives the iPad app in the simulator, for trying it out without a Simulator window. Runs until
/// told to quit, carrying out each batch of steps written to `/tmp/takeup-driver/steps.txt`
/// and answering in `done.txt` (see `Tools/ios-sandbox.sh`). Skipped unless `TAKEUP_DRIVER_RUN` is
/// set, as that script does, so that running the scheme's tests ends.
///
/// Steps, one per line:
///   launch [sandbox folder] [NAME=value ...]
///                            launch the app, in the sandbox if a folder is given, with any
///                            other environment variables
///   tap <label>              tap the first element with this label or identifier
///   taplowest <label>        tap the lowest such element, as a sheet's button named like one in the toolbar
///   tapin <id> <child>       tap the element `child` inside the element `id`, as a tile's reject button
///   tapxy <x> <y>            tap a point, in the app's points
///   hold <x> <y> <seconds>   touch and hold a point
///   swipe <x1> <y1> <x2> <y2>
///   holdshot <x1> <y1> <x2> <y2> <path>
///                            drag slowly and hold at the end, saving a screenshot while held
///   pinch <scale>            pinch in (below 1) or out (above 1) on the app
///   type <label>|<text>      type into the text field with this label
///   key [cmd+]<key>          press a key, e.g. `escape` or `cmd+,`
///   rotate <portrait|landscape>
///   wait <seconds>
///   waitfor <label>          wait up to a minute for an element whose label starts with this
///   shot <path>              save a screenshot
///   tree <path>              save the app's element tree, to find labels
///   store                    sell the tips in `StoreKit/TipJar.storekit`, before launching
///   quit                     stop driving
final class Driver: XCTestCase {
    /// Set `TEST_RUNNER_TAKEUP_DRIVER` for `xcodebuild` to use another, as when one is in use.
    private let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TAKEUP_DRIVER"] ?? "/tmp/takeup-driver")
    @MainActor private var store: SKTestSession?

    @MainActor
    func testServe() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TAKEUP_DRIVER_RUN"] != nil, "Only driven from Tools/ios-sandbox.sh")
        let app = XCUIApplication(bundleIdentifier: "com.keeganjones.Takeup")
        let steps = folder.appendingPathComponent("steps.txt")
        let done = folder.appendingPathComponent("done.txt")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        while true {
            guard let text = try? String(contentsOf: steps, encoding: .utf8) else {
                Thread.sleep(forTimeInterval: 0.2)
                continue
            }
            try? FileManager.default.removeItem(at: steps)
            var log: [String] = []
            for step in text.split(separator: "\n") where !step.isEmpty {
                if step == "quit" {
                    try "quit\n".write(to: done, atomically: true, encoding: .utf8)
                    return
                }
                log.append(run(String(step), in: app))
            }
            try log.joined(separator: "\n").appending("\n").write(to: done, atomically: true, encoding: .utf8)
        }
    }

    @MainActor
    private func run(_ step: String, in app: XCUIApplication) -> String {
        let words = step.split(separator: " ", maxSplits: 1)
        let command = words[0], rest = words.count > 1 ? String(words[1]) : ""
        let args = rest.split(separator: " ")
        let origin = app.coordinate(withNormalizedOffset: .zero)
        func point(_ x: Substring, _ y: Substring) -> XCUICoordinate {
            origin.withOffset(CGVector(dx: Double(x) ?? 0, dy: Double(y) ?? 0))
        }
        switch command {
        case "launch":
            var environment: [String: String] = [:]
            for (index, arg) in args.enumerated() {
                let pair = arg.split(separator: "=", maxSplits: 1)
                if index == 0, pair.count == 1 {
                    environment["TAKEUP_SANDBOX"] = String(arg)
                } else if pair.count == 2 {
                    environment[String(pair[0])] = String(pair[1])
                }
            }
            app.launchEnvironment = environment
            app.launch()
        case "tap":
            let element = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label == %@ OR identifier == %@", rest, rest)).firstMatch
            guard element.waitForExistence(timeout: 5) else { return "FAILED \(step): not found" }
            element.tap()
        case "taplowest":
            let matches = app.buttons.matching(NSPredicate(format: "label == %@ OR identifier == %@", rest, rest))
            guard matches.firstMatch.waitForExistence(timeout: 5),
                  let lowest = matches.allElementsBoundByIndex.max(by: { $0.frame.minY < $1.frame.minY }) else { return "FAILED \(step): not found" }
            lowest.tap()
        case "tapin":
            guard args.count == 2 else { return "FAILED \(step): expected <id> <child>" }
            let element = app.descendants(matching: .any).matching(identifier: String(args[0])).firstMatch
                .descendants(matching: .any).matching(identifier: String(args[1])).firstMatch
            guard element.waitForExistence(timeout: 5) else { return "FAILED \(step): not found" }
            element.tap()
        case "tapxy": point(args[0], args[1]).tap()
        case "hold": point(args[0], args[1]).press(forDuration: Double(args[2]) ?? 1)
        case "swipe": point(args[0], args[1]).press(forDuration: 0.05, thenDragTo: point(args[2], args[3]))
        case "flick": point(args[0], args[1]).press(forDuration: 0.01, thenDragTo: point(args[2], args[3]), withVelocity: .fast, thenHoldForDuration: 0)
        // Touch and hold, then drag slowly and hold at the end, as when dragging a shot somewhere.
        // A quick press, then a slow drag held at the end, as when sweeping in Select mode.
        case "sweep": point(args[0], args[1]).press(forDuration: 0.05, thenDragTo: point(args[2], args[3]), withVelocity: .slow, thenHoldForDuration: Double(args[4]) ?? 2)
        case "drag": point(args[0], args[1]).press(forDuration: 0.8, thenDragTo: point(args[2], args[3]), withVelocity: .slow, thenHoldForDuration: 1.5)
        case "holdshot":
            guard args.count == 5 else { return "FAILED \(step): expected x1 y1 x2 y2 path" }
            let path = URL(fileURLWithPath: String(args[4]))
            // Taken while the drag is still held, which blocks this thread until it ends.
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.6) {
                try? XCUIScreen.main.screenshot().pngRepresentation.write(to: path)
            }
            point(args[0], args[1]).press(forDuration: 0.05, thenDragTo: point(args[2], args[3]), withVelocity: .slow, thenHoldForDuration: 1.5)
        case "pinch":
            let scale = Double(rest) ?? 0.5
            app.pinch(withScale: scale, velocity: scale < 1 ? -1 : 1)
        case "type":
            let parts = rest.split(separator: "|", maxSplits: 1)
            guard parts.count == 2 else { return "FAILED \(step): expected <label>|<text>" }
            let field = app.descendants(matching: .any)
                .matching(NSPredicate(format: "(elementType == %d OR elementType == %d) AND (label == %@ OR placeholderValue == %@ OR identifier == %@)",
                                      XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.secureTextField.rawValue,
                                      String(parts[0]), String(parts[0]), String(parts[0]))).firstMatch
            guard field.waitForExistence(timeout: 5) else { return "FAILED \(step): no such field" }
            field.tap()
            // Typing with nothing focused fails the whole run rather than the step.
            guard field.wait(for: \.hasFocus, toEqual: true, timeout: 3) || app.keyboards.firstMatch.exists else { return "FAILED \(step): field didn't take focus" }
            field.typeText(String(parts[1]))
        case "key":
            let keys: [String: XCUIKeyboardKey] = [
                "left": .leftArrow, "right": .rightArrow, "up": .upArrow, "down": .downArrow,
                "space": .space, "escape": .escape,
            ]
            // `cmd+,` and the like hold Command down.
            let command = rest.hasPrefix("cmd+")
            let key = command ? String(rest.dropFirst(4)) : rest
            app.typeKey(keys[key]?.rawValue ?? key, modifierFlags: command ? .command : [])
        case "store":
            do {
                store = try SKTestSession(configurationFileNamed: "TipJar")
                store?.resetToDefaultState()
                // The payment sheet isn't the app's, so steps couldn't answer it.
                store?.disableDialogs = true
                store?.clearTransactions()
            } catch {
                return "FAILED \(step): \(error)"
            }
        case "rotate": XCUIDevice.shared.orientation = rest == "landscape" ? .landscapeLeft : .portrait
        case "waitfor":
            let element = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", rest)).firstMatch
            guard element.waitForExistence(timeout: 60) else { return "FAILED \(step): not found" }
        case "wait": Thread.sleep(forTimeInterval: Double(rest) ?? 1)
        case "shot":
            do {
                try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: rest))
            } catch {
                return "FAILED \(step): \(error)"
            }
        case "tree":
            do {
                try app.debugDescription.write(toFile: rest, atomically: true, encoding: .utf8)
            } catch {
                return "FAILED \(step): \(error)"
            }
        default: return "FAILED \(step): unknown step"
        }
        return "ok \(step)"
    }
}
