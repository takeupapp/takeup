// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if TEST_MODE
import SwiftUI

/// Makes things go wrong, in Settings' Testing.
struct TestFaultsSection: View {
    let destination: Destination
    @Bindable private var faults = TestFaults.shared

    init(destination: Destination) { self.destination = destination }

    private var places: [TestFaults.Place] { TestFaults.Place.allCases.filter { destination.kind == .smb || $0 != .refused } }

    var body: some View {
        Section {
            Picker("Card", selection: $faults.card) {
                Text("Works").tag(TestFaults.Card?.none)
                ForEach(TestFaults.Card.allCases) { Text($0.title).tag($0) }
            }
            Picker("Destination", selection: $faults.place) {
                Text("Works").tag(TestFaults.Place?.none)
                ForEach(places) { Text($0.title).tag($0) }
            }
            Toggle("Slow everything down", isOn: $faults.isSlow)
            Toggle("Photos refuses access", isOn: $faults.refusesPhotos)
        } header: {
            Text("Make Things Go Wrong")
        } footer: {
            Text("“Partway” is after \(TestFaults.filesFirst) files. Only test cards made here can be pulled out. Set these back to Works and Takeup carries on. They also stop when it quits.")
        }
    }
}
#endif
