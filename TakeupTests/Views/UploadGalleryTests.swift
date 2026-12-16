// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftUI
import Synchronization
import Testing
@testable import Takeup

/// Pictures of every state of importing and uploading, each in the app's whole window, for comparing
/// a redesign against what came before. Run with `Tools/upload-gallery.sh`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["TAKEUP_SCREENSHOTS"] != nil), .restoringDefaults(EraseMode.key, ImportsPanel.isShownKey))
struct UploadGalleryTests {
    @Test func sortingWhileCopyingAhead() async throws {
        try await Stage.run(copyAheadHeldAt: 0.45) { stage in
            try await until("copying ahead is partway") { CopyAhead.shared.state == .copying && CopyAhead.shared.progress > 0.3 }
            try await stage.show()
            try await stage.save("01-sorting-copying-ahead", "Sorting a card while it's copied ahead")
        }
    }

    @Test func copiedAhead() async throws {
        try await Stage.run(copyAheadHeldAt: 1) { stage in
            try await until("copying ahead is done") { CopyAhead.shared.state == .done }
            try await stage.show()
            try await stage.save("02-sorting-copied-ahead", "Sorting a card that has been copied ahead")
        }
    }

    @Test func planSheet() async throws {
        try await Stage.run(mode: .afterUpload) { stage in
            try await stage.show()
            stage.model.plan = stage.plan()
            try await stage.save("03-plan", "Import was pressed: the plan, before anything happens")
        }
    }

    @Test func copying() async throws {
        try await Stage.run { stage in
            stage.copies.hold(at: 0.4, of: stage.plan().bytesToCopy)
            try await stage.show()
            stage.start()
            try await until("40% is copied") { stage.importer.copyProgress >= 0.395 }
            try await stage.save("04-copying", "Copying the card, 40% done", dark: true)
        }
    }

    @Test func copiedUploading() async throws {
        try await Stage.run { stage in
            stage.store.hold(at: 0.3, of: stage.plan().importBytes)
            try await stage.show()
            stage.importer.startWorking()
            stage.start()
            try await stage.untilUploaded(0.3)
            try await stage.save("05a-card-receipt", "Copied and left as it is: the card's receipt, with the upload going on behind", dark: true)
            stage.importer.dismissCardReceipt()
            try await stage.save("05-uploading", "Copied, card left as it is, uploading at 30%", dark: true)
            #if os(macOS)
            try await stage.saveMenu("17c-menu-bar-uploading", "Menu bar window while uploading")
            #else
            if Device.isPhone { try await stage.savePhoneTabs("18a-uploading", "uploading") }
            #endif
        }
    }

    @Test func copiedWithUnreadableFiles() async throws {
        try await Stage.run(mode: .afterUpload) { stage in
            stage.copies.fail(reading: ["DSC_0105.JPG", "DSC_0112.JPG", "DSC_0121.JPG"])
            stage.store.hold(at: 0.3, of: stage.plan().importBytes)
            try await stage.show()
            stage.importer.startWorking()
            stage.start()
            try await until("it asks about the card") { stage.importer.step == .choosing }
            try #require(stage.importer.currentJob?.unread?.count == 3)
            try await stage.untilUploaded(0.25)
            try await stage.save("06-copied-unreadable", "Copied except three files the card wouldn't give up; asking about erasing")
        }
    }

    @Test func eraseAfterUploadUploading() async throws {
        try await Stage.run(mode: .afterUpload) { stage in
            stage.store.hold(at: 0.3, of: stage.plan().importBytes)
            try await stage.show()
            stage.importer.startWorking()
            stage.start()
            try await stage.untilUploaded(0.3)
            try #require(stage.importer.waitsToErase)
            try await stage.save("07a-receipt-keep-in", "Copied, to be erased once uploaded: the receipt says to keep the card in")
            stage.importer.dismissCardReceipt()
            try await stage.save("07-uploading-then-erase", "Copied, uploading at 30%, the card to be erased once it's all uploaded")
        }
    }

    @Test func uploadingFromTheCard() async throws {
        try await Stage.run { stage in
            stage.freeBytes = 1
            stage.store.hold(at: 0.3, of: stage.plan().importBytes)
            try await stage.show()
            stage.importer.startWorking()
            stage.start()
            try await until("it says to leave the card in") { stage.importer.step == .choosing && stage.importer.readsCard }
            try await stage.untilUploaded(0.3)
            try await stage.save("08a-uploading-from-card-sheet", "No room to copy first: the card has been read and is uploading")
            stage.importer.finish(.leave)
            stage.importer.dismissCardReceipt()
            try await until("the card's part is done") { stage.importer.step == .idle }
            try await stage.save("08b-uploading-from-card", "Uploading straight from the card, after Done")
        }
    }

    @Test func erasingNow() async throws {
        try await Stage.run(mode: .now) { stage in
            try await stage.show()
            stage.importer.startWorking()
            stage.start(asks: true)
            try await until("everything is uploaded") { stage.importer.history.count == 1 && stage.importer.activity == .idle }
            stage.store.holdLookups(after: 11)
            stage.pinStartTimes()
            stage.importer.finish(.eraseNow)
            try await until("the check is partway") { stage.importer.step == .cleaning && stage.importer.filesChecked >= 11 }
            try await stage.save("09a-erasing-now", "Erase Now: checking the card against its copies before deleting anything")
        }
    }

    @Test func erasingAfterUpload() async throws {
        try await Stage.run(mode: .afterUpload) { stage in
            let importer = stage.importer
            stage.store.holdLookups { @MainActor in importer.filesChecked >= 11 }
            try await stage.show()
            stage.importer.startWorking()
            stage.start()
            try await until("the check is partway", timeout: .seconds(120)) {
                if case .erasing = stage.importer.activity { stage.importer.filesChecked >= 11 } else { false }
            }
            stage.pinStartTimes()
            try await stage.save("09c-erasing-after-upload-receipt", "Uploaded, and checking the card before erasing it, with the card's receipt still up")
            stage.importer.dismissCardReceipt()
            try await stage.save("09b-erasing-after-upload", "Uploaded, and checking the card before erasing it")
        }
    }

    @Test func erasingGivenUp() async throws {
        try await Stage.run(mode: .afterUpload, backoff: [.milliseconds(50)]) { stage in
            let importer = stage.importer
            // Once it's uploaded, so only erasing is refused.
            stage.store.refuseLogin { @MainActor in !importer.history.isEmpty }
            try await stage.show()
            stage.importer.startWorking()
            stage.start()
            try await until("erasing is given up on", timeout: .seconds(120)) {
                stage.importer.history.first.map { stage.importer.hasGivenUp(on: $0.id) } ?? false
            }
            stage.importer.dismissCardReceipt()
            try await stage.save("09d-erasing-given-up", "The NAS refused the login before erasing, three rounds running: the card is left as it is", dark: true)
            #if os(macOS)
            try await stage.saveMenu("17f-menu-bar-erase-given-up", "Menu bar window with erasing a card given up on")
            #endif
        }
    }

    @Test func twoImports() async throws {
        try await Stage.run { stage in
            stage.store.hold(at: 0.3, of: stage.plan().importBytes)
            try await stage.show()
            stage.importer.startWorking()
            stage.start()
            try await stage.untilUploaded(0.3)
            try await until("the first card is done with") { stage.importer.step == .idle }
            let second = try stage.makeSecondCard()
            await stage.model.session.open(second)
            stage.start()
            try await until("the second is queued") { stage.importer.step == .idle && stage.importer.pendingJobs.count == 2 }
            stage.importer.dismissCardReceipt()
            try await stage.save("10-two-imports", "One card uploading at 30%, the next one copied and queued")
        }
    }

    @Test func destinationUnreachable() async throws {
        try await Stage.run { stage in
            stage.store.disconnect(at: 0.3, of: stage.plan().importBytes)
            try await stage.show()
            stage.importer.startWorking()
            stage.start()
            try await until("it waits") {
                if case .stopped(.waiting) = stage.importer.activity { true } else { false }
            }
            try FileManager.default.removeItem(at: stage.nas)
            await stage.model.refreshLibrary()
            stage.importer.dismissCardReceipt()
            try await stage.save("11-waiting", "The NAS went away partway through the upload")
            #if os(iOS)
            if Device.isPhone { try await stage.savePhoneTabs("18b-waiting", "waiting for the NAS") }
            #endif
        }
    }

    @Test func diskFull() async throws {
        try await Stage.run { stage in
            stage.store.fail(with: POSIXError(.ENOSPC), at: 0.3, of: stage.plan().importBytes)
            try await stage.show()
            stage.importer.startWorking()
            stage.start()
            try await until("it stops") {
                if case .stopped(let problem) = stage.importer.activity { problem.needsUser } else { false }
            }
            stage.importer.dismissCardReceipt()
            try await stage.save("12-disk-full", "The NAS filled up partway through the upload: trying again", dark: true)
            #if os(macOS)
            try await stage.saveMenu("17d-menu-bar-stopped", "Menu bar window with uploads stopped")
            #else
            if Device.isPhone { try await stage.savePhoneTabs("18c-stopped", "stopped") }
            #endif
        }
    }

    @Test func diskFullGivenUp() async throws {
        try await Stage.run(backoff: [.milliseconds(50)]) { stage in
            stage.store.fail(with: POSIXError(.ENOSPC), at: 0.3, of: stage.plan().importBytes)
            try await stage.show()
            stage.importer.startWorking()
            stage.start()
            try await until("it's given up on", timeout: .seconds(60)) { !stage.importer.givenUp.isEmpty }
            stage.importer.dismissCardReceipt()
            try await stage.save("12b-disk-full-given-up", "The NAS stayed full for three rounds: left until the user tries again", dark: true)
            #if os(macOS)
            try await stage.saveMenu("17e-menu-bar-given-up", "Menu bar window with an upload given up on")
            #else
            if Device.isPhone { try await stage.savePhoneTabs("18e-given-up", "given up") }
            #endif
        }
    }

    @Test func oneFileFailing() async throws {
        try await Stage.run { stage in
            stage.store.fail(uploading: "DSC_0110.JPG", with: FileTransfer.Failure.mismatch("DSC_0110.JPG"))
            try await stage.show()
            stage.importer.startWorking()
            stage.start()
            try await until("all but one arrive") {
                if case .stopped = stage.importer.activity { stage.importer.pendingJobs.first?.stagedCount == 1 } else { false }
            }
            stage.importer.dismissCardReceipt()
            try await stage.save("13-one-file-failing", "One file keeps failing; the rest have arrived")
        }
    }

    @Test func uploadedCardLeft() async throws {
        try await Stage.run { stage in
            try await stage.show()
            stage.importer.startWorking()
            stage.start()
            try await until("everything is uploaded") { stage.importer.history.count == 1 && stage.importer.activity == .idle }
            stage.pinStartTimes()
            try await stage.save("14a-uploaded-card-receipt", "Everything uploaded, the card left as it was, its receipt still up")
            stage.importer.dismissCardReceipt()
            try await stage.save("14-uploaded-card-left", "Everything uploaded, the card left as it was", dark: true)
            #if os(iOS)
            if Device.isPhone { try await stage.savePhoneTabs("18d-finished", "finished") }
            #endif
        }
    }

    @Test func uploadedCardErased() async throws {
        try await Stage.run(mode: .afterUpload) { stage in
            try await stage.show()
            stage.importer.startWorking()
            stage.start()
            try await until("the card is erased", timeout: .seconds(120)) {
                stage.importer.history.first?.card == .erased && stage.importer.activity == .idle
            }
            stage.pinStartTimes()
            try await stage.save("15a-uploaded-card-erased-receipt", "Everything uploaded and the card erased, its receipt still up")
            stage.importer.dismissCardReceipt()
            try await stage.save("15-uploaded-card-erased", "Everything uploaded and the card erased")
        }
    }

    @Test func cardPulled() async throws {
        // What was copied of a failed import is kept with the card's copies made ahead, so those have to be on.
        try await Stage.run(copyAheadHeldAt: 0.45) { stage in
            try await until("some is copied ahead") { CopyAhead.shared.state == .copying && CopyAhead.shared.progress > 0.3 }
            stage.copies.pull(stage.card, at: 0.3, of: stage.plan().bytesToCopy)
            try await stage.show()
            stage.start()
            try await until("the import fails") {
                if case .failed = stage.importer.step { true } else { false }
            }
            // As the app does once it notices the card has gone.
            stage.model.session.close()
            try await stage.save("16-card-pulled", "The card was pulled out while it was being copied")
        }
    }

    #if os(macOS)
    @Test func ejected() async throws {
        try await Stage.run(ejects: true) { stage in
            stage.store.hold(at: 0.3, of: stage.plan().importBytes)
            try await stage.show()
            stage.importer.startWorking()
            stage.start()
            try await stage.untilUploaded(0.3)
            try await until("the card is ejected") { stage.importer.doneCard?.isEjected == true }
            stage.model.session.close()
            try await stage.save("17-ejected-receipt", "Card ejected: its receipt, with the upload going on behind")
            stage.importer.dismissCardReceipt()
            // The window says how the upload goes only while Imports is closed.
            Sandbox.defaults.set(false, forKey: ImportsPanel.isShownKey)
            try await stage.save("17a-ejected-uploading", "Card ejected, no card open, Imports closed, upload at 30%")
            stage.store.release()
            try await until("everything is uploaded") { stage.importer.history.count == 1 && stage.importer.activity == .idle }
            stage.pinStartTimes()
            try await stage.save("17b-ejected-finished", "Card ejected, no card open, Imports closed, upload finished")
        }
    }
    #endif
}

private extension ImportPlan {
    var bytesToCopy: Int64 { importBytes + rejectBytes }
}

/// One state's card, destination, importer and window, taken down again afterwards.
@MainActor
private final class Stage {
    let model: AppModel
    let importer: Importer
    let store: GalleryStore
    let copies: GalleryCopier
    let card: URL
    let nas: URL
    let mode: EraseMode
    /// What the plan is told this device has free, so that the disk it runs on doesn't decide.
    var freeBytes: Int64 = 512_000_000_000

    private let base: URL
    private var window: TestWindow?

    #if os(macOS)
    static let platform = "mac"
    static let size = CGSize(width: 1440, height: 900)
    #else
    static var platform: String { Device.isPhone ? "iphone" : "ipad" }
    #endif

    private static var folder: URL {
        get throws {
            let root = try #require(ProcessInfo.processInfo.environment["TAKEUP_SCREENSHOTS"])
            let folder = URL(filePath: root, directoryHint: .isDirectory).appending(path: platform, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
    }

    static func run(
        mode: EraseMode = .never, ejects: Bool = false, copyAheadHeldAt: Double? = nil, backoff: [Duration] = Importer.backoff,
        _ body: (Stage) async throws -> Void
    ) async throws {
        let stage = try await Stage(mode: mode, ejects: ejects, copyAheadHeldAt: copyAheadHeldAt, backoff: backoff)
        do {
            try await body(stage)
        } catch {
            await stage.tearDown()
            throw error
        }
        await stage.tearDown()
    }

    private static let samples = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sample Shots/DCIM")

    private init(mode: EraseMode, ejects: Bool, copyAheadHeldAt: Double?, backoff: [Duration]) async throws {
        let sandbox = try #require(Sandbox.root)
        try #require(!Sandbox.isTestMode)
        self.mode = mode
        mode.save()
        Sandbox.defaults.set(true, forKey: ImportsPanel.isShownKey)

        nas = sandbox.appending(path: "NAS", directoryHint: .isDirectory)
        for folder in [nas, ImportRecord.folder, ImportRecord.staging, RejectedBin.root] where folder.fileExists {
            try FileManager.default.removeItem(at: folder)
        }
        var settings = NASSettings()
        // Its own address, so nothing remembered of the state before is taken to be here.
        settings.homeAddress = "\(UUID().uuidString).invalid"
        settings.share = "Photos"
        settings.importFolder = "Camera"
        let destination = Destination(name: "Studio NAS", smb: settings)
        NAS.live.set(destination)
        try FileManager.default.createDirectory(at: nas.appending(path: "Camera"), withIntermediateDirectories: true)

        let unresolved = URL.testFolder.appending(path: "gallery-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: unresolved, withIntermediateDirectories: true)
        // As the scanner spells its files' paths, which can't be resolved to match once the card is pulled.
        let canonical = try #require(try unresolved.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath)
        base = URL(filePath: canonical, directoryHint: .isDirectory)
        card = base.appending(path: "XT5_CARD1", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.samples, to: card.appending(path: "DCIM"))

        let root = base.appending(path: "Copied Ahead", directoryHint: .isDirectory)
        let ahead: CopyAhead
        if let fraction = copyAheadHeldAt {
            let gate = AheadGate(fraction: fraction)
            ahead = CopyAhead(root: { root }, floor: 0, isAllowed: { _ in true }) { file, copies, stopping in
                try await gate.wait(before: file, unless: stopping)
                try await CopyAhead.copy(file, into: copies, stopping: stopping)
            }
        } else {
            ahead = CopyAhead(root: { root }, floor: 0, isAllowed: { _ in false })
        }
        CopyAhead.shared = ahead

        let store = GalleryStore(base: MountedNAS(root: nas, importFolder: "Camera"))
        let copies = GalleryCopier()
        self.store = store
        self.copies = copies
        let target = NAS.Target(destination: destination, key: destination.key(testMode: false), store: store)
        importer = Importer(
            target: { _ in target }, retryDelay: .milliseconds(20), backoff: backoff,
            copyFile: { try await copies.copy($0, to: $1, progress: $2) },
            eraseSetting: { mode }, copyAhead: ahead, notify: { _, _ in },
            ejectsCard: { ejects }, eject: { _ in true }
        )
        model = AppModel(importer: importer)
        await model.open(card)
        let shots = model.session.items
        try #require(shots.count == 29)
        model.session.send(shots.filter { ["DSC_0103", "DSC_0108"].contains($0.stem) }.map(\.id), to: .nowhere)
    }

    private func tearDown() async {
        store.shutDown()
        copies.shutDown()
        window?.dismissWithSheets()
        window = nil
        await model.retire()
        CopyAhead.shared = CopyAhead()
        NAS.live.set(Destination.saved())
        try? FileManager.default.removeItem(at: base)
        try? await Task.sleep(for: .milliseconds(500))
    }

    func plan() -> ImportPlan {
        var plan = ImportPlan(session: model.session)
        plan.macFreeBytes = freeBytes
        return plan
    }

    func start(asks: Bool = false) {
        importer.start(plan(), eraseMode: mode, asks: asks)
    }

    func makeSecondCard() throws -> URL {
        let second = base.appending(path: "XT5_CARD2", directoryHint: .isDirectory)
        let folder = second.appending(path: "DCIM/101TAKUP", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for n in 113...124 {
            try FileManager.default.copyItem(
                at: Self.samples.appending(path: "100TAKUP/DSC_0\(n).JPG"),
                to: folder.appending(path: "DSC_0\(n + 200).JPG")
            )
        }
        return second
    }

    func untilUploaded(_ fraction: Double) async throws {
        try await until("\(Int(fraction * 100))% is uploaded", timeout: .seconds(120)) {
            guard case .uploading = importer.activity else { return false }
            return importer.uploadProgress >= fraction - 0.005
        }
    }

    /// History rows show when their import started.
    func pinStartTimes() {
        let time = Calendar.current.date(bySettingHour: 10, minute: 24, second: 0, of: .now)!
        importer.jobs = importer.jobs.map { job in
            var json = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as! [String: Any]
            json["started"] = time.timeIntervalSinceReferenceDate
            return try! JSONDecoder().decode(ImportRecord.self, from: JSONSerialization.data(withJSONObject: json))
        }
    }

    func show() async throws {
        #if os(macOS)
        let window = NSWindow.forTesting(size: Self.size, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView])
        window.toolbarStyle = .unified
        window.titleVisibility = .hidden
        let view = NSHostingView(rootView: ContentView(
            model: model, volumes: VolumeWatcher(), arrivals: CardArrivals(), mainWindow: MainWindow(), openWaitingCard: {}
        ).defaultAppStorage(Sandbox.defaults))
        view.sceneBridgingOptions = [.toolbars]
        view.sizingOptions = []
        window.contentView = view
        window.setContentSize(Self.size)
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontOffScreen()
        #else
        let window = try UIWindow.showing(PadContentView(model: model, access: CardAccess(), showingSettings: .constant(false)))
        window.overrideUserInterfaceStyle = .light
        #endif
        self.window = window
        try await Task.sleep(for: .seconds(2.5))
    }

    func save(_ name: String, _ caption: String, dark: Bool = false) async throws {
        let window = try #require(window)
        try await Task.sleep(for: .seconds(1.5))
        try write(window.picture(), name, caption)
        guard dark else { return }
        window.setDark(true)
        try await Task.sleep(for: .seconds(1.5))
        try write(window.picture(), "\(name)-dark", "\(caption) (dark)")
        window.setDark(false)
        try await Task.sleep(for: .seconds(0.8))
    }

    #if os(macOS)
    func saveMenu(_ name: String, _ caption: String) async throws {
        let size = CGSize(width: 280, height: 300)
        let view = NSHostingView(rootView: UploadsMenu(importer: importer, waitsForCards: false)
            .background(Color(nsColor: .windowBackgroundColor))
            .defaultAppStorage(Sandbox.defaults))
        let menu = NSWindow.forTesting(size: size)
        menu.appearance = NSAppearance(named: .aqua)
        menu.contentView = view
        menu.setContentSize(view.fittingSize)
        menu.orderFrontOffScreen()
        defer { menu.close() }
        try await Task.sleep(for: .seconds(1))
        menu.setContentSize(view.fittingSize)
        view.layoutSubtreeIfNeeded()
        try write(view.png(), name, caption)
    }
    #else
    func savePhoneTabs(_ name: String, _ state: String) async throws {
        let window = try #require(window)
        try write(window.picture(), "\(name)-1-status", "Card tab with the status line, \(state)")
        let tabs = try #require(window.rootViewController.flatMap(Self.tabBarController))
        tabs.selectedIndex = 1
        try await Task.sleep(for: .seconds(2))
        try write(window.picture(), "\(name)-2-imports", "Imports tab, \(state)")
        tabs.selectedIndex = 0
    }

    private static func tabBarController(in controller: UIViewController) -> UITabBarController? {
        if let tabs = controller as? UITabBarController { return tabs }
        return controller.children.lazy.compactMap(tabBarController).first
    }
    #endif

    private func write(_ png: Data, _ name: String, _ caption: String) throws {
        let folder = try Self.folder
        try png.write(to: folder.appending(path: "\(name).png"))
        let captions = folder.appending(path: "captions.tsv")
        let line = Data("\(name).png\t\(caption)\n".utf8)
        if let handle = try? FileHandle(forWritingTo: captions) {
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } else {
            try line.write(to: captions)
        }
    }
}

#if os(macOS)
private extension NSView {
    func bitmap() throws -> NSBitmapImageRep {
        layoutSubtreeIfNeeded()
        let rep = try #require(bitmapImageRepForCachingDisplay(in: bounds))
        cacheDisplay(in: bounds, to: rep)
        return rep
    }

    func png() throws -> Data {
        try #require(try bitmap().representation(using: .png, properties: [:]))
    }
}

private extension NSWindow {
    func setDark(_ dark: Bool) {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        self.appearance = appearance
        attachedSheet?.appearance = appearance
    }

    func dismissWithSheets() {
        if let sheet = attachedSheet { endSheet(sheet) }
        close()
    }

    /// The window with its toolbar, and any sheet or alert drawn over it where it sits.
    func picture() throws -> Data {
        let base = try snapshot()
        var sheets: [NSWindow] = []
        var next = attachedSheet
        while let sheet = next {
            sheets.append(sheet)
            next = sheet.attachedSheet
        }
        let width = base.width, height = base.height
        let scale = CGFloat(width) / frame.width
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.draw(base, in: bounds)
        for sheet in sheets {
            context.setFillColor(CGColor(gray: 0, alpha: 0.18))
            context.addPath(CGPath(roundedRect: bounds, cornerWidth: 16 * scale, cornerHeight: 16 * scale, transform: nil))
            context.fillPath()
            var rect = sheet.frame.offsetBy(dx: -frame.minX, dy: -frame.minY)
            // Off screen, a sheet can be left wherever it began sliding in from.
            rect.origin.x = (frame.width - rect.width) / 2
            rect.origin.y = min(max(rect.origin.y, 0), frame.height - rect.height)
            let scaled = rect.applying(CGAffineTransform(scaleX: scale, y: scale))
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -8 * scale), blur: 24 * scale, color: CGColor(gray: 0, alpha: 0.3))
            context.draw(try sheet.snapshot(), in: scaled)
            context.restoreGState()
        }
        let image = try #require(context.makeImage())
        return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    private static var isScreenLocked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    /// As the window server draws it, since glass and materials are missing from a view's own drawing.
    /// Looked up by name as the SDK no longer declares it; a process may capture its own windows.
    private func snapshot() throws -> CGImage {
        // The window server draws nothing for a capture while the screen is locked: the view's own
        // drawing then, which lacks glass and materials but shows everything else.
        if Self.isScreenLocked {
            let view = try #require(contentView?.superview ?? contentView)
            view.layoutSubtreeIfNeeded()
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            return try #require(rep.cgImage)
        }
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let symbol = try #require(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"))
        let capture = unsafeBitCast(symbol, to: Capture.self)
        let onlyThisWindow: UInt32 = 1 << 3, withoutShadow: UInt32 = 1 << 0
        let image = capture(.null, onlyThisWindow, UInt32(windowNumber), withoutShadow)
        return try #require(image?.takeRetainedValue())
    }
}
#else
private extension UIWindow {
    func setDark(_ dark: Bool) {
        overrideUserInterfaceStyle = dark ? .dark : .light
    }

    func dismissWithSheets() {
        rootViewController?.dismiss(animated: false)
        isHidden = true
        rootViewController = nil
    }

    func picture() -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(bounds: bounds, format: format).pngData { _ in
            drawHierarchy(in: bounds, afterScreenUpdates: true)
        }
    }
}
#endif

/// Copies ahead up to a share of the card's bytes, then holds until it's stopped.
private actor AheadGate {
    private let fraction: Double
    private var copied: Int64 = 0

    init(fraction: Double) { self.fraction = fraction }

    func wait(before file: CardFile, unless stopping: Flag) async throws {
        let total = await CopyAhead.shared.totalBytes
        while fraction < 1, Double(copied + file.size) > fraction * Double(total) {
            guard !stopping.isSet else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(50))
        }
        copied += file.size
    }
}

/// Copies from the card as the app does, until it's told to stop partway or find files unreadable.
private nonisolated final class GalleryCopier: Sendable {
    private enum End { case hold, pull(URL) }
    private struct State {
        var copied: Int64 = 0
        var limit: Int64?
        var end = End.hold
        var unreadable: Set<String> = []
        var isShutDown = false
    }

    private let state = Mutex(State())

    func hold(at fraction: Double, of total: Int64) {
        state.withLock { $0.limit = Int64((Double(total) * fraction).rounded(.up)) }
    }

    func pull(_ card: URL, at fraction: Double, of total: Int64) {
        state.withLock {
            $0.limit = Int64(Double(total) * fraction)
            $0.end = .pull(card)
        }
    }

    func fail(reading names: Set<String>) {
        state.withLock { $0.unreadable = names }
    }

    func shutDown() {
        state.withLock { $0.isShutDown = true }
    }

    @concurrent
    func copy(_ source: URL, to destination: URL, progress: @escaping @Sendable (Int64) -> Void) async throws -> String {
        let size = Int64(source.fileSize ?? 0)
        let now = state.withLock { $0 }
        if now.unreadable.contains(source.lastPathComponent) { throw FileTransfer.Unreadable(underlying: POSIXError(.EIO)) }
        if let limit = now.limit, now.copied + size > limit {
            progress(limit - now.copied)
            if case .pull(let card) = now.end {
                try FileManager.default.moveItem(at: card, to: card.deletingLastPathComponent().appending(path: "pulled out"))
                throw FileTransfer.Unreadable(underlying: POSIXError(.EIO))
            }
            while !state.withLock({ $0.isShutDown }) { try await Task.sleep(for: .milliseconds(50)) }
            throw CancellationError()
        }
        let hash = try await Importer.copyFile(source, to: destination, progress: progress)
        state.withLock { $0.copied += size }
        return hash
    }
}

/// A folder standing in for the NAS, which can stop partway through an upload in different ways.
private nonisolated final class GalleryStore: ForwardingNAS {
    let base: MountedNAS

    private enum End {
        case hold, disconnect
        case fail(any Error & Sendable)
    }
    private struct State {
        var sent: Int64 = 0
        var files = 0
        var limit: Int64?
        var tripped = false
        var end = End.hold
        var failing: (name: String, error: any Error & Sendable)?
        var isConnected = true
        var isShutDown = false
        var lookupsLeft: Int?
        var holdsLookups: (@Sendable () async -> Bool)?
        var refusesLogin: (@Sendable () async -> Bool)?
    }

    private let state = Mutex(State())

    init(base: MountedNAS) { self.base = base }

    func hold(at fraction: Double, of total: Int64) { stop(at: fraction, of: total, .hold) }
    func disconnect(at fraction: Double, of total: Int64) { stop(at: fraction, of: total, .disconnect) }
    func fail(with error: any Error & Sendable, at fraction: Double, of total: Int64) { stop(at: fraction, of: total, .fail(error)) }

    private func stop(at fraction: Double, of total: Int64, _ end: End) {
        state.withLock {
            $0.limit = Int64((Double(total) * fraction).rounded(.up))
            $0.end = end
        }
    }

    func fail(uploading name: String, with error: any Error & Sendable) {
        state.withLock { $0.failing = (name, error) }
    }

    func holdLookups(after count: Int) {
        state.withLock { $0.lookupsLeft = count }
    }

    func holdLookups(when condition: @escaping @Sendable () async -> Bool) {
        state.withLock { $0.holdsLookups = condition }
    }

    struct LoginRefused: NeedsUser {
        var errorDescription: String? { "The NAS refused the login. Check the password in Settings." }
    }

    func refuseLogin(when condition: @escaping @Sendable () async -> Bool) {
        state.withLock { $0.refusesLogin = condition }
    }

    func release() { state.withLock { $0.limit = nil } }
    func shutDown() { state.withLock { $0.isShutDown = true } }

    var isConnected: Bool { state.withLock { $0.isConnected } && base.isConnected }

    func connect() async throws {
        guard state.withLock({ $0.isConnected && !$0.isShutDown }) else { throw UploadProblem.NotConnected() }
        if let refuses = state.withLock({ $0.refusesLogin }), await refuses() { throw LoginRefused() }
    }

    func item(at path: String) async throws -> NASItem? {
        var holds = state.withLock { state in
            guard let left = state.lookupsLeft else { return false }
            guard left > 0 else { return true }
            state.lookupsLeft = left - 1
            return false
        }
        if !holds, let condition = state.withLock({ $0.holdsLookups }) {
            holds = await condition()
        }
        if holds {
            while !state.withLock({ $0.isShutDown }) { try await Task.sleep(for: .milliseconds(50)) }
            throw UploadProblem.NotConnected()
        }
        return try await base.item(at: path)
    }

    func upload(_ file: URL, to path: String, hash: String, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let size = Int64(file.fileSize ?? 0)
        let now = state.withLock { state in
            if let limit = state.limit, state.sent + size > limit { state.tripped = true }
            return state
        }
        guard now.isConnected, !now.isShutDown else { throw POSIXError(.ENOTCONN) }
        if let failing = now.failing, failing.name == file.lastPathComponent { throw failing.error }
        var reported: Int64 = 0
        if let limit = now.limit, now.tripped {
            switch now.end {
            case .fail(let error):
                throw error
            case .disconnect:
                state.withLock { $0.isConnected = false }
                throw POSIXError(.ENOTCONN)
            case .hold:
                reported = max(0, limit - now.sent)
                progress(reported)
                while state.withLock({ $0.limit != nil && !$0.isShutDown }) { try await Task.sleep(for: .milliseconds(50)) }
                guard !state.withLock({ $0.isShutDown }) else { throw POSIXError(.ENOTCONN) }
            }
        }
        let skip = Mutex(reported)
        try await base.upload(file, to: path, hash: hash) { count in
            let more = skip.withLock { skip in
                let used = min(skip, count)
                skip -= used
                return count - used
            }
            if more > 0 { progress(more) }
        }
        state.withLock {
            $0.sent += size
            $0.files += 1
        }
    }
}
