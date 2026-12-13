// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// What this device is called in the app's wording, e.g. "Copied to this iPad".
nonisolated enum Device {
    #if os(macOS)
    static let isPhone = false
    static let name = "Mac"
    static let system = "macOS"
    static let settingsApp = "System Settings"
    #else
    /// Read from the hardware model rather than `UIDevice`, which can only be asked on the main
    /// thread, as the activity log names the device from any thread.
    static let isPhone: Bool = {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return simulated.hasPrefix("iPhone")
        }
        var size = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        var machine = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.machine", &machine, &size, nil, 0)
        return String(decoding: machine.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self).hasPrefix("iPhone")
    }()
    static let name = isPhone ? "iPhone" : "iPad"
    static let system = isPhone ? "iOS" : "iPadOS"
    static let settingsApp = "Settings"
    #endif
}
