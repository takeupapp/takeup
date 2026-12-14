// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Calls `action` whenever the keyboard cursor moves. Its own view, as watching the cursor in a
/// window's body redrew the whole window, tab bar and toolbars included, on every step through
/// full screen: on the iPhone simulator that took a step's longest stall from 19 to 13 ms, and
/// hitches from one a step to one in three.
struct FocusChange: View {
    let session: CardSession
    let action: () -> Void

    var body: some View {
        Color.clear
            .onChange(of: session.focusedID) { action() }
            .accessibilityHidden(true)
    }
}
