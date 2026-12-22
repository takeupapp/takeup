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
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["TAKEUP_SCREENSHOTS"] != nil),
       .restoringDefaults(EraseMode.key, ImportsPanel.isShownKey, PhotosOption.key, Stage.settingsPaneKey))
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
            stage.hideStatus()
            try await stage.save("04b-copying-hidden", "Copying the card, 40% done, with the status screen closed")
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
            stage.hideStatus()
            try await stage.save("05-uploading", "Copied, card left as it is, uploading at 30%", dark: true)
            stage.reopenStatus()
            try await stage.save("05b-status-reopened", "Uploading at 30%, the status screen opened again from the status bar", dark: true)
            stage.hideStatus()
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
            stage.hideStatus()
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
            stage.hideStatus()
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
            // By files checked rather than lookups, as each file is looked up before and after it's read.
            let importer = stage.importer
            stage.store.holdLookups { @MainActor in importer.filesChecked >= 11 }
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
            stage.hideStatus()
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
            stage.hideStatus()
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
            stage.hideStatus()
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
            stage.hideStatus()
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
            stage.hideStatus()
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
            stage.hideStatus()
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
            stage.hideStatus()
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
            stage.hideStatus()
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
            stage.hideStatus()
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

    /// The card taken out by hand once it's said to be safe, with the status screen still saying so.
    @Test func cardTakenOutOnceSafe() async throws {
        try await Stage.run { stage in
            stage.store.hold(at: 0.3, of: stage.plan().importBytes)
            try await stage.show()
            stage.importer.startWorking()
            stage.start()
            try await stage.untilUploaded(0.3)
            try await until("it says the card can come out") { stage.importer.showsStatus && stage.importer.importStatus?.tone == .done }
            try FileManager.default.removeItem(at: stage.card)
            #if os(macOS)
            // As the Mac says of the volume.
            stage.importer.volumeUnmounted(stage.card)
            stage.model.session.close()
            #endif
            try await until("the card is noticed to be out") { stage.model.session.source == nil && !stage.importer.showsStatus }
            try await stage.save("19-card-taken-out", "The card taken out once it was safe: the status screen has closed, and the upload carries on")
            stage.store.release()
            try await until("everything is uploaded") { stage.importer.history.count == 1 && stage.importer.activity == .idle }
            stage.pinStartTimes()
            try await stage.save("19b-card-taken-out-finished", "The same once everything has arrived")
        }
    }

    @Test func secondCardSorting() async throws {
        try await Stage.run { stage in
            stage.store.hold(at: 0.3, of: stage.plan().importBytes)
            try await stage.show()
            stage.importer.startWorking()
            stage.start()
            try await stage.untilUploaded(0.3)
            try await until("the first card is done with") { stage.importer.step == .idle }
            let second = try stage.makeSecondCard()
            await stage.model.session.open(second)
            stage.hideStatus()
            if Device.isPhone {
                try await stage.save("20-second-card-sorting", "The first card uploading at 30%, the next one open and not yet imported", dark: true)
            } else {
                try await stage.showImports(false)
                try await stage.save("20a-second-card-sorting-imports-closed", "The first card uploading at 30%, the next one open and not yet imported, Imports closed", dark: true)
                try await stage.showImports(true)
                try await stage.save("20b-second-card-sorting-imports-open", "The first card uploading at 30%, the next one open and not yet imported, Imports open", dark: true)
            }
        }
    }

    @Test func someAlreadyImported() async throws {
        try await Stage.run { stage in
            try await stage.putOnNAS(shots: 101...112)
            try await stage.show()
            try await stage.save("28-some-already-imported", "Sorting a card with shots from an earlier import still on it", dark: true)
            stage.model.session.tab = .onNAS
            try await stage.save("28b-imported-tab", "The same card's Imported tab")
        }
    }

    @Test func noCard() async throws {
        try await Stage.run { stage in
            try await stage.show()
            stage.model.session.close()
            try await stage.save("21-no-card", "No card open, nothing imported yet")
        }
    }

    @Test func noCardAfterImports() async throws {
        try await Stage.run { stage in
            try await stage.show()
            stage.importer.startWorking()
            stage.start()
            try await until("everything is uploaded") { stage.importer.history.count == 1 && stage.importer.activity == .idle }
            stage.pinStartTimes()
            stage.hideStatus()
            stage.model.session.close()
            try await stage.saveImports("21b-no-card-after-imports", "No card open after an import finished, Imports open")
        }
    }

    @Test func planWithPhotos() async throws {
        try await Stage.run(mode: .afterUpload, addsToPhotos: true) { stage in
            try await stage.show()
            stage.model.plan = stage.plan()
            try await stage.save("22a-plan-nas-and-photos-none-marked", "The plan with Photos on in Settings but no shots marked for Photos")
            stage.model.plan = nil
            let shots = stage.model.session.items.filter { ["DSC_0101", "DSC_0104", "DSC_0106", "DSC_0110", "DSC_0115"].contains($0.stem) }
            try #require(shots.count == 5)
            stage.model.session.send(shots.map(\.id), to: .destinationAndPhotos)
            try await Task.sleep(for: .seconds(1))
            stage.model.plan = stage.plan()
            try await stage.save("22-plan-nas-and-photos", "The plan with five shots marked to go to Photos as well as the NAS", dark: true)
        }
    }

    @Test func planReadingTheCard() async throws {
        try await Stage.run(mode: .afterUpload) { stage in
            stage.freeBytes = 1
            try await stage.show()
            stage.model.plan = stage.plan()
            try await stage.save("23-plan-reads-card", "The plan when this device has no room to copy the card first")
        }
    }

    @Test func history() async throws {
        try await Stage.run { stage in
            try await stage.show()
            stage.importer.startWorking()
            stage.start()
            try await until("everything is uploaded") { stage.importer.history.count == 1 && stage.importer.activity == .idle }
            stage.fillHistory()
            // Replacing the imports brings the card's receipt back.
            stage.hideStatus()
            try await stage.saveImports("24-history", "Imports of several days, one needing attention", dark: true)
        }
    }

    @Test func settings() async throws {
        try await Stage.run { stage in
            try await stage.show()
            try await stage.saveSettings()
        }
    }

    @Test func onboarding() async throws {
        try await Stage.run(isSetUp: false) { stage in
            stage.model.session.close()
            try await stage.show()
            try #require(stage.model.showsSetup, "Run with TAKEUP_SETUP set, as Tools/upload-gallery.sh does")
            try await stage.save("26a-onboarding-welcome", "First run: the welcome step of setup")
            #if os(macOS)
            try await stage.pressDefaultButton("Get Started")
            #else
            // A NAS set up before is offered first.
            try await stage.pressDefaultButton("Set Up Something Else")
            #endif
            try await stage.save("26b-onboarding-next", "Setup's step after Get Started (the sandbox's folder stands in for any NAS)")
        }
    }

    #if os(iOS)
    @Test func largeTextPlanAndCopying() async throws {
        try await Stage.run(mode: .afterUpload) { stage in
            stage.copies.hold(at: 0.4, of: stage.plan().bytesToCopy)
            try await stage.show(largeText: true)
            stage.model.plan = stage.plan()
            try await stage.save("27a-large-text-plan", "The plan at the second accessibility text size")
            stage.model.plan = nil
            try await Task.sleep(for: .seconds(1))
            stage.start()
            try await until("40% is copied") { stage.importer.copyProgress >= 0.395 }
            try await stage.save("27b-large-text-copying", "Copying at the second accessibility text size")
        }
    }

    @Test func largeTextReceiptAndImports() async throws {
        try await Stage.run { stage in
            stage.store.hold(at: 0.3, of: stage.plan().importBytes)
            try await stage.show(largeText: true)
            stage.importer.startWorking()
            stage.start()
            try await stage.untilUploaded(0.3)
            try await stage.save("27c-large-text-card-receipt", "The card's receipt at the second accessibility text size")
            stage.hideStatus()
            try await stage.saveImports("27d-large-text-imports", "Imports at the second accessibility text size, uploading at 30%")
        }
    }
    #endif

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
            stage.hideStatus()
            // The window says how the upload goes only while Imports is closed.
            try await stage.showImports(false)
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
    private let toggles = Toggles()

    /// What the gallery opens that the app keeps in a view's state.
    @Observable final class Toggles {
        var showingSettings = false
    }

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

    #if os(macOS)
    static let settingsPaneKey = SettingsView.paneKey
    #else
    static let settingsPaneKey = "settingsPane"
    #endif

    /// `isSetUp` false leaves no destination set up, so that setup opens, which it does in the
    /// sandbox only with `TAKEUP_SETUP` set.
    static func run(
        mode: EraseMode = .never, ejects: Bool = false, copyAheadHeldAt: Double? = nil, backoff: [Duration] = Importer.backoff,
        addsToPhotos: Bool = false, isSetUp: Bool = true,
        _ body: (Stage) async throws -> Void
    ) async throws {
        let stage = try await Stage(mode: mode, ejects: ejects, copyAheadHeldAt: copyAheadHeldAt, backoff: backoff, addsToPhotos: addsToPhotos, isSetUp: isSetUp)
        do {
            try await body(stage)
        } catch {
            await stage.tearDown()
            throw error
        }
        await stage.tearDown()
    }

    private static let samples = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sample Shots/DCIM")

    private init(mode: EraseMode, ejects: Bool, copyAheadHeldAt: Double?, backoff: [Duration], addsToPhotos: Bool, isSetUp: Bool) async throws {
        let sandbox = try #require(Sandbox.root)
        try #require(!Sandbox.isTestMode)
        self.mode = mode
        mode.save()
        Sandbox.defaults.set(true, forKey: ImportsPanel.isShownKey)
        Sandbox.defaults.set(addsToPhotos, forKey: PhotosOption.key)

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
        NAS.live.set(isSetUp ? destination : Destination())
        try FileManager.default.createDirectory(at: nas.appending(path: "Camera"), withIntermediateDirectories: true)

        let unresolved = URL.testFolder.appending(path: "gallery-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: unresolved, withIntermediateDirectories: true)
        // As the scanner spells its files' paths, which can't be resolved to match once the card is pulled.
        let canonical = try #require(try unresolved.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath)
        base = URL(filePath: canonical, directoryHint: .isDirectory)
        card = base.appending(path: "XT5_CARD1", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.samples, to: card.appending(path: "DCIM"))
        // What a camera keeps on its card besides the shots, which stays there.
        for other in ["MISC/AUTPRINT.MRK", "DCIM/100TAKUP/INDEX.CTG"] {
            let url = card.appending(path: other)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(count: 64).write(to: url)
        }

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
        if asks {
            importer.start(plan(), eraseMode: mode, asks: true)
        } else {
            model.confirm(plan())
        }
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

    /// As an earlier import left them.
    func putOnNAS(shots: ClosedRange<Int>) async throws {
        let stems = Set(shots.map { "DSC_0\($0)" })
        for file in model.session.items.filter({ stems.contains($0.stem) }).flatMap(\.files) {
            try FileManager.default.copyItem(at: file.url, to: nas.appending(path: "Camera/\(file.url.lastPathComponent)"))
        }
        await model.library.refresh()
        await model.session.checkAgainstNAS()
        try #require(!model.session.allShots(in: .onNAS).isEmpty)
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

    /// Finished imports of other cards and days beside the one just made, one needing attention.
    func fillHistory() {
        let calendar = Calendar.current
        func day(_ daysAgo: Int, _ hour: Int, _ minute: Int) -> Date {
            calendar.date(byAdding: .day, value: -daysAgo, to: calendar.date(bySettingHour: hour, minute: minute, second: 0, of: .now)!)!
        }
        let imports: [(card: String, started: Date, changes: [String: Any])] = [
            ("XT5_CARD1", day(0, 10, 24), [:]),
            ("XT5_CARD2", day(1, 18, 5), ["card": "erased"]),
            ("GOPRO_A", day(3, 9, 40), ["unread": ["DCIM/100TAKUP/DSC_0105.JPG", "DCIM/100TAKUP/DSC_0112.JPG"]]),
            ("XT5_CARD1", day(9, 16, 12), ["card": "partlyErased"]),
        ]
        let job = importer.history[0]
        importer.jobs = imports.enumerated().map { index, made in
            var json = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as! [String: Any]
            if index > 0 { json["id"] = UUID().uuidString }
            json["cardName"] = made.card
            json["started"] = made.started.timeIntervalSinceReferenceDate
            json["finished"] = made.started.addingTimeInterval(600).timeIntervalSinceReferenceDate
            json.merge(made.changes) { $1 }
            return try! JSONDecoder().decode(ImportRecord.self, from: JSONSerialization.data(withJSONObject: json))
        }
    }

    /// Puts away the card's receipt, or whatever stands for the card's part being done with.
    func hideStatus() {
        importer.hideStatus()
    }

    /// Opens it again as pressing the status bar does: over the bar, or as the iPhone's sheet.
    func reopenStatus() {
        importer.openStatus()
    }

    func showImports(_ shown: Bool) async throws {
        guard Sandbox.defaults.bool(forKey: ImportsPanel.isShownKey) != shown else { return }
        Sandbox.defaults.set(shown, forKey: ImportsPanel.isShownKey)
        #if os(macOS)
        // Off screen, a window's inspector doesn't follow along.
        guard let window else { return }
        window.dismiss()
        try await show()
        #endif
    }

    /// `largeText` sets the second of the accessibility text sizes, on iOS.
    func show(largeText: Bool = false) async throws {
        #if os(macOS)
        let window = NSWindow.forGallery(size: Self.size, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView])
        window.toolbarStyle = .unified
        window.titleVisibility = .hidden
        let view = NSHostingView(rootView: ContentView(
            model: model, volumes: VolumeWatcher(), arrivals: CardArrivals(), mainWindow: MainWindow(), openWaitingCard: {}
        ).defaultAppStorage(Sandbox.defaults))
        view.sceneBridgingOptions = [.toolbars]
        view.sizingOptions = []
        window.contentView = view
        window.setContentSize(Self.size)
        window.orderFrontOffScreen()
        #else
        let toggles = toggles
        let showingSettings = Binding(get: { toggles.showingSettings }, set: { toggles.showingSettings = $0 })
        // In front, as only then does the app look for a card that was taken out.
        let window = try UIWindow.showing(PadContentView(model: model, access: CardAccess(), showingSettings: showingSettings)
            .environment(\.scenePhase, .active))
        window.overrideUserInterfaceStyle = .light
        if largeText { window.traitOverrides.preferredContentSizeCategory = .accessibilityLarge }
        #endif
        self.window = window
        try await Task.sleep(for: .seconds(2.5))
    }

    func save(_ name: String, _ caption: String, dark: Bool = false) async throws {
        let window = try #require(window)
        try await Task.sleep(for: .seconds(1.5))
        try await shoot(window, name, caption)
        guard dark else { return }
        window.setDark(true)
        try await Task.sleep(for: .seconds(1.5))
        try await shoot(window, "\(name)-dark", "\(caption) (dark)")
        window.setDark(false)
        try await Task.sleep(for: .seconds(0.8))
    }

    private func shoot(_ window: TestWindow, _ name: String, _ caption: String) async throws {
        #if os(macOS)
        // Sheets come in after the window, as windows of their own that haven't yet been told they're active.
        if window.attachedSheet != nil {
            window.drawSheetsActive()
            try await Task.sleep(for: .seconds(0.5))
        }
        try write(window.picture(), name, caption)
        #else
        try write(window.picture(), name, caption)
        try await shootDevice(name, caption)
        #endif
    }

    /// Imports, as a panel beside the card, or the iPhone's tab.
    func saveImports(_ name: String, _ caption: String, dark: Bool = false) async throws {
        #if os(iOS)
        if Device.isPhone {
            let tabs = try #require(window?.rootViewController.flatMap(Self.tabBarController))
            tabs.selectedIndex = 1
            try await Task.sleep(for: .seconds(1))
            try await save(name, "Imports tab: \(caption)", dark: dark)
            tabs.selectedIndex = 0
            return
        }
        #endif
        try await showImports(true)
        try await save(name, caption, dark: dark)
    }

    /// Presses a sheet's default button, as Return or a tap would.
    func pressDefaultButton(_ label: String) async throws {
        let window = try #require(window)
        #if os(macOS)
        let sheet = try #require(window.attachedSheet)
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: sheet.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36))
        if !sheet.performKeyEquivalent(with: event) { sheet.sendEvent(event) }
        #else
        let library = try #require(dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW))
        let enable = try #require(dlsym(library, "_AXSSetAutomationEnabled"))
        unsafeBitCast(enable, to: (@convention(c) (Int32) -> Void).self)(1)
        defer { unsafeBitCast(enable, to: (@convention(c) (Int32) -> Void).self)(0) }
        try await Task.sleep(for: .seconds(0.5))
        func find(in element: NSObject) -> NSObject? {
            if element.isAccessibilityElement, element.accessibilityLabel == label { return element }
            let children = (element.accessibilityElements ?? []) + ((element as? UIView)?.subviews ?? [])
            return children.compactMap { $0 as? NSObject }.lazy.compactMap(find).first
        }
        let button = try #require(find(in: window), "No \(label) button")
        #expect(button.accessibilityActivate())
        #endif
        try await Task.sleep(for: .seconds(1))
    }

    #if os(macOS)
    /// Each pane of the Settings window, in a window of its own as the Settings scene isn't open in tests.
    func saveSettings() async throws {
        let panes: [(SettingsView.Pane, String)] = [(.general, "General"), (.destination, "Destination"), (.network, "Network"), (.about, "About")]
        for (index, (pane, title)) in panes.enumerated() {
            Sandbox.defaults.set(pane.rawValue, forKey: SettingsView.paneKey)
            let view = NSHostingView(rootView: SettingsView(destinations: model.destinations, sync: model.sync, importer: importer, updater: nil)
                .defaultAppStorage(Sandbox.defaults))
            view.sceneBridgingOptions = .all
            let settings = NSWindow.forGallery(size: CGSize(width: 520, height: 560), styleMask: [.titled, .closable, .fullSizeContentView])
            settings.toolbarStyle = .preference
            settings.title = title
            settings.contentView = view
            settings.orderFrontOffScreen()
            defer { settings.close() }
            try await Task.sleep(for: .seconds(1.5))
            let letter = String(UnicodeScalar(UInt8(ascii: "a") + UInt8(index)))
            try write(settings.picture(), "25\(letter)-settings-\(pane.rawValue)", "Settings window, \(title)")
        }
    }

    func saveMenu(_ name: String, _ caption: String) async throws {
        let size = CGSize(width: 280, height: 300)
        let view = NSHostingView(rootView: UploadsMenu(importer: importer, waitsForCards: false)
            .background(Color(nsColor: .windowBackgroundColor))
            .defaultAppStorage(Sandbox.defaults))
        let menu = NSWindow.forGallery(size: size)
        menu.contentView = view
        menu.setContentSize(view.fittingSize)
        menu.orderFrontOffScreen()
        defer { menu.close() }
        try await Task.sleep(for: .seconds(1))
        menu.setContentSize(view.fittingSize)
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .seconds(0.3))
        try write(menu.picture(), name, caption)
    }
    #else
    func saveSettings() async throws {
        let window = try #require(window)
        if Device.isPhone {
            let tabs = try #require(window.rootViewController.flatMap(Self.tabBarController))
            tabs.selectedIndex = 2
            try await Task.sleep(for: .seconds(1.5))
            try await shoot(window, "25-settings", "Settings tab")
            tabs.selectedIndex = 0
        } else {
            toggles.showingSettings = true
            try await Task.sleep(for: .seconds(2))
            try await shoot(window, "25-settings", "Settings sheet")
            toggles.showingSettings = false
        }
    }

    func savePhoneTabs(_ name: String, _ state: String) async throws {
        let window = try #require(window)
        try await shoot(window, "\(name)-1-status", "Card tab with the status line, \(state)")
        let tabs = try #require(window.rootViewController.flatMap(Self.tabBarController))
        tabs.selectedIndex = 1
        try await Task.sleep(for: .seconds(2))
        try await shoot(window, "\(name)-2-imports", "Imports tab, \(state)")
        tabs.selectedIndex = 0
    }

    /// With `TAKEUP_DEVICE_SHOTS` set, the simulator's own picture of its screen as well, which
    /// `Tools/upload-gallery.sh` takes when asked by a file left in the folder.
    private func shootDevice(_ name: String, _ caption: String) async throws {
        guard ProcessInfo.processInfo.environment["TAKEUP_DEVICE_SHOTS"]?.isEmpty == false else { return }
        let request = try Self.folder.appending(path: "\(name)-device.request")
        try Data().write(to: request)
        try await until("the simulator's picture of \(name) is taken", timeout: .seconds(30)) { !request.fileExists }
        try note("\(name)-device.png", "\(caption) (the simulator's own picture)")
    }

    private static func tabBarController(in controller: UIViewController) -> UITabBarController? {
        if let tabs = controller as? UITabBarController { return tabs }
        return controller.children.lazy.compactMap(tabBarController).first
    }
    #endif

    private func write(_ png: Data, _ name: String, _ caption: String) throws {
        try png.write(to: Self.folder.appending(path: "\(name).png"))
        try note("\(name).png", caption)
    }

    private func note(_ file: String, _ caption: String) throws {
        let captions = try Self.folder.appending(path: "captions.tsv")
        let line = Data("\(file)\t\(caption)\n".utf8)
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
/// Gallery windows and their sheets draw as the key window of the active app, which the test
/// runner never is, so that accent colours show as they do in use. SwiftUI makes its sheets'
/// windows itself, so this is done to NSWindow rather than to a subclass, for gallery windows only.
private enum ActiveLook {
    static let identifier = NSUserInterfaceItemIdentifier("takeup.gallery")

    static func isGallery(_ window: NSWindow) -> Bool {
        var next: NSWindow? = window
        while let window = next {
            if window.identifier == identifier { return true }
            next = window.sheetParent
        }
        return false
    }

    static let install: Void = {
        typealias Getter = @convention(c) (NSWindow, Selector) -> Bool
        for name in ["isKeyWindow", "isMainWindow", "_isKeyWindow", "_isKeyWindowIgnoringFocus", "_hasActiveAppearance",
                     "_hasActiveAppearanceIgnoringKeyFocus", "_hasKeyAppearance", "_hasMainAppearance"] {
            let selector = NSSelectorFromString(name)
            guard let method = class_getInstanceMethod(NSWindow.self, selector) else { continue }
            let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
            let replacement: @convention(block) (NSWindow) -> Bool = { window in
                isGallery(window) || original(window, selector)
            }
            method_setImplementation(method, imp_implementationWithBlock(replacement))
        }
    }()
}

private extension NSWindow {
    /// Out of sight, drawn as active, and with the paper that `containerBackground(_:for: .window)`
    /// puts behind the app's own windows, which it doesn't do outside a scene.
    static func forGallery(size: CGSize, styleMask: NSWindow.StyleMask = .borderless) -> NSWindow {
        ActiveLook.install
        let window = forTesting(size: size, styleMask: styleMask)
        window.identifier = ActiveLook.identifier
        window.backgroundColor = NSColor(named: "Paper", bundle: Bundle(for: AppModel.self))
        window.appearance = NSAppearance(named: .aqua)
        return window
    }

    /// Tells sheets that came in after their window that they're active, as only a window that
    /// becomes key is otherwise.
    func drawSheetsActive() {
        var next = attachedSheet
        while let sheet = next {
            for name in ["acquireKeyAppearance", "acquireMainAppearance"] where sheet.responds(to: NSSelectorFromString(name)) {
                sheet.perform(NSSelectorFromString(name))
            }
            next = sheet.attachedSheet
        }
    }

    func setDark(_ dark: Bool) {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        self.appearance = appearance
        attachedSheet?.appearance = appearance
        Self.popovers.forEach { $0.appearance = appearance }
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
        for popover in Self.popovers {
            var rect = popover.frame.offsetBy(dx: -frame.minX, dy: -frame.minY)
            // It's kept on the screen the window is off, so it's put back over the status bar.
            if !CGRect(origin: .zero, size: frame.size).contains(rect) { rect.origin = CGPoint(x: 12, y: 30) }
            let scaled = rect.applying(CGAffineTransform(scaleX: scale, y: scale))
            // The window server leaves a popover that has only been off screen empty.
            let view = try #require(popover.contentView)
            let drawing = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: drawing)
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -6 * scale), blur: 20 * scale, color: CGColor(gray: 0, alpha: 0.3))
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.addPath(CGPath(roundedRect: scaled, cornerWidth: 16 * scale, cornerHeight: 16 * scale, transform: nil))
            context.clip()
            context.draw(try #require(drawing.cgImage), in: scaled)
            context.endTransparencyLayer()
            context.restoreGState()
        }
        let image = try #require(context.makeImage())
        return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    /// SwiftUI's aren't among a window's children.
    private static var popovers: [NSWindow] { NSApp.windows.filter { $0.isVisible && $0.className.contains("Popover") } }

    private static var isScreenLocked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    /// As the window server draws it, since glass, materials and scrolling content are missing from
    /// a view's own drawing. Looked up by name as the SDK doesn't declare them; a process may
    /// capture its own windows.
    private func snapshot() throws -> CGImage {
        // The one capture the window server still answers while the screen is locked. Private, as
        // CGWindowListCreateImage was before it went from the SDK.
        typealias HardwareCapture = @convention(c) (Int32, UnsafePointer<UInt32>, Int32, UInt32) -> Unmanaged<CFArray>?
        typealias Connection = @convention(c) () -> Int32
        let process = UnsafeMutableRawPointer(bitPattern: -2)
        if let capture = dlsym(process, "CGSHWCaptureWindowList"), let connection = dlsym(process, "CGSMainConnectionID") {
            var id = UInt32(windowNumber)
            let ignoreGlobalClipShape: UInt32 = 1 << 11
            let images = unsafeBitCast(capture, to: HardwareCapture.self)(unsafeBitCast(connection, to: Connection.self)(), &id, 1, ignoreGlobalClipShape)?
                .takeRetainedValue() as? [CGImage]
            if let image = images?.first { return image }
        }
        // Otherwise nothing is drawn for a capture while the screen is locked: the view's own drawing
        // then, which lacks glass, materials and scrolling content but shows everything else.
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
        var holds = false
        if let condition = state.withLock({ $0.holdsLookups }) {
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

#if os(macOS)
/// The Mac's pictures for an announcement: the app's window with the sample shots, as "Try with
/// Sample Shots" opens them, from sorting to the card being safe to eject. Run with
/// `TEST_RUNNER_TAKEUP_PROMO=<folder> Tools/test.sh mac PromoShotsTests`; `Tools/promo.sh` takes the
/// iPhone's and iPad's from the simulator. The import is over in about a second, so pictures are
/// taken all through it (`04-importing-NN`): keep the one that shows it best. A sheet is drawn over
/// its window by `picture()`, with a shade and shadow of its own making, so the pictures with one
/// aren't the window server's own.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["TAKEUP_PROMO"] != nil))
struct PromoShotsTests {
    @Test func sampleShotsFromSortingToSafeToEject() async throws {
        let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["TAKEUP_PROMO"]), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #require(Sandbox.launchRoot != nil)
        let host = AppHost()
        host.model.importer.startWorking()
        await host.trySampleShots()
        let visit = try #require(SampleShots.visit)
        await host.model.startUp(opening: visit.card)
        let model = host.model, session = model.session

        let window = NSWindow.forGallery(size: CGSize(width: 1440, height: 900), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView])
        window.toolbarStyle = .unified
        window.titleVisibility = .hidden
        let view = NSHostingView(rootView: HostedView(host: host) {
            ContentView(model: $0, volumes: VolumeWatcher(), arrivals: CardArrivals(), mainWindow: MainWindow(), openWaitingCard: {})
        })
        view.sceneBridgingOptions = [.toolbars]
        view.sizingOptions = []
        window.contentView = view
        window.setContentSize(CGSize(width: 1440, height: 900))
        window.orderFrontOffScreen()

        // Light only: off screen, a window turned dark keeps its toolbar's light buttons.
        func save(_ name: String) async throws {
            try await Task.sleep(for: .seconds(1.5))
            if window.attachedSheet != nil {
                window.drawSheetsActive()
                try await Task.sleep(for: .seconds(0.5))
            }
            try window.picture().write(to: folder.appending(path: "\(name).png"))
        }
        func id(_ stem: String) throws -> MediaItem.ID { try #require(session.items.first { $0.stem == stem }).id }

        do {
            try await until("the sample card is open") { session.items.count == 29 && !session.isScanning }
            try await Task.sleep(for: .seconds(3))
            session.mark([try id("DSC_0113"), try id("DSC_0110"), try id("DSC_0106")], rejected: true, movingOn: false)
            try await save("01-grid")

            session.openFullScreen(on: try id("DSC_0111"))
            try await Task.sleep(for: .seconds(1.5))
            try await save("02-full-screen")
            session.closeFullScreen()
            try await Task.sleep(for: .seconds(1.5))

            model.planImport()
            try await until("the plan is made") { model.plan != nil }
            try await save("03-plan")

            model.confirm(try #require(model.plan))
            model.plan = nil
            var taken = 0
            while model.importer.history.isEmpty, taken < 60 {
                taken += 1
                try window.picture().write(to: folder.appending(path: "04-importing-\(String(format: "%02d", taken)).png"))
                try await Task.sleep(for: .milliseconds(40))
            }
            try await until("the card is erased", timeout: .seconds(60)) { model.importer.history.count == 1 && model.importer.activity == .idle }
            try await save("05-safe-to-eject")
            model.importer.hideStatus()
            try await save("06-finished")
        } catch {
            window.dismissWithSheets()
            await host.leaveSampleShots()
            await host.model.retire()
            throw error
        }
        window.dismissWithSheets()
        await host.leaveSampleShots()
        await host.model.retire()
    }
}
#endif
