// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI
import Testing
@testable import Takeup

#if os(macOS)
typealias TestWindow = NSWindow

extension NSWindow {
    /// An empty window for `host(_:)` to fill.
    static func forTesting(size: CGSize, styleMask: NSWindow.StyleMask = .borderless) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: styleMask, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    /// With settings read from the sandbox, as `HostedView` has them in the app: otherwise every
    /// `@AppStorage` in `view` is the developer's own.
    func host(_ view: some View) {
        contentView = NSHostingView(rootView: view.defaultAppStorage(Sandbox.defaults))
    }

    /// Past the right edge of every screen, so a test's window lays out and draws without covering
    /// anything the person at the Mac is using.
    func orderFrontOffScreen() {
        let right = NSScreen.screens.map(\.frame.maxX).max() ?? 0
        setFrameOrigin(CGPoint(x: right + 200, y: 0))
        orderFrontRegardless()
    }

    /// A window showing `view`, out of sight.
    static func showing(_ view: some View, size: CGSize, styleMask: NSWindow.StyleMask = .borderless) throws -> NSWindow {
        let window = forTesting(size: size, styleMask: styleMask)
        window.host(view)
        window.orderFrontOffScreen()
        return window
    }

    func dismiss() { close() }
}
#else
typealias TestWindow = UIWindow

extension UIWindow {
    /// A window showing `view` with settings read from the sandbox, as `HostedView` has them in the
    /// app. It fills the screen, whatever `size` a Mac's would be.
    static func showing(_ view: some View, size: CGSize = .zero) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view.defaultAppStorage(Sandbox.defaults))
        window.makeKeyAndVisible()
        return window
    }

    func dismiss() { isHidden = true }
}
#endif
