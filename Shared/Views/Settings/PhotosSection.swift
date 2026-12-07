import SwiftUI

/// Settings → Photos: lets shots be marked with P to be added to the Photos library as well, once
/// they're imported. Turning it on asks for access to add to Photos.
struct PhotosSection: View {
    @AppStorage(PhotosOption.key) private var isOn = false
    @AppStorage(PhotosOption.rawKey) private var includesRaw = false
    @State private var refused = false

    var body: some View {
        Section {
            Toggle("Add chosen shots to Photos", isOn: Binding(get: { isOn && PhotosOption.isAvailable }, set: turn))
                .disabled(!PhotosOption.isAvailable)
            if isOn, PhotosOption.isAvailable {
                Toggle("Include RAW files", isOn: $includesRaw)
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
        guard PhotosOption.isAvailable else { return "Shots aren't added to Photos with the sample shots." }
        guard isOn else {
            return "Choose shots to add to your Photos library as well as importing them, so you can edit them on your other devices."
        }
        #if os(macOS)
        let key = "Press P"
        #else
        let key = "In Select mode, tap Add to Photos, or press P,"
        #endif
        let raw = includesRaw ? " Shots taken as RAW and JPEG or HEIF go to Photos as a pair." : " Only the JPEG or HEIF of a RAW pair goes to Photos."
        return "\(key) to mark a shot. Each is added once it's \(NAS.destination.located), with its original file name.\(raw)\(testNote)"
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
