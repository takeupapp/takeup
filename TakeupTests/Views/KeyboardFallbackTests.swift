// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import Takeup

/// The keys Takeup still takes when the window's content has lost the keyboard.
@MainActor
struct KeyboardFallbackTests {
    private let bindings = KeyboardFallback.bindings(for: CardSession.navigationKeys)

    private func has(_ key: KeyEquivalent, _ modifiers: UIKeyModifierFlags = []) -> Bool {
        bindings.contains { KeyboardFallback.key(for: $0.input) == key && $0.modifiers == modifiers }
    }

    @Test func takesEveryKeyTheWindowDoes() {
        for key in CardSession.navigationKeys where !key.character.isUppercase && key != "a" {
            #expect(has(key), "\(key.character.debugDescription) has no key command")
        }
    }

    @Test func takesShiftWithTheArrowsAndCapitals() {
        for key: KeyEquivalent in [.leftArrow, .rightArrow, .upArrow, .downArrow, "x", "b"] {
            #expect(has(key, .shift))
        }
        #expect(!has("p", .shift))
    }

    /// ⌘A selects all; ⌘Z and the rest stay the system's.
    @Test func takesCommandOnlyForSelectAll() {
        #expect(has("a", .command))
        #expect(!has("a"))
        #expect(bindings.filter { $0.modifiers.contains(.command) }.count == 1)
    }
}
#endif
