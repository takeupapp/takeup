// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

struct EraseModeTests {
    @Test func erasingIsOffUntilTurnedOn() throws {
        let defaults = try UserDefaults.forTesting()
        #expect(EraseMode.saved(in: defaults) == .never)
        EraseMode.afterUpload.save(to: defaults)
        #expect(EraseMode.saved(in: defaults) == .afterUpload)
        defaults.set("something else", forKey: EraseMode.key)
        #expect(EraseMode.saved(in: defaults) == .never)
    }
}
