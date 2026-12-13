// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if TEST_MODE
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Where Test Mode's shots marked for Photos go, in Settings' Testing.
struct TestPhotosSection: View {
    @Bindable private var photos = TestPhotos.shared
    @AppStorage(PhotosOption.key) private var addsToPhotos = false
    @State private var refused = false

    var body: some View {
        Section {
            Toggle("Use the real Photos library", isOn: Binding(get: { photos.usesRealLibrary }, set: use))
            if !photos.usesRealLibrary {
                LabeledContent("Test Photos library", value: photos.shots == 0
                    ? "Empty"
                    : "\(photos.shots) \(photos.shots == 1 ? "shot" : "shots"), \(photos.bytes.formatted(.byteCount(style: .file)))")
                HStack {
                    #if os(macOS)
                    Button("Show in Finder") {
                        try? FileManager.default.createDirectory(at: TestPhotos.folder, withIntermediateDirectories: true)
                        NSWorkspace.shared.activateFileViewerSelecting([TestPhotos.folder])
                    }
                    #endif
                    Button("Empty", role: .destructive) { Task { await photos.empty() } }
                        .disabled(photos.shots == 0)
                }
            }
        } header: {
            Text("Photos")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(explanation)
                if refused { Text(PhotosLibrary.NotAllowed().localizedDescription).foregroundStyle(.red) }
            }
        }
        .task { await photos.refresh() }
    }

    private var explanation: String {
        let off = addsToPhotos ? "" : " Turn on Also add to Photos in Destination to mark shots with P."
        guard photos.usesRealLibrary else {
            return "Shots marked for Photos are copied to Test Mode's own folder instead, as Photos would take them, so nothing reaches iCloud.\(off)"
        }
        return "Test imports are added to your real Photos library and synced to iCloud. They went to the test share rather than the import folder, so a sync from Photos to the NAS would copy them there again. Delete them from Photos when you're done. This turns off when Takeup quits.\(off)"
    }

    private func use(_ real: Bool) {
        refused = false
        photos.usesRealLibrary = real
        guard real else { return }
        Task {
            if await !PhotosLibrary.requestAccess() {
                refused = true
                photos.usesRealLibrary = false
            }
        }
    }
}
#endif
