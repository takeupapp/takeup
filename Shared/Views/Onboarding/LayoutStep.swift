import SwiftUI

/// How shots are filed inside the import folder.
struct LayoutStep: View {
    @Bindable var flow: OnboardingFlow

    var body: some View {
        OnboardingPage(
            title: "Folder layout",
            message: "Takeup files each shot by the date it was taken. You can change this later in Settings; shots already imported stay where they are.",
            onContinue: { flow.next(after: .layout) }
        ) {
            Section {
                LayoutPicker(layout: $flow.draft.layout, folder: flow.draft.trimmed.place)
            }
        }
    }
}
