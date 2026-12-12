import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Controls for sending the activity log when reporting a problem: a share sheet on the iPad,
/// and Show in Finder and Share… on the Mac. Shown with `note`, so people know what they send.
struct ShareActivityLogButtons: View {
    static var note: String {
        (NAS.destination.kind == .smb
            ? "It includes your file names, and your NAS's address and user name."
            : "It includes your file and folder names, and the address and user name of any NAS used before.")
            + " Recent crash reports go with it."
    }

    var body: some View {
        let log = SharedActivityLog()
        #if os(macOS)
        Button("Show in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting(log.filesInFinder)
        }
        .disabled(log.isEmpty)
        #endif
        ShareLink(item: log, subject: Text("Takeup activity log"), preview: SharePreview("Takeup Activity Log")) {
            #if os(macOS)
            Text("Share…")
            #else
            Label("Share Activity Log", systemImage: "square.and.arrow.up")
            #endif
        }
        .disabled(log.isEmpty)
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
