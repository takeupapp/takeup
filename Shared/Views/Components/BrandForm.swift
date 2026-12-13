// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// A grouped form on the brand's Paper, its rows on Surface, in place of the system's grays.
struct BrandForm<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Form {
            #if os(iOS)
            // A group hands the row background to each section, and each section to its rows.
            Group { content }.listRowBackground(Color.surface)
            #else
            // The Mac's grouped forms ignore `listRowBackground`; their rows are a tint of what's behind.
            content
            #endif
        }
        .formStyle(.grouped)
        .brandBackground()
    }
}

extension View {
    /// Paper behind a form, list or window, in place of the system background.
    func brandBackground() -> some View {
        scrollContentBackground(.hidden)
            .background(Color.paper)
    }
}
