// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

extension Font {
    /// For explanations and details under or beside something else. `.caption` is only 10 pt on the Mac.
    #if os(macOS)
    static let detail = Font.subheadline
    #else
    static let detail = Font.footnote
    #endif
}
