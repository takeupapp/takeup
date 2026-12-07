import SwiftUI

/// "Same on all my devices" in Destination, with any change from another device still to be decided on.
struct SharedNASSection: View {
    let sync: NASSync

    @State private var review: SharedNASReview?
    @State private var confirmsStopping = false

    var body: some View {
        Section {
            Toggle("Same on all my devices", isOn: Binding(get: { sync.isOn }, set: set))
                // On one row, as a section gives what's attached to it to each of its rows.
                .sheet(item: $review) { SharedNASSheet(review: $0) }
                .task { await sync.watch(every: .seconds(5)) }
            if let offer = sync.offer {
                LabeledContent("Changed on \(offer.source)") {
                    Button("Review…") { review = SharedNASReview(offer, sync: sync) }
                }
            }
            if !sync.isOn, sync.shared?.nas != nil {
                Button("Stop Sharing on All Devices…", role: .destructive) { confirmsStopping = true }
                    .confirmationDialog("Stop sharing the NAS on all your devices?", isPresented: $confirmsStopping, titleVisibility: .visible) {
                        Button("Stop Sharing", role: .destructive) { sync.stopSharing() }
                    } message: {
                        Text("The NAS and its password are removed from iCloud Keychain. Each device keeps the NAS it uses now.")
                    }
            }
        } footer: {
            Text(footer)
        }
    }

    private var footer: String {
        if sync.isOn {
            return "Your devices share this NAS and its password through iCloud Keychain, and ask before changing where imports go. Turn this off to use a different NAS on this \(Device.name)."
        }
        guard let nas = sync.shared?.nas else { return "This \(Device.name) has its own NAS settings." }
        return "This \(Device.name) has its own NAS settings. Your other devices use \(nas.summary). Turn this on to use it here too."
    }

    private func set(_ on: Bool) {
        if !on {
            sync.keepOwn()
        } else if let other = sync.turnOn() {
            review = SharedNASReview(other, sync: sync)
        }
    }
}
