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
    static let isPhone = model.hasPrefix("iPhone")
    static let name = isPhone ? "iPhone" : "iPad"
    static let system = isPhone ? "iOS" : "iPadOS"
    static let settingsApp = "Settings"
    #endif

    /// The hardware model, e.g. "iPad16,3" or "Mac16,1": the same for everyone who has one.
    static let model: String = {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        #if os(macOS)
        let key = "hw.model"
        #else
        let key = "hw.machine"
        #endif
        var size = 0
        sysctlbyname(key, nil, &size, nil, 0)
        var value = [CChar](repeating: 0, count: size)
        sysctlbyname(key, &value, &size, nil, 0)
        return String(decoding: value.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }()

    static var systemVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }
}
