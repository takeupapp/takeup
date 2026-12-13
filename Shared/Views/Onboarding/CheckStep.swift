// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The connection check, which must pass before the destination is used, with how imports are
/// filed and what happens to the card, both already set to what most people want.
struct CheckStep: View {
    @Bindable var flow: OnboardingFlow
    let close: () -> Void

    var body: some View {
        OnboardingPage(
            title: "Almost done",
            message: message,
            action: flow.check.isRunning ? "Checking…" : flow.isChecked ? "Start Using Takeup" : flow.check.hasRun ? "Check Again" : "Check",
            canContinue: flow.check.hasRun || flow.canCheck,
            isWorking: flow.check.isRunning,
            onContinue: {
                if flow.isChecked {
                    if flow.finish() { close() }
                } else {
                    Task { await flow.runCheck() }
                }
            }
        ) {
            if flow.asksForPassword {
                Section {
                    if flow.asksForUser {
                        SettingsField("User", text: $flow.draft.smb.user, prompt: "Required")
                    } else {
                        LabeledContent("User", value: flow.settings.user)
                    }
                    PasswordField(password: $flow.password, hasSaved: false)
                } footer: {
                    Text("Use the password you sign in to the NAS with.")
                }
            }
            Section {
                ConnectionChecklist(check: flow.check)
                if let refusal = flow.refusal {
                    ProblemText(refusal, announces: false)
                }
            } footer: {
                if flow.check.hasRun, !flow.check.isRunning, !flow.check.passed {
                    Text(flow.using == nil ? "Go back to change what's wrong, then check again."
                        : "Fix what's wrong and check again, or go back to set up something else.")
                }
            }
            Section {
                // Another device's NAS keeps the filing it was set up with there.
                if flow.using == nil, flow.draft.kind != .photos {
                    Picker("Folders", selection: $flow.draft.layout) {
                        ForEach(ImportLayout.presets, id: \.self) { layout in
                            Text(layout.title).tag(layout)
                        }
                    }
                    .pickerStyle(.menu)
                }
                EraseModePicker(destination: flow.draft)
            } header: {
                Text("Importing")
            } footer: {
                Text(footer)
            }
            #if os(macOS)
            CardWaitingSection(waiting: .shared)
            #endif
        }
        .announces(flow.refusal)
        .task { if !flow.isChecked, flow.canCheck { await flow.runCheck() } }
    }

    private var message: String {
        let draft = flow.draft.trimmed
        if draft.kind == .photos { return "Takeup asks to add to Photos. It never asks to see what's there." }
        return "Takeup makes sure it can \(draft.kind == .smb ? "reach" : "open") \(draft.place.isEmpty ? "the share" : draft.place), and writes and deletes a small hidden file there."
    }

    private var footer: String {
        var lines: [String] = []
        if flow.using == nil, flow.draft.kind != .photos {
            lines.append("A shot lands at \(flow.draft.layout.examplePath(folder: flow.draft.trimmed.place, date: .now)).")
        }
        lines.append("You can change these in Settings, and the card for each import.")
        if flow.draft.kind == .smb, flow.using == nil {
            lines.append("To upload away from home through Tailscale or a VPN, add its address in Settings → Network.")
        }
        return lines.joined(separator: " ")
    }
}
