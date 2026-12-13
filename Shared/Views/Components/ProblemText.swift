// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// What went wrong, in red, and said to VoiceOver, which would otherwise only find it by looking.
struct ProblemText: View {
    private let text: String
    private let font: Font?
    private let announces: Bool

    /// `font` is nil in a footer, which has its own; `announces` is false where the page it's on
    /// already says its problem with `announces(_:)`.
    init(_ text: String, font: Font? = .callout, announces: Bool = true) {
        self.text = text
        self.font = font
        self.announces = announces
    }

    var body: some View {
        Text(text)
            .font(font)
            .foregroundStyle(.red)
            .onAppear(perform: say)
            .onChange(of: text) { say() }
    }

    private func say() {
        if announces { Announcer.say(text, .important) }
    }
}
