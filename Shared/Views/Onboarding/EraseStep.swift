import SwiftUI

/// What happens to a card once it's imported: nothing, unless chosen here.
struct EraseStep: View {
    let flow: OnboardingFlow

    var body: some View {
        OnboardingPage(
            title: "After importing",
            message: "Takeup leaves cards as they are unless you choose otherwise. You can change this later in Settings or for each import.",
            onContinue: { flow.next(after: .erase) }
        ) {
            EraseModeSection(destination: flow.draft)
            #if os(macOS)
            CardWaitingSection(waiting: .shared)
            #endif
        }
    }
}
