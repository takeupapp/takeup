// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

extension Data {
    /// `count` bytes in which byte i is (i + seed) % 251, built by doubling: byte by byte takes a
    /// tenth of a second a megabyte in a debug build.
    nonisolated static func counting(_ count: Int, from seed: UInt8 = 0) -> Data {
        var data = Data((0..<251).map { UInt8(($0 + Int(seed)) % 251) })
        while data.count < count { data.append(data) }
        data.removeLast(data.count - count)
        return data
    }
}
