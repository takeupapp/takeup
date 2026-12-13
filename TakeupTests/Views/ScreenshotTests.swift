#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import Takeup

/// Pictures of the Mac's grid and full screen over the sample shots, in a window of its own, for
/// looking over a change to how they look. Only with `TEST_RUNNER_TAKEUP_SCREENSHOTS` set to a
/// folder for the pictures:
///
///     TEST_RUNNER_TAKEUP_SCREENSHOTS=/tmp/takeup-shots Tools/test.sh mac TakeupTests/ScreenshotTests
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["TAKEUP_SCREENSHOTS"] != nil))
final class ScreenshotTests {
    private let session: CardSession
    private let window: NSWindow
    private let folder: URL
    private static let size = CGSize(width: 1180, height: 760)

    private struct Window: View {
        let session: CardSession
        var body: some View {
            ZStack {
                CardWorkspace(session: session) { EmptyView() }
                if let item = session.item(session.fullScreenID) {
                    FullScreenView(session: session, item: item, bucket: session.bucket(of: item), alreadyOnNAS: session.filesOnNAS(item))
                        .zIndex(1)
                }
            }
            .coordinateSpace(.named(LayoutTracker.space))
        }
    }

    init() async throws {
        folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["TAKEUP_SCREENSHOTS"]), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let root = URL.testFolder.appending(path: "shots-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let samples = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sample Shots/DCIM")
        try FileManager.default.copyItem(at: samples, to: root.appending(path: "DCIM"))
        Sandbox.defaults.set(true, forKey: PhotosOption.key)
        session = CardSession(library: NASIndex(), rejects: RejectMemory(fileURL: root.appending(path: "rejects.json")),
                              photos: PhotosPicks(fileURL: root.appending(path: "photos.json")))
        await session.open(root)
        let shots = session.displayOrder
        session.send([shots[2].id, shots[7].id], to: .nowhere)
        session.send([shots[1].id, shots[5].id], to: .destinationAndPhotos)
        window = NSWindow(contentRect: CGRect(origin: .zero, size: Self.size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Window(session: session).frame(width: Self.size.width, height: Self.size.height))
        window.orderFrontOffScreen()
        try await Task.sleep(for: .seconds(2))
    }

    isolated deinit {
        window.close()
        Sandbox.defaults.removeObject(forKey: PhotosOption.key)
    }

    private func save(_ name: String) async throws {
        try await Task.sleep(for: .seconds(1))
        let view = try #require(window.contentView)
        view.layoutSubtreeIfNeeded()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: folder.appending(path: "\(name).png"))
    }

    /// Over a tile, which shows its reject button.
    private func hover(_ id: MediaItem.ID) async throws {
        let tile = try #require(session.layout.tiles[id])
        let event = try #require(NSEvent.mouseEvent(
            with: .mouseMoved, location: CGPoint(x: tile.midX, y: Self.size.height - tile.midY), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 0, pressure: 0))
        NSApp.postEvent(event, atStart: false)
    }

    @Test func grid() async throws {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            session.highlightOnly(session.displayOrder[0].id)
            try await hover(session.displayOrder[3].id)
            try await save("mac-grid-\(appearance == .aqua ? "light" : "dark")")
        }
    }

    @Test func severalPickedOut() async throws {
        let shots = session.displayOrder
        session.highlightOnly(shots[3].id)
        session.click(shots[4].id, modifiers: .command)
        session.click(shots[6].id, modifiers: .command)
        try await save("mac-selection")
    }

    @Test func photosTab() async throws {
        session.tab = .photos
        try await save("mac-photos-tab")
    }

    @Test func fullScreen() async throws {
        for index in [1, 2, 4] {
            session.highlightOnly(session.displayOrder[index].id)
            session.toggleFullScreen()
            try await save("mac-full-screen-\(index)")
            session.toggleFullScreen()
            try await Task.sleep(for: .milliseconds(500))
        }
    }
}
#endif
