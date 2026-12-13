// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI
import UniformTypeIdentifiers

/// The folder imports go to, and choosing another, as Settings and onboarding show it.
struct FolderFields: View {
    @Binding var folder: FolderPlace?
    let openCard: () -> URL?

    @State private var choosing = false
    @State private var problem: String?
    /// Wide enough for the symbol at any text size.
    @ScaledMetric private var symbolWidth: CGFloat = 24

    var body: some View {
        if let folder {
            HStack(spacing: 12) {
                Image(systemName: Destination(kind: .folder, folder: folder).symbol)
                    .foregroundStyle(Color.lake)
                    .frame(width: symbolWidth)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(folder.place)
                    if let service = folder.service {
                        Text("Through \(service.uploader)").font(.detail).foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityElement(children: .combine)
        }
        Button(folder == nil ? "Choose Folder…" : "Choose Another Folder…", systemImage: "folder") { choose() }
            #if os(iOS)
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let url): Task { await use(url) }
                case .failure(let error): problem = error.localizedDescription
                }
            }
            #endif
        if let problem {
            ProblemText(problem)
        }
    }

    private func choose() {
        problem = nil
        #if os(macOS)
        Task {
            if let url = await NSOpenPanel.chooseFolder("Choose the folder imports go into") { await use(url) }
        }
        #else
        choosing = true
        #endif
    }

    private func use(_ url: URL) async {
        do {
            folder = try await Self.place(at: url, card: openCard())
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Off the main actor, as the system may first ask to let Takeup into the folder.
    @concurrent
    private static func place(at url: URL, card: URL?) async throws -> FolderPlace {
        try FolderAccess.choose(url, card: card)
    }
}

#if os(macOS)
extension NSOpenPanel {
    /// Not `.fileImporter`, whose panel has no New Folder.
    static func chooseFolder(_ message: String, prompt: String = "Choose") async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = prompt
        panel.message = message
        let response = if let window = NSApp.keyWindow { await panel.beginSheetModal(for: window) } else { await panel.begin() }
        return response == .OK ? panel.url : nil
    }
}
#endif
