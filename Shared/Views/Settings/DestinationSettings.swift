// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Where imports go and how they're filed, as the Mac's Destination pane and the iPad's
/// Destination page show it. A NAS or a folder, and how to reach it, change once checked; the name
/// and layout as soon as they change.
struct DestinationSettings: View {
    let sync: NASSync
    @State private var editor: DestinationEditor

    init(destinations: Destinations, sync: NASSync) {
        self.sync = sync
        _editor = State(initialValue: DestinationEditor(destinations: destinations, sync: sync))
    }

    private static let connectID = "connect"

    private var blockedReason: String? { editor.destinations.blockedReason }

    var body: some View {
        ScrollViewReader { scroll in
            BrandForm {
                if let blockedReason {
                    Section {
                        Label(blockedReason, systemImage: "lock")
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    Picker("Imports go to", selection: Binding(get: { editor.draft.kind }, set: { editor.choose($0) })) {
                        Text("A NAS").tag(Destination.Kind.smb)
                        Text("A folder").tag(Destination.Kind.folder)
                        Text("Photos").tag(Destination.Kind.photos)
                    }
                    .disabled(blockedReason != nil || editor.check.isRunning)
                    #if TEST_MODE
                    if Sandbox.isTestMode {
                        TestModeNote(editor.destinations.current.isConfigured
                                     ? "Test imports go to \(editor.destinations.current.testPlace)."
                                     : "Once this is set up, test imports go to a folder of their own in it.")
                    }
                    #endif
                }
                if isNAS, sync.isAvailable {
                    SharedNASSection(sync: sync)
                        .disabled(blockedReason != nil || editor.check.isRunning)
                }
                #if TEST_MODE
                if isNAS, Sandbox.isTestMode {
                    Section {
                        Toggle("Same on all my devices", isOn: .constant(false))
                            .disabled(true)
                        TestModeNote("Not used in Test Mode. It's back as it was when Test Mode ends.")
                    }
                }
                #endif
                if isPhotos {
                    Section {
                        Label("The Photos library on this \(Device.name)", systemImage: "photo.on.rectangle")
                        PhotosRawToggle()
                    } header: {
                        Text("Photos")
                    } footer: {
                        Text(photosFooter)
                    }
                } else {
                    Section {
                        SettingsField("Name", text: $editor.draft.name, prompt: isFolder ? editor.draft.folder?.name ?? "Optional" : "NAS")
                            .onSubmit { applyName() }
                        if isFolder {
                            FolderFields(folder: $editor.draft.folder, openCard: editor.destinations.openCard)
                        } else {
                            ServerFields(settings: $editor.draft.smb, password: $editor.password, shareNote: shareNote)
                        }
                    } header: {
                        Text(isFolder ? "Folder" : "NAS")
                    } footer: {
                        if isFolder {
                            Text(editor.draft.folder?.note ?? "A folder on an external drive, or in Dropbox, Google Drive, OneDrive or iCloud Drive.")
                        } else {
                            Text("Changes are used once Connect checks them.")
                        }
                    }
                    .disabled(blockedReason != nil || editor.check.isRunning)
                }
                Section {
                    Button {
                        Task { await editor.connect() }
                    } label: {
                        HStack {
                            Text(action)
                            if editor.check.isRunning {
                                Spacer()
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .disabled(blockedReason != nil || editor.check.isRunning || editor.problem != nil)
                    .id(Self.connectID)
                    if editor.check.hasRun {
                        ConnectionChecklist(check: editor.check)
                    }
                    if let refusal = editor.refusal {
                        ProblemText(refusal, announces: false)
                    }
                } header: {
                    Text(isNAS ? "Connection" : "Check")
                } footer: {
                    if editor.needsConnect, !editor.check.isRunning, editor.destinations.current.isConfigured {
                        Text("Until then, imports go to \(editor.destinations.current.summary).")
                    }
                }
                if !isPhotos {
                    Section {
                        LayoutPicker(
                            layout: Binding(get: { editor.draft.layout }, set: { layout in editor.applyAtOnce { $0.layout = layout } }),
                            folder: editor.draft.trimmed.place
                        )
                    } header: {
                        Text("Folder Layout")
                    } footer: {
                        Text("Only new imports are filed differently. Shots already there are still recognized.")
                    }
                    .disabled(blockedReason != nil || editor.check.isRunning)
                }
                if !isPhotos, PhotosOption.isAvailable {
                    PhotosSection(destination: editor.destinations.current)
                }
            }
            // The steps run below the fields, out of sight on a short sheet.
            .onChange(of: editor.check.isRunning) { _, running in
                if running { withAnimation(Motion.unlessReduced(.default)) { scroll.scrollTo(Self.connectID, anchor: .top) } }
            }
        }
        .announces(editor.refusal)
        .onChange(of: editor.destinations.current) { old, new in editor.follow(new, replacing: old) }
        .onDisappear {
            applyName()
            #if os(iOS)
            // SwiftUI may keep a popped page's state and show it again.
            editor.discard()
            #endif
        }
    }

    private var shareNote: String? {
        #if TEST_MODE
        guard Sandbox.isTestMode, editor.destinations.current.usesTestShare else { return nil }
        return "Test Mode uses the share “\(editor.destinations.current.smb.testShare)”, set in Testing."
        #else
        return nil
        #endif
    }

    @AppStorage(PhotosOption.rawKey) private var includesRaw = PhotosOption.includesRawByDefault

    private var photosFooter: String {
        let raw = includesRaw ? "" : " Only the JPEG or HEIF of a RAW pair is added, so that shot is left on the card when it's erased."
        return Destination.photosNote + raw
    }

    private var isFolder: Bool { editor.draft.kind == .folder }
    private var isPhotos: Bool { editor.draft.kind == .photos }
    private var isNAS: Bool { editor.draft.kind == .smb }

    private var action: String {
        if isPhotos { return editor.needsConnect ? "Use Photos" : "Check Access" }
        if isFolder { return editor.needsConnect ? "Use This Folder" : "Check Folder" }
        return editor.needsConnect ? "Connect" : "Check Connection"
    }

    private func applyName() {
        let name = editor.draft.name
        guard editor.draft.kind == editor.destinations.current.kind, name.trimmingCharacters(in: .whitespaces) != editor.destinations.current.name else { return }
        editor.applyAtOnce { $0.name = name }
    }
}
