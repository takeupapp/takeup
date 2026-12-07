import Foundation

/// What this device is called in the app's wording, e.g. "Copied to this iPad".
nonisolated enum Device {
    #if os(macOS)
    static let name = "Mac"
    static let system = "macOS"
    static let settingsApp = "System Settings"
    #else
    static let name = "iPad"
    static let system = "iPadOS"
    static let settingsApp = "Settings"
    #endif
}
