import SwiftUI

/// The folder imports go into, on a drive or kept by a cloud service's app.
struct ChooseFolderStep: View {
    @Bindable var flow: OnboardingFlow

    var body: some View {
        OnboardingPage(
            title: "Choose the import folder",
            message: "Imported shots go into this folder, in folders by date. Takeup never changes anything else in it.",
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
