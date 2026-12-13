// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Signing in to the NAS: with a user name and password on the iPad, and on the Mac through the
/// Mac's own sign-in window, which keeps the password in the Keychain.
struct SignInStep: View {
    @Bindable var flow: OnboardingFlow

    var body: some View {
        OnboardingPage(
            title: "Sign in to \(flow.draft.displayName == "NAS" ? flow.address : flow.draft.displayName)",
            message: message,
            action: flow.isSigningIn ? "Signing In…" : "Sign In",
            canContinue: canContinue,
            isWorking: flow.isSigningIn,
            onContinue: {
                Task { if await flow.signIn() { flow.next(after: .signIn) } }
            }
        ) {
            Section {
                SettingsField("User", text: $flow.draft.smb.user, prompt: Device.name == "iPad" ? "Required" : "Optional")
                #if os(iOS)
                PasswordField(password: $flow.password, hasSaved: false)
                #endif
                if let problem = flow.signInProblem {
                    ProblemText(problem, announces: false)
                }
            }
        }
        .announces(flow.signInProblem)
    }

    private var message: String {
        #if os(iOS)
        "Use the user name and password you sign in to the NAS with. Once setup checks it works, the password is kept in this iPad's Keychain\(flow.sync?.isAvailable == true ? ", and in iCloud Keychain for your other devices" : "")."
        #else
        "The Mac asks for your NAS user name and password and which share to use, as Finder does, and keeps the password in your Keychain."
        #endif
    }

    private var canContinue: Bool {
        #if os(iOS)
        !flow.settings.user.isEmpty && !flow.password.isEmpty
        #else
        true
        #endif
    }
}
