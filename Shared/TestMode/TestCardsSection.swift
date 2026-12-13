// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if TEST_MODE
import SwiftUI

/// Makes test cards, and puts them in and pulls them out, in Settings' Testing.
struct TestCardsSection: View {
    @State private var cards = TestCards.shared
    @State private var contents = TestCardContents.mixed
    #if os(macOS)
    @State private var spare: [SpareCard] = []
    @State private var erasing: (card: SpareCard, holding: SpareCard.Contents)?
    #endif

    var body: some View {
        Section {
            Picker("Contents", selection: $contents) {
                ForEach(TestCardContents.allCases) { Text($0.title).tag($0) }
            }
            if let progress = cards.progress {
                ProgressView("Making a test card", value: progress)
            } else if isErasing {
                ProgressView("Erasing the card").controlSize(.small)
            } else {
                Button(cards.cards.contains { $0.contents == contents } ? "Make It Again" : "Make Test Card") { run { await cards.make(contents) } }
                    .disabled(cards.isBusy)
            }
            ForEach(cards.cards) { card in
                LabeledContent {
                    HStack(spacing: 16) {
                        if card.url == nil {
                            Button("Put In") { run { await cards.insert(card.contents) } }
                        } else {
                            Button("Pull Out") { run { await cards.pull(card.contents) } }
                        }
                        Button("Delete", role: .destructive) { run { await cards.delete(card.contents) } }
                    }
                    .testRowButtons()
                    .disabled(cards.isBusy)
                } label: {
                    Text(card.contents.cardName)
                    Text(card.contents.title)
                }
            }
            #if os(macOS)
            ForEach(spare) { card in
                LabeledContent {
                    Button("Erase and Fill…") { run { erasing = (card, await card.contents()) } }
                        .disabled(cards.isBusy || card.isLocked)
                } label: {
                    Text(card.name)
                    Text(card.isLocked ? "A real card, locked by the switch on its side" : "A real card (\(card.size.formatted(.byteCount(style: .file))))")
                }
            }
            #endif
            if let problem = cards.problem {
                Text(problem).font(.callout).foregroundStyle(.red)
            }
        } header: {
            Text("Test Cards")
        } footer: {
            Text(footer)
        }
        .task { await refresh() }
        #if os(macOS)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in run(refresh) }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in run(refresh) }
        .confirmationDialog("Erase everything on “\(erasing?.card.name ?? "")”?", isPresented: Binding(isSet: $erasing), presenting: erasing) { erasing in
            Button("Erase and Fill", role: .destructive) { run { await cards.format(erasing.card, with: contents) } }
            Button("Cancel", role: .cancel) {}
        } message: { erasing in
            Text("This is a real card (\(erasing.card.size.formatted(.byteCount(style: .file)))). \(Self.loss(erasing.holding)) Then “\(contents.title)” is put on it.")
        }
        #endif
    }

    private var isErasing: Bool {
        #if os(macOS)
        cards.isErasing
        #else
        false
        #endif
    }

    #if os(macOS)
    private static func loss(_ holding: SpareCard.Contents) -> String {
        guard holding.files > 0 else { return "Takeup found no files on it." }
        let files = "\(holding.files.formatted()) \(holding.files == 1 ? "file" : "files") (\(holding.bytes.formatted(.byteCount(style: .file))))"
        let newest = holding.newest.map { ", the newest from \($0.formatted(date: .abbreviated, time: .omitted))" } ?? ""
        return "It holds \(files)\(newest), which can't be brought back."
    }
    #endif

    private var footer: String {
        #if os(macOS)
        "A test card is a disk image with made-up shots that acts as a camera card. Pull Out takes it away at once, even while it's being copied. A real card shows here too if its name starts with \(Sandbox.cardPrefix), to erase and fill with the contents chosen above."
        #else
        "A test card is a folder of made-up shots that acts as a camera card. Put one in, then close Settings to see it. Pull Out takes it away at once, even while it's being copied."
        #endif
    }

    private func refresh() async {
        await cards.refresh()
        #if os(macOS)
        spare = Sandbox.folder == nil ? SpareCard.all() : []
        #endif
    }

    private func run(_ work: @escaping () async -> Void) { Task { await work() } }
}

extension View {
    /// On the iPad, a tap anywhere in a row presses every button in it, unless they have this style.
    func testRowButtons() -> some View {
        #if os(iOS)
        buttonStyle(.borderless)
        #else
        self
        #endif
    }
}
#endif
