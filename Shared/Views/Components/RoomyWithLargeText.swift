// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The system's usual sheet, or its larger one with the accessibility text sizes, where the usual
/// one's buttons leave only a line or two to read.
private struct RoomyWithLargeText: PresentationSizing {
    let isLarge: Bool

    func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
        let usual: AutomaticPresentationSizing = .automatic
        let larger: PagePresentationSizing = .page
        return isLarge ? larger.proposedSize(for: root, context: context) : usual.proposedSize(for: root, context: context)
    }
}

private struct RoomySheet: ViewModifier {
    @Environment(\.dynamicTypeSize) private var textSize

    func body(content: Content) -> some View {
        #if os(iOS)
        content.presentationSizing(RoomyWithLargeText(isLarge: textSize.isAccessibilitySize))
        #else
        content
        #endif
    }
}

extension View {
    /// For the first page of a sheet's navigation stack. Pages pushed onto it get the usual size whatever they ask for.
    func roomyWithLargeText() -> some View { modifier(RoomySheet()) }
}
