// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

extension Binding where Value == Bool {
    /// Whether `value` holds anything, for an alert or sheet that's up for as long as it does.
    /// Dismissing clears it.
    init<Wrapped>(isSet value: Binding<Wrapped?>) {
        self.init(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }
}
