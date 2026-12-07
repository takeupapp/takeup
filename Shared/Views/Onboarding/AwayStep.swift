import SwiftUI

/// How to reach the NAS away from home, if at all.
struct AwayStep: View {
    @Bindable var flow: OnboardingFlow
    @State private var problem: String?

    var body: some View {
        OnboardingPage(
            title: "Away from home",
            message: "Optional. If you reach your NAS away from home through Tailscale or a VPN, give its address there, and Takeup uploads wherever you are.",
            action: flow.settings.awayAddress.isEmpty ? "Skip" : "Continue",
            onContinue: { flow.next(after: .away) }
        ) {
            Section {
                NetworkFields(settings: $flow.draft.smb, problem: $problem)
            } footer: {
                Text(NetworkFields.explanation)
            }
        }
    }
}
