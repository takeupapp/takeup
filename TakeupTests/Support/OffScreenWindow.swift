#if os(macOS)
import AppKit

extension NSWindow {
    /// Past the right edge of every screen, so a test's window lays out and draws without covering
    /// anything the person at the Mac is using.
    func orderFrontOffScreen() {
        let right = NSScreen.screens.map(\.frame.maxX).max() ?? 0
        setFrameOrigin(CGPoint(x: right + 200, y: 0))
        orderFrontRegardless()
    }
}
#endif
