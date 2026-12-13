// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// In Destination, below where imports go: whether shots go to the Photos library as well, and
/// whether a keeper goes there unless taken off or only once sent. Turning it on asks for access to
/// add to Photos. With Photos as the destination, Destination shows only `PhotosRawToggle`.
struct PhotosSection: View {
    let destination: Destination

    @AppStorage(PhotosOption.key) private var isOn = false
    @AppStorage(PhotosOption.everyKey) private var addsEvery = false
    @State private var refused = false

    var body: some View {
        Section {
            Toggle("Also add to Photos", isOn: Binding(get: { isOn && PhotosOption.isAvailable }, set: turn))
                .disabled(!PhotosOption.isAvailable)
            if isOn, PhotosOption.isAvailable {
                Picker("New keepers", selection: $addsEvery) {
                    Text("Go to Photos too").tag(true)
                    Text("Stay off Photos").tag(false)
                }
                PhotosRawToggle()
                #if TEST_MODE
                if Sandbox.isTestMode, !TestPhotos.shared.usesRealLibrary {
                    TestModeNote("Added to Test Mode's own folder instead, set in Testing.")
                }
                #endif
            }
        } header: {
            Text("Photos")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(explanation)
                if refused {
                    ProblemText(PhotosLibrary.NotAllowed().localizedDescription, font: nil)
                }
            }
        }
    }

    private var explanation: String {
        guard PhotosOption.isAvailable else { return "Shots aren't added to Photos with the sample shots." }
        guard isOn else { return "Add shots to your Photos library too, to edit and share them on your other devices." }
        #if os(macOS)
        let how = "Click a shot's Photos button or press P"
        #else
        let how = "Tap a shot's Photos button"
        #endif
        return addsEvery ? "Every keeper goes to Photos too. \(how) to keep one off." : "\(how) to add it to Photos."
    }

    private func turn(_ on: Bool) {
        refused = false
        guard on else {
            isOn = false
            return
        }
        isOn = true
        #if TEST_MODE
        // Test Mode's own library needs no access, and asks when it's told to use the real one.
        if Sandbox.isTestMode, !TestPhotos.shared.usesRealLibrary { return }
        #endif
        Task {
            if await !PhotosLibrary.requestAccess() {
                refused = true
                isOn = false
            }
        }
    }
}

/// Whether a RAW file goes to Photos with its JPEG or HEIF, as one photo.
struct PhotosRawToggle: View {
    @AppStorage(PhotosOption.rawKey) private var includesRaw = PhotosOption.includesRawByDefault

    var body: some View {
        Toggle("Include RAW files", isOn: $includesRaw)
    }
}
