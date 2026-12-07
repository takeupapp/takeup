import SwiftUI

/// "After importing a card" as a section of a form, for Settings and onboarding: each choice
/// with what it does spelled out below. Saved as soon as it's changed.
struct EraseModeSection: View {
    let destination: Destination

    @AppStorage(EraseMode.key) private var mode = EraseMode.default

    var body: some View {
        Section {
            Picker("After importing a card", selection: $mode) {
                ForEach(EraseMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text("After Importing a Card")
        } footer: {
            Text(mode.explanation(at: destination))
        }
    }
}

/// The same choice as one row and its explanation, for the import sheet.
struct EraseModePicker: View {
    let destination: Destination
    /// Off when the import is uploaded straight from the card, so there's never a copy to erase it for
    /// before then. A saved Erase Now then counts as Erase After Upload, and is kept for next time.
    var allowsNow = true

    @AppStorage(EraseMode.key) private var mode = EraseMode.default

    private var choices: [EraseMode] { EraseMode.allCases.filter { allowsNow || $0 != .now } }
    private var shown: EraseMode { !allowsNow && mode == .now ? .afterUpload : mode }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Spelled out: iPadOS leaves a menu picker's own label out.
            HStack {
                Text("The card").font(.body.weight(.medium))
                Spacer()
                Picker("The card after importing", selection: Binding(get: { shown }, set: { mode = $0 })) {
                    ForEach(choices) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }
            // A menu's title doesn't wrap.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            // Room for the longest, as the iPad's sheet keeps the size it opened with.
            ZStack(alignment: .topLeading) {
                ForEach(choices) { choice in
                    Text(choice.explanation(at: destination))
                        .fixedSize(horizontal: false, vertical: true)
                        .opacity(choice == shown ? 1 : 0)
                        .accessibilityHidden(choice != shown)
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }
}
