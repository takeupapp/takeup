// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// At the top of Settings while Test Mode is on, or switched and waiting for Takeup to reopen.
struct TestModeBanner: View {
    #if TEST_MODE
    @AppStorage(Sandbox.testModeKey) private var testMode = false
    #endif

    var body: some View {
        #if TEST_MODE
        if let wording = Self.wording(testMode: testMode) {
            HStack(spacing: 10) {
                Image(systemName: "testtube.2")
                    .font(.body.weight(.semibold))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(wording.title).font(.callout.weight(.semibold))
                    Text(wording.detail).font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.marigoldBadgeText)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.marigoldBadge, in: .rect(cornerRadius: Radius.inner))
            .accessibilityElement(children: .combine)
        }
        #else
        EmptyView()
        #endif
    }

    /// Whether the banner says anything, for a container that would otherwise leave room for it.
    static func isShown(testMode: Bool) -> Bool {
        #if TEST_MODE
        wording(testMode: testMode) != nil
        #else
        false
        #endif
    }

    #if TEST_MODE
    private static func wording(testMode: Bool) -> (title: String, detail: String)? {
        switch (Sandbox.isTestMode, testMode) {
        case (true, true): ("Test Mode is on", "Only \(Sandbox.cardPrefix)… cards open, and their imports are removed once checked.")
        case (true, false): ("Test Mode ends when Takeup next opens", "Until then, settings marked with the test tube apply.")
        case (false, true): ("Test Mode starts when Takeup next opens", "Quit Takeup and open it again to start.")
        case (false, false): nil
        }
    }
    #endif
}

/// Beside a setting, says what Test Mode does in its place. The same mark wherever Test Mode changes
/// something, so it's clear what's real and what isn't.
struct TestModeNote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Label {
            Text(text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "testtube.2")
                .foregroundStyle(.marigold)
                .accessibilityLabel("Test Mode")
        }
        .font(.callout)
    }
}
