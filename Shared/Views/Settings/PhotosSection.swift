import SwiftUI

/// Settings → Photos: whether shots are added to the Photos library as well, once they're imported:
/// every keeper, or those marked with P. With Photos as the destination, only whether RAW files go
/// too. Turning it on asks for access to add to Photos.
struct PhotosSection: View {
    var destination = NAS.destination

    @AppStorage(PhotosOption.key) private var isOn = false
    @AppStorage(PhotosOption.everyKey) private var addsEvery = false
    @AppStorage(PhotosOption.rawKey) private var includesRaw = PhotosOption.includesRawByDefault
    @State private var refused = false

    private var isDestination: Bool { destination.kind == .photos }

    var body: some View {
        Section {
            if isDestination {
                Toggle("Include RAW files", isOn: $includesRaw)
            } else {
                Toggle("Also add to Photos", isOn: Binding(get: { isOn && PhotosOption.isAvailable }, set: turn))
                    .disabled(!PhotosOption.isAvailable)
                if isOn, PhotosOption.isAvailable {
                    Picker("Add", selection: $addsEvery) {
                        Text("Every keeper").tag(true)
                        Text("Marked shots").tag(false)
                    }
                    Toggle("Include RAW files", isOn: $includesRaw)
                }
            }
        } header: {
            Text("Photos")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(explanation)
                if refused {
                    Text(PhotosLibrary.NotAllowed().localizedDescription).foregroundStyle(.red)
                }
            }
        }
    }

    private var explanation: String {
        if isDestination {
            let raw = includesRaw
                ? "Shots taken as RAW and JPEG or HEIF go to Photos as a pair."
                : "Only the JPEG or HEIF of a RAW pair goes to Photos. Its RAW file stays on the card, and so does the shot when the card is erased."
            return "Imports go to Photos, so every keeper is added. \(raw)\(testNote)"
        }
        guard PhotosOption.isAvailable else { return "Shots aren't added to Photos with the sample shots." }
        guard isOn else {
            return "Add every keeper, or shots you choose, to your Photos library as well as importing them, so you can edit them on your other devices."
        }
        #if os(macOS)
        let key = "Press P"
        #else
        let key = "In Select mode, tap Add to Photos, or press P,"
        #endif
        let which = addsEvery ? "Every keeper is added" : "\(key) to mark a shot. Each is added"
        let raw = includesRaw ? " Shots taken as RAW and JPEG or HEIF go to Photos as a pair." : " Only the JPEG or HEIF of a RAW pair goes to Photos."
        return "\(which) once it's \(destination.located), with its original file name.\(raw)\(testNote)"
    }

    private var testNote: String {
        #if TEST_MODE
        if Sandbox.isTestMode, !TestPhotos.shared.usesRealLibrary { return " In Test Mode they go to a folder of Test Mode's own instead; see Testing." }
        #endif
        return ""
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
