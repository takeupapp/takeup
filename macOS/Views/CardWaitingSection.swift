// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ServiceManagement
import SwiftUI

/// Turns `CardWaiting` on and off, in Settings and during setup.
struct CardWaitingSection: View {
    let waiting: CardWaiting

    var body: some View {
        Section {
            Toggle("Open when a camera card is inserted", isOn: Binding(get: { waiting.isOn }, set: { waiting.set($0) }))
            if waiting.needsApproval {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Takeup is turned off in System Settings, under General → Login Items. Turn it on there for Takeup to open at login.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                }
            }
        } footer: {
            VStack(alignment: .leading) {
                Text("Takeup waits in the menu bar from login and opens when you insert a camera card. It also finishes uploads cut short by quitting or shutting down.")
                if let problem = waiting.problem {
                    ProblemText(problem, font: nil)
                }
            }
        }
        .onAppear { waiting.refresh() }
    }
}
