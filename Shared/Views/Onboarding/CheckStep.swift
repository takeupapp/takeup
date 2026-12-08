import SwiftUI

/// The connection check, which must pass before the destination is used.
struct CheckStep: View {
    @Bindable var flow: OnboardingFlow
    let close: () -> Void

    var body: some View {
        OnboardingPage(
            title: "Check",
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
                    Text(refusal).font(.callout).foregroundStyle(.red)
                }
            } footer: {
                if flow.check.hasRun, !flow.check.isRunning, !flow.check.passed {
                    Text(flow.using == nil ? "Go back to change what's wrong, then check again."
                        : "Fix what's wrong and check again, or go back to set up something else.")
                }
            }
            if flow.using != nil { EraseModeSection(destination: flow.draft) }
        }
        .announces(flow.refusal)
        .task { if !flow.isChecked, flow.canCheck { await flow.runCheck() } }
    }

    private var message: String {
        let draft = flow.draft.trimmed
        if draft.kind == .photos { return "Takeup asks to add to Photos. It never asks to see what's there." }
        return "Takeup makes sure it can \(draft.kind == .smb ? "reach" : "open") \(draft.place.isEmpty ? "the share" : draft.place), and writes and deletes a small hidden file there."
    }
}
