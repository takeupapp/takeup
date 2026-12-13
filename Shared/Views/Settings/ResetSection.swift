// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// "Reset Takeup…" in Settings, which goes back to setup.
struct ResetSection: View {
    /// Closes Settings, to show setup in the window.
    let close: () -> Void

    /// Nil where there's no window to show setup in.
    @Environment(AppHost.self) private var host: AppHost?
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    @State private var isConfirming = false

    var body: some View {
        // Sample shots have Start Over.
        if let host, !SampleShots.isOn {
            let blockedReason = host.model.resetBlockedReason
            Section {
                Button("Reset Takeup…", role: .destructive) {
                    host.model.sync.refresh()
                    isConfirming = true
                }
                .disabled(blockedReason != nil || host.isSwitching)
                .alert("Reset Takeup on this \(Device.name)?", isPresented: $isConfirming) {
                    Button("Reset", role: .destructive) { reset(host) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(message(host.model))
                }
                if Sandbox.isTestMode, let blockedReason {
                    TestModeNote(blockedReason)
                }
            } footer: {
                if !Sandbox.isTestMode {
                    Text(blockedReason ?? "Clears Takeup's settings on this \(Device.name) and sets it up again.")
                }
            }
        }
    }

    private func message(_ model: AppModel) -> String {
        let next = if let nas = model.sync.shared?.nas, nas.isConfigured {
            "You can use the NAS your devices share, \(nas.summary), or set up something else."
        } else {
            "You'll need to set up where imports go again."
        }
        return "This clears its settings and starts setup again. \(next) Your photos, past imports, rejected shots and other devices aren't changed."
    }

    private func reset(_ host: AppHost) {
        Task {
            // The Mac's Settings window doesn't close while its alert is still closing, and the setup
            // sheet is dropped while the iPad's Settings is.
            try? await Task.sleep(for: .milliseconds(500))
            close()
            try? await Task.sleep(for: .milliseconds(500))
            await host.reset()
            #if os(macOS)
            openWindow(id: "main")
            #endif
        }
    }
}
