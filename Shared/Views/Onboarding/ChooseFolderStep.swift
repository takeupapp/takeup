// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The folder imports go into, on a drive or kept by a cloud service's app.
struct ChooseFolderStep: View {
    @Bindable var flow: OnboardingFlow

    var body: some View {
        OnboardingPage(
            title: "Choose the import folder",
            message: "Imported shots go into this folder. Takeup never changes anything else in it.",
            canContinue: flow.draft.folder != nil,
            onContinue: { flow.next(after: .chooseFolder) }
        ) {
            Section {
                FolderFields(folder: $flow.draft.folder, openCard: flow.destinations.openCard)
            } footer: {
                if let note = flow.draft.folder?.note { Text(note) }
            }
        }
    }
}
