// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

extension View {
    /// The label of a prominent button, in the colour that reads on the accent. A Mac window that
    /// isn't active draws the button grey instead, where that colour all but vanishes, so there it
    /// keeps the system's, as does a disabled button.
    func onAccentLabel() -> some View { modifier(OnAccentLabel()) }
}

private struct OnAccentLabel: ViewModifier {
    #if os(macOS)
    @Environment(\.appearsActive) private var appearsActive
    #endif

    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        #if os(macOS)
        content.foregroundStyle(appearsActive && isEnabled ? AnyShapeStyle(Color.onAccent) : AnyShapeStyle(.secondary))
        #else
        content.foregroundStyle(isEnabled ? AnyShapeStyle(Color.onAccent) : AnyShapeStyle(.secondary))
        #endif
    }
}
