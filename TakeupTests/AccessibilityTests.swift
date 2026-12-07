import Foundation
import SwiftUI
import Testing
@testable import Takeup

@MainActor
struct SpokenShotTests {
    private func shot(_ stem: String, _ extensions: [String], kind: MediaKind = .photo, duration: Double? = nil) -> MediaItem {
        let files = extensions.map { CardFile(url: URL(filePath: "/card/\(stem).\($0)"), size: 1) }
        return MediaItem(id: stem, stem: stem, files: files, kind: kind, captureDate: .now, displayFile: files[0], aspectRatio: 1.5, duration: duration)
    }

    @Test func aShotSaysItsNameKindAndFormats() {
        let nas = Destination(name: "Attic")
        #expect(SpokenShot(item: shot("DSCF0412", ["HIF", "RAF"]), bucket: .selected, destination: nas).name == "DSCF0412, photo, HIF and RAF")
        #expect(SpokenShot(item: shot("DSC_0107", ["MOV"], kind: .video, duration: 14.2), bucket: .selected, destination: nas).name == "DSC_0107, video, MOV, 14 seconds")
        #expect(SpokenShot(item: shot("DSC_0108", ["NEF", "XMP", "XMP"]), bucket: .selected, destination: nas).name == "DSC_0108, photo, NEF and XMP")
    }

    @Test func aShotSaysWhereItStands() {
        let nas = Destination(name: "Attic")
        let item = shot("DSCF0412", ["HIF", "RAF"])
        #expect(SpokenShot(item: item, bucket: .selected, destination: nas).standing == "Keeper")
        #expect(SpokenShot(item: item, bucket: .selected, isPast: true, destination: nas).standing == "Imported")
        #expect(SpokenShot(item: item, bucket: .rejected, destination: nas).standing == "Rejected")
        #expect(SpokenShot(item: item, bucket: .onNAS, destination: nas).standing == "Already on Attic")
        #expect(SpokenShot(item: item, bucket: .selected, alreadyOnNAS: [item.files[0]], destination: nas).standing
            == "Keeper, HIF already on Attic, only RAF will import")
    }
}

struct ProgressMilestoneTests {
    @Test func aShortJobSaysNothingOfItsProgress() {
        let start = ContinuousClock.now
        var milestones = ProgressMilestones(started: start)
        let said = stride(from: 0.0, through: 1, by: 0.05).compactMap { milestones.reached($0, at: start + .seconds($0 * 9)) }
        #expect(said.isEmpty)
    }

    @Test func aLongJobSaysEachQuarterOnceAndNotTheEnd() {
        let start = ContinuousClock.now
        var milestones = ProgressMilestones(started: start)
        let said = stride(from: 0.0, through: 1, by: 0.01).compactMap { milestones.reached($0, at: start + .seconds($0 * 600)) }
        #expect(said == [25, 50, 75])
    }

    @Test func quartersCloserThanTenSecondsAreSkipped() {
        let start = ContinuousClock.now
        var milestones = ProgressMilestones(started: start)
        let said = stride(from: 0.0, through: 1, by: 0.01).compactMap { milestones.reached($0, at: start + .seconds($0 * 24)) }
        #expect(said == [50])
    }
}

/// The grid's and full screen's elements as VoiceOver gets them, and what's announced.
@MainActor
@Suite(.serialized)
final class ShotAccessibilityTests {
    private let session: CardSession
    private var said: [String] = []
    private let speak = Announcer.speak

    init() async throws {
        let root = URL.testFolder.appending(path: "card-\(UUID().uuidString)")
        let folder = root.appending(path: "DCIM/100_HEAR")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for n in 1...4 {
            let url = folder.appending(path: "HEAR000\(n).JPG")
            try Data(count: 100 + n).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(n) * 60)], ofItemAtPath: url.path)
        }
        session = CardSession(library: NASIndex(), rejects: RejectMemory(fileURL: root.appending(path: "rejects.json")))
        await session.open(root)
        // Other suites' cards are sorted at the same time.
        Announcer.speak = { [weak self] message, _ in if message.contains("HEAR") || message.contains("2 shots") { self?.said.append(message) } }
    }

    isolated deinit { Announcer.speak = speak }

    private func id(_ stem: String) throws -> MediaItem.ID {
        try #require(session.items.first { $0.stem == stem }).id
    }

    @Test func cullingShotsIsAnnounced() throws {
        session.mark([try id("HEAR0002")], rejected: true)
        session.mark([try id("HEAR0002")], rejected: false)
        session.undo()
        session.mark([try id("HEAR0003"), try id("HEAR0004")], rejected: true)
        #expect(said == ["HEAR0002 rejected", "HEAR0002 kept", "HEAR0002 rejected", "2 shots rejected"])
    }

    private struct Screen: View {
        let session: CardSession
        var body: some View {
            ZStack {
                CardWorkspace(session: session) { EmptyView() }
                if let item = session.item(session.fullScreenID) {
                    FullScreenView(session: session, item: item, bucket: session.bucket(of: item), alreadyOnNAS: [])
                }
            }
            .coordinateSpace(.named(LayoutTracker.space))
        }
    }

    @Test func shotsCanBeCulledWithActions() async throws {
        let window = try await AccessibleWindow(Screen(session: session))
        defer { window.close() }
        let shot = try id("HEAR0002")

        try await window.perform("Reject", on: "HEAR0002")
        #expect(session.allShots(in: .rejected).map(\.id) == [shot])
        #expect(try window.find("HEAR0002").value?.hasPrefix("Rejected") == true)

        try await window.perform("Keep", on: "HEAR0002")
        #expect(session.allShots(in: .rejected).isEmpty)

        #if os(macOS)
        // The cursor's shot is highlighted there, and Highlight adds to it as a Command-click does.
        session.highlightOnly(try id("HEAR0003"))
        try await Task.sleep(for: .milliseconds(300))
        #else
        try await window.perform("Highlight", on: "HEAR0003")
        #endif
        try await window.perform("Highlight", on: "HEAR0002")
        #expect(session.highlighted == [shot, try id("HEAR0003")])
        #expect(try window.find("HEAR0002").value?.contains("ighlighted") == true)
        try await window.perform("Reject 2 Shots", on: "HEAR0002")
        #expect(session.allShots(in: .rejected).count == 2)

        try await window.perform("View", on: "HEAR0001")
        #expect(session.fullScreenID == (try id("HEAR0001")))
        try await window.perform("Close", on: "Full screen")
        #expect(session.fullScreenID == nil)
    }

    /// The element stays where it was, and only what it says changes.
    @Test func aRejectKeepsItsPlaceAndSaysSo() async throws {
        let window = try await AccessibleWindow(Screen(session: session))
        defer { window.close() }
        let shots = { window.elements.compactMap(\.label).filter { $0.hasPrefix("HEAR") } }
        let before = shots()
        #expect(before.count == 4)
        session.mark([try id("HEAR0002")], rejected: true)
        try await Task.sleep(for: .milliseconds(300))
        #expect(shots() == before)
        #expect(try window.find("HEAR0002").value?.hasPrefix("Rejected") == true)
        #expect(try window.find("HEAR0003").value?.hasPrefix("Keeper") == true)
    }
}

/// What VoiceOver gets of one element.
@MainActor
struct SpokenElement {
    let label: String?
    let value: String?
    let isHeading: Bool
    let actions: [String: () -> Void]
}

/// A window whose elements are made as they are for VoiceOver, which SwiftUI otherwise doesn't do.
@MainActor
struct AccessibleWindow {
    #if os(macOS)
    private let window: NSWindow

    init(_ view: some View) async throws {
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        // Tall enough for every section, as shots out of sight have no elements yet.
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 1400), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: 900, height: 1400))
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(600))
    }

    func close() {
        window.close()
        NSApp.accessibilitySetValue(false, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
    }

    var elements: [SpokenElement] {
        // SwiftUI's elements answer these without conforming to NSAccessibilityProtocol.
        func walk(_ element: AnyObject) -> [SpokenElement] {
            let actions = (element.accessibilityCustomActions?() ?? nil) ?? []
            let spoken = SpokenElement(
                label: element.accessibilityLabel?() ?? nil,
                // A slider's is a number, which can't be read as the String that `accessibilityValue()` promises.
                value: (element as? NSObject)?.value(forKey: "accessibilityValue") as? String,
                isHeading: (element.accessibilityRole?() ?? nil)?.rawValue == "AXHeading",
                actions: Dictionary(actions.map { action in (action.name, { _ = action.handler?() }) }) { first, _ in first }
            )
            return [spoken] + ((element.accessibilityChildren?() ?? nil) ?? []).flatMap { walk($0 as AnyObject) }
        }
        return walk(window.contentView!)
    }
    #else
    private let window: UIWindow

    init(_ view: some View) async throws {
        let library = try #require(dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW))
        let enable = try #require(dlsym(library, "_AXSSetAutomationEnabled"))
        unsafeBitCast(enable, to: (@convention(c) (Int32) -> Void).self)(1)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(600))
    }

    func close() { window.isHidden = true }

    var elements: [SpokenElement] {
        func walk(_ element: NSObject) -> [SpokenElement] {
            let actions = element.accessibilityCustomActions ?? []
            let spoken = SpokenElement(
                label: element.accessibilityLabel,
                value: element.accessibilityValue,
                isHeading: element.accessibilityTraits.contains(.header),
                actions: Dictionary(actions.map { action in (action.name, { _ = action.actionHandler?(action) }) }) { first, _ in first }
            )
            let children = element.accessibilityElements ?? (element as? UIView)?.subviews ?? []
            return (element.isAccessibilityElement ? [spoken] : []) + children.compactMap { $0 as? NSObject }.flatMap(walk)
        }
        return walk(window)
    }
    #endif

    func find(_ label: String) throws -> SpokenElement {
        try #require(elements.first { $0.label?.hasPrefix(label) == true }, "No element \(label)")
    }

    func perform(_ name: String, on label: String) async throws {
        let element = try find(label)
        let action = try #require(element.actions[name], "\(label) can't \(name), only \(element.actions.keys.sorted())")
        action()
        try await Task.sleep(for: .milliseconds(600))
    }
}
