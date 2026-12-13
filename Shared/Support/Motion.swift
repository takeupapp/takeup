// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The system's Reduce Motion setting, for animations started outside a view.
enum Motion {
    static var isReduced: Bool {
        #if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        UIAccessibility.isReduceMotionEnabled
        #endif
    }

    /// For animations that move things across the screen: none with Reduce Motion.
    static func unlessReduced(_ animation: Animation) -> Animation? { isReduced ? nil : animation }
}
