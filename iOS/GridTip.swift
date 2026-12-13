// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI
import TipKit

/// How to cull from the grid by touch, above the grid until a shot is rejected or the tip is
/// closed. The iPad's status bar said this until TipKit; the iPhone has no status bar.
struct GridTip: Tip {
    var offersPhotos = false

    var title: Text { Text("Sort by Touch") }

    var message: Text? {
        Text(offersPhotos
             ? "Tap a shot to see it full screen. Tap ✕ to reject it, or Photos to add it there too."
             : "Tap a shot to see it full screen. Tap ✕ to reject it.")
    }

    var image: Image? { Image(systemName: "hand.tap") }

    /// A shot has been rejected, however it was done, so the tip has been learned.
    static func culled() {
        GridTip().invalidate(reason: .actionPerformed)
    }

    /// Kept with the rest of the app's data, so the sandbox and sample shots have their own.
    static func configure() {
        do {
            try Tips.configure([.datastoreLocation(.url(AppPaths.support.appending(path: "Tips", directoryHint: .isDirectory)))])
        } catch {
            ActivityLog.note("app", "Tips weren't set up: \(localized: error)")
        }
    }
}
