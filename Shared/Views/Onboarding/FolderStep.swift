// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The folder in the share imports go into, browsed from the NAS itself, with New Folder.
struct FolderStep: View {
    @Bindable var flow: OnboardingFlow

    @State private var store: (any NASStore)?
    /// The folder being looked in, relative to the share; empty for the share itself.
    @State private var folder = ""
    @State private var subfolders: [String]?
    @State private var problem: String?
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        OnboardingPage(
            title: "Choose the import folder",
            message: "Imported shots go into this folder in \(flow.settings.share). Takeup never changes anything else on the NAS.",
            action: folder.isEmpty ? "Use the Whole Share" : "Use “\(folder)”",
            canContinue: subfolders != nil,
            onContinue: {
                flow.draft.smb.importFolder = folder
                flow.next(after: .folder)
            }
        ) {
            if folder.isEmpty {
                Section {
                    Button {
                        Task { await useSuggested() }
                    } label: {
                        Label("Use \(suggested)", systemImage: "sparkles")
                    }
                } footer: {
                    Text("Suggested. Takeup makes the folders if they aren't there yet.")
                }
            }
            Section {
                if !folder.isEmpty {
                    Button {
                        open((folder as NSString).deletingLastPathComponent)
                    } label: {
                        Label("Back to \(parentName)", systemImage: "chevron.backward")
                    }
                }
                if let subfolders {
                    if subfolders.isEmpty {
                        Text("No folders here").foregroundStyle(.secondary)
                    }
                    ForEach(subfolders, id: \.self) { name in
                        Button {
                            open(path(name))
                        } label: {
                            HStack {
                                Image(systemName: "folder.fill").foregroundStyle(Color.lake)
                                    .accessibilityHidden(true)
                                Text(name).foregroundStyle(Color.primary)
                                Spacer()
                                Image(systemName: "chevron.forward").foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens the folder")
                    }
                } else if problem == nil {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Opening…").foregroundStyle(.secondary)
                    }
                }
                if let problem {
                    ProblemText(problem, announces: false)
                    if subfolders == nil {
                        Button("Try Again", systemImage: "arrow.clockwise") { Task { await list() } }
                    }
                }
                Button("New Folder…", systemImage: "folder.badge.plus") {
                    newName = ""
                    naming = true
                }
                .disabled(subfolders == nil)
            } header: {
                Text(folder.isEmpty ? flow.settings.share : "\(flow.settings.share)/\(folder)")
            }
        }
        .announces(problem)
        .alert("New Folder", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Make") { Task { await make(path(newName.trimmingCharacters(in: .whitespaces))) } }
                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty || newName.contains("/"))
        } message: {
            Text("In \(folder.isEmpty ? flow.settings.share : folder)")
        }
        .task {
            if store == nil { store = flow.makeStore() }
            folder = flow.settings.importFolder
            await list()
        }
        .onDisappear { store?.disconnect() }
    }

    private var suggested: String { flow.suggestedFolder }

    private var parentName: String {
        let parent = (folder as NSString).deletingLastPathComponent
        return parent.isEmpty ? flow.settings.share : (parent as NSString).lastPathComponent
    }

    private func path(_ name: String) -> String { NASPath.join(folder, name) }

    private func open(_ path: String) {
        folder = path
        Task { await list() }
    }

    private func list() async {
        guard let store else { return }
        subfolders = nil
        problem = nil
        let listing = folder
        do {
            let found = try await store.contents(of: listing).filter(\.isDirectory).map(\.name)
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            guard listing == folder else { return }
            subfolders = found
        } catch {
            guard listing == folder else { return }
            problem = "Couldn't open \(folder.isEmpty ? flow.settings.share : folder): \(error.localizedDescription)"
        }
    }

    @discardableResult
    private func make(_ path: String) async -> Bool {
        guard let store else { return false }
        problem = nil
        do {
            try await NASFolders.make(path, in: store)
            open(path)
            return true
        } catch {
            problem = "Couldn't make \(path): \(error.localizedDescription)"
            return false
        }
    }

    private func useSuggested() async {
        if await make(suggested) {
            flow.draft.smb.importFolder = suggested
            flow.next(after: .folder)
        }
    }
}
