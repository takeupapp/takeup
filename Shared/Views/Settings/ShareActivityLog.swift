// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Controls for sending the activity log when reporting a problem: a share sheet on the iPad,
/// and Show in Finder and Share… on the Mac. Shown with `note`, so people know what they send.
struct ShareActivityLogButtons: View {
    @State private var isEmpty = false

    static var note: String {
        (NAS.destination.kind == .smb
            ? "The log contains the names of your files, and your NAS's address and user name."
            : "The log contains the names of your files and of the folder they go to, and the address and user name of any NAS used earlier.")
            + " Apple's reports of any recent crashes or freezes are shared with it."
    }

    var body: some View {
        let log = SharedActivityLog()
        #if os(macOS)
        Button("Show in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting(log.filesInFinder)
        }
        .disabled(isEmpty)
        #endif
        ShareLink(item: log, subject: Text("Takeup activity log"), preview: SharePreview("Takeup Activity Log")) {
            #if os(macOS)
            Text("Share…")
            #else
            Label("Share Activity Log", systemImage: "square.and.arrow.up")
            #endif
        }
        .disabled(isEmpty)
        .task { isEmpty = log.isEmpty }
    }
}

/// `ShareActivityLogButtons` as a settings section, with the note below.
struct ShareActivityLogSection: View {
    var body: some View {
        Section {
            ShareActivityLogButtons()
        } header: {
            Text("Activity Log")
        } footer: {
            Text(ShareActivityLogButtons.note)
        }
    }
}
