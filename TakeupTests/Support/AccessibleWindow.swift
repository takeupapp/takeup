// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI
import Testing
@testable import Takeup

/// What VoiceOver gets of one element.
@MainActor
struct SpokenElement {
    let label: String?
    let value: String?
    let isHeading: Bool
    let actions: [String: () -> Void]

    fileprivate var said: [String] { [label ?? "", value ?? "", isHeading ? "heading" : ""] + actions.keys.sorted() }
}

/// A window whose elements are made as they are for VoiceOver, which SwiftUI otherwise doesn't do.
@MainActor
struct AccessibleWindow {
    #if os(macOS)
    private let window: NSWindow

    init(_ view: some View) async throws {
        Self.setEnhancedUserInterface(true)
        // Tall enough for every section, as shots out of sight have no elements yet.
        let size = CGSize(width: 900, height: 1400)
        window = try .showing(view.frame(width: size.width, height: size.height), size: size)
        try await settle()
    }

    func close() {
        window.close()
        Self.setEnhancedUserInterface(false)
    }

    /// What an assistive app sets for SwiftUI to make its elements. AppKit has deprecated the call
    /// that sets it without giving another, so it's sent by name.
    private static func setEnhancedUserInterface(_ isOn: Bool) {
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: isOn as NSNumber, with: "AXEnhancedUserInterface" as NSString)
    }

    var elements: [SpokenElement] {
        // SwiftUI's elements answer these without conforming to NSAccessibilityProtocol.
        func walk(_ element: AnyObject) -> [SpokenElement] {
            let actions = (element.accessibilityCustomActions?() ?? nil) ?? []
            let spoken = SpokenElement(
                label: element.accessibilityLabel?() ?? nil,
                // A slider's is a number, which can't be read as the String that `accessibilityValue()` promises.
                value: (element as? NSObject)?.value(forKey: "accessibilityValue") as? String,
                isHeading: (element.accessibilityRole?() ?? nil)?.rawValue == "AXHeading",
                actions: Dictionary(actions.map { action in (action.name, { _ = action.handler?() }) }) { first, _ in first }
            )
            return [spoken] + ((element.accessibilityChildren?() ?? nil) ?? []).flatMap { walk($0 as AnyObject) }
        }
        return walk(window.contentView!)
    }
    #else
    private let window: UIWindow

    init(_ view: some View) async throws {
        let library = try #require(dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW))
        let enable = try #require(dlsym(library, "_AXSSetAutomationEnabled"))
        unsafeBitCast(enable, to: (@convention(c) (Int32) -> Void).self)(1)
        window = try .showing(view)
        try await settle()
    }

    func close() { window.dismiss() }

    var elements: [SpokenElement] {
        func walk(_ element: NSObject) -> [SpokenElement] {
            let actions = element.accessibilityCustomActions ?? []
            let spoken = SpokenElement(
                label: element.accessibilityLabel,
                value: element.accessibilityValue,
                isHeading: element.accessibilityTraits.contains(.header),
                actions: Dictionary(actions.map { action in (action.name, { _ = action.actionHandler?(action) }) }) { first, _ in first }
            )
            let children = element.accessibilityElements ?? (element as? UIView)?.subviews ?? []
            return (element.isAccessibilityElement ? [spoken] : []) + children.compactMap { $0 as? NSObject }.flatMap(walk)
        }
        return walk(window)
    }
    #endif

    private func element(_ label: String) -> SpokenElement? {
        elements.first { $0.label?.hasPrefix(label) == true }
    }

    func find(_ label: String) throws -> SpokenElement {
        try #require(element(label), "No element \(label)")
    }

    func perform(_ name: String, on label: String) async throws {
        // What the last action brought up may still be on its way in.
        _ = try await comesTrue(within: .seconds(2), every: .milliseconds(50)) { element(label)?.actions[name] != nil }
        let element = try find(label)
        let action = try #require(element.actions[name], "\(label) can't \(name), only \(element.actions.keys.sorted())")
        let before = said
        action()
        try await settle(from: before)
    }

    private var said: [[String]] { elements.map(\.said) }

    /// Waits for what's said to change from `before` and then stay as it is for a moment, or for as
    /// long as anything takes to show if nothing changes at all.
    func settle(from before: [[String]]? = nil) async throws {
        let before = before ?? said
        let deadline = ContinuousClock.now + .milliseconds(600)
        var last = before, steady = 0
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
            let now = said
            steady = now == last ? steady + 1 : 0
            last = now
            if now != before, steady >= 3 { return }
        }
    }
}
