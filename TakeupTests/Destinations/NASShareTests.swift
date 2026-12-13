// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

struct NASShareTests {
    @Test func hiddenAndAdminSharesAreLeftOut() {
        let listed = ["photos", "IPC$", "ADMIN$", "C$", "print$", "Media", "homes", ""].map { NASShare(name: $0, comment: "") }
        #expect(NASShare.choosable(listed).map(\.name) == ["homes", "Media", "photos"])
    }

    @Test func sharesAreSortedAsFinderWouldAndListedOnce() {
        let listed = ["Share10", "share2", "Share2", "Backup"].map { NASShare(name: $0, comment: "") }
        #expect(NASShare.choosable(listed).map(\.name) == ["Backup", "share2", "Share10"])
    }
}
