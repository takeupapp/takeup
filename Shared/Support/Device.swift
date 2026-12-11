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
        return String(cString: machine).hasPrefix("iPhone")
    }()
    static let name = isPhone ? "iPhone" : "iPad"
    static let system = isPhone ? "iOS" : "iPadOS"
    static let settingsApp = "Settings"
    #endif
}
