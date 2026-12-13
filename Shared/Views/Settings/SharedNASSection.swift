// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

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
                        .disabled(SharedNASAsking.shared.isUp)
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
            return "This NAS and its password are shared with your other devices through iCloud Keychain."
        }
        guard let nas = sync.shared?.nas else { return "Share this NAS and its password with your other devices through iCloud Keychain." }
        return "Your other devices use \(nas.summary). Turn this on to use it here too."
    }

    private func set(_ on: Bool) {
        if !on {
            sync.keepOwn()
        } else if let other = sync.turnOn() {
            review = SharedNASReview(other, sync: sync)
        }
    }
}
