// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Copies a card's report, then says so and what's in it.
@Observable
final class CardReportCopier {
    private(set) var isWorking = false
    var copied = false

    func copy(_ card: URL) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        let text = await CardReport.make(of: card).text
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
        copied = true
    }
}

/// The open card's report, for the card menu.
struct CardReportButtons: View {
    let card: URL
    let copier: CardReportCopier

    var body: some View {
        Button("Copy Card Report", systemImage: "doc.on.clipboard") { Task { await copier.copy(card) } }
            .disabled(copier.isWorking)
        #if os(iOS)
        ShareLink(item: SharedCardReport(card: card), preview: SharePreview("Takeup Card Report")) {
            Label("Share Card Report", systemImage: "square.and.arrow.up")
        }
        #endif
    }
}

extension View {
    func cardReportAlert(_ copier: CardReportCopier) -> some View {
        @Bindable var copier = copier
        return alert("Card report copied", isPresented: $copier.copied) {
            Button("OK") {}
        } message: {
            Text("Paste it into a message to report a problem. It lists the card's folders, file names and sizes, and its free space. No photos are in it.")
        }
    }
}
