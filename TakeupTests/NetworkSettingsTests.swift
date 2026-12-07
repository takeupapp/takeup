import SwiftUI
import Testing
@testable import Takeup

@MainActor
struct NetworkSettingsTests {
    /// The Mac's Settings window stays open, so the page outlasts a folder being used for a while.
    @Test func anAddressChangedWhileAFolderWasInUseIsNotPutBack() async throws {
        let root = URL.testFolder.appending(path: "drive-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var nas = Destination()
        nas.smb.homeAddress = "127.0.0.1:9"
        nas.smb.awayAddress = "127.0.0.1:10"
        nas.smb.share = "Photos"
        let live = LiveDestination(nas, testMode: false) { _ in UnsetNAS() }
        let destinations = Destinations(live: live, defaults: try .forTesting(), passwords: .forTesting(), unfinished: { [] })
        let window = try show(NetworkSettings(destinations: destinations))
        defer { close(window) }
        try await Task.sleep(for: .milliseconds(300))

        try destinations.apply(Destination(kind: .folder, smb: nas.smb, folder: FolderPlace(choosing: root, card: nil)))
        try await Task.sleep(for: .milliseconds(300))
        // Back to the NAS, with another device's change taken at once, as `NASSync` does.
        try destinations.apply(nas)
        nas.smb.awayAddress = "127.0.0.1:11"
        try destinations.apply(nas)
        // Edits apply once typing has paused for a second.
        try await Task.sleep(for: .milliseconds(1600))
        #expect(destinations.current == nas)
    }

    #if os(macOS)
    private func show(_ view: some View) throws -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 520, height: 560), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFrontRegardless()
        return window
    }

    private func close(_ window: NSWindow) { window.close() }
    #else
    private func show(_ view: some View) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        return window
    }

    private func close(_ window: UIWindow) { window.isHidden = true }
    #endif
}

/// Here as only one suite at a time can have elements made.
extension ShotAccessibilityTests {
    @Test func aSlowCheckOfAnEarlierAddressIsIgnored() async throws {
        var nas = Destination()
        nas.smb.homeAddress = "home.invalid"
        nas.smb.awayAddress = "slow.invalid"
        nas.smb.share = "Photos"
        let live = LiveDestination(nas, testMode: false) { _ in UnsetNAS() }
        let destinations = Destinations(live: live, defaults: try .forTesting(), passwords: .forTesting(), unfinished: { [] })
        let asked = Flag(), release = Flag(), ended = Flag()
        let window = try await AccessibleWindow(NetworkSettings(destinations: destinations) { address in
            guard address == "slow.invalid" else { return address == "away.invalid" }
            asked.set(true)
            while !release.isSet { try? await Task.sleep(for: .milliseconds(5)) }
            ended.set(true)
            return false
        })
        defer { window.close() }
        func isShown(_ text: String) -> Bool {
            window.elements.contains { $0.label?.contains(text) == true || $0.value?.contains(text) == true }
        }
        try #require(asked.isSet)
        #expect(isShown("Checking…"))

        nas.smb.awayAddress = "away.invalid"
        try destinations.apply(nas)
        try await Task.sleep(for: .milliseconds(600))
        #expect(isShown("//away.invalid/Photos"))

        release.set(true)
        try await Task.sleep(for: .milliseconds(600))
        #expect(ended.isSet)
        #expect(isShown("//away.invalid/Photos"))
    }
}
