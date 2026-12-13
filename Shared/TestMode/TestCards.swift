// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if TEST_MODE
import Foundation

/// Cards to test with, made by Takeup itself: disk images on the Mac, put in and pulled out as cards are, and
/// folders on the iPad, which can't mount one. Takeup only ever deletes those in its own folder.
@Observable
final class TestCards {
    static let shared = TestCards()

    struct Card: Identifiable, Equatable {
        let contents: TestCardContents
        /// Where it is while it's in.
        let url: URL?
        var id: TestCardContents { contents }
    }

    private(set) var cards: [Card] = []
    /// How much of what's being put on a card is there.
    private(set) var progress: Double?
    private(set) var isBusy = false
    var problem: String?
    /// Opens a card that Takeup wouldn't by itself.
    @ObservationIgnored var open: (URL) -> Void = { _ in }
    #if os(macOS)
    private(set) var isErasing = false
    /// Stops using a real card that's about to be erased; false if that has to wait.
    @ObservationIgnored var letGo: (SpareCard) async -> Bool = { _ in true }
    #endif

    private let folder: URL
    /// Where the Mac puts them in, unless it's where real cards go.
    private let mounts: URL?

    /// The sandbox's go in its own folder, hidden, as any other Takeup in Test Mode would open them too.
    init(folder: URL = (Sandbox.launchRoot ?? FileManager.default.temporaryDirectory).appending(path: "Test Cards", directoryHint: .isDirectory),
         mounts: URL? = Sandbox.folder) {
        self.folder = folder
        self.mounts = mounts
    }

    func refresh() async {
        var found: [Card] = []
        for contents in TestCardContents.allCases where stored(contents).fileExists || inserted(contents).fileExists {
            found.append(Card(contents: contents, url: await place(of: contents)))
        }
        if found != cards { cards = found }
    }

    /// Makes it, in place of one made before, and puts it in.
    func make(_ contents: TestCardContents) async {
        await work {
            try await remove(contents)
            try await clearUnfinished()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // Made again in a moment.
            var folder = folder
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
            try await fillNew(contents)
            try await putIn(contents)
        }
    }

    func insert(_ contents: TestCardContents) async { await work { try await putIn(contents) } }
    func pull(_ contents: TestCardContents) async { await work { try await pullOut(contents) } }
    func delete(_ contents: TestCardContents) async { await work { try await remove(contents) } }

    func deleteAll() async {
        await work {
            for contents in TestCardContents.allCases { try await remove(contents) }
            try await clearUnfinished()
        }
    }

    private func work(_ body: () async throws -> Void) async {
        guard !isBusy else { return }
        isBusy = true
        problem = nil
        do {
            try await body()
        } catch {
            ActivityLog.problem("test", "A test card couldn't be made or moved: \(error)")
            problem = error.localizedDescription
        }
        progress = nil
        isBusy = false
        await refresh()
    }

    private func fill(_ card: URL, with contents: TestCardContents) async throws {
        progress = 0
        try await contents.fill(card) { done in
            Task { @MainActor in if self.progress != nil { self.progress = done } }
        }
    }

    private func remove(_ contents: TestCardContents) async throws {
        try await pullOut(contents)
        if stored(contents).fileExists { try FileManager.default.removeItem(at: stored(contents)) }
    }

    /// Left by quitting while one was being made.
    private func clearUnfinished() async throws {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for item in items where item.lastPathComponent.hasPrefix(Self.unfinished) {
            #if os(macOS)
            if FileSystem(at: item)?.isDiskImage == true { try await DiskImages.run("detach", "-force", item.path(percentEncoded: false)) }
            #endif
            try FileManager.default.removeItem(at: item)
        }
    }

    /// Named as its files are listed, as a real card is. The app's own folder on an iPad is behind a symlink, which
    /// can't be followed once the card is out.
    private static func asListed(_ card: URL) -> URL {
        let path = try? card.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath
        return path.map { URL(filePath: $0, directoryHint: .isDirectory) } ?? card
    }

    private static let unfinished = ".unfinished-"
    private func newUnfinished() -> URL { folder.appending(path: Self.unfinished + UUID().uuidString, directoryHint: .isDirectory) }

    #if os(macOS)
    private func stored(_ contents: TestCardContents) -> URL { folder.appending(path: "\(contents.cardName).sparseimage") }
    private func inserted(_ contents: TestCardContents) -> URL { stored(contents) }

    private func place(of contents: TestCardContents) async -> URL? {
        await DiskImages.volume(of: stored(contents), named: contents.cardName)
    }

    private func fillNew(_ contents: TestCardContents) async throws {
        // Filled out of sight, so that it's only opened once everything is on it.
        let mount = newUnfinished(), image = newUnfinished().appendingPathExtension("sparseimage")
        let path = mount.path(percentEncoded: false)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        do {
            try await DiskImages.run("create", "-size", "1g", "-fs", "ExFAT", "-volname", contents.cardName, "-type", "SPARSE", image.path(percentEncoded: false))
            try await DiskImages.run("attach", "-nobrowse", "-noautoopen", "-mountpoint", path, image.path(percentEncoded: false))
            try await fill(mount, with: contents)
            try await DiskImages.run("detach", path)
        } catch {
            try? await clearUnfinished()
            throw error
        }
        try FileManager.default.moveItem(at: image, to: stored(contents))
        try? FileManager.default.removeItem(at: mount)
    }

    private func putIn(_ contents: TestCardContents) async throws {
        guard await place(of: contents) == nil else { return }
        let image = stored(contents).path(percentEncoded: false)
        guard let mounts else { return try await DiskImages.run("attach", "-noautoopen", image) }
        let mount = mounts.appending(path: contents.cardName, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        try await DiskImages.run("attach", "-nobrowse", "-noautoopen", "-mountpoint", mount.path(percentEncoded: false), image)
        open(Self.asListed(mount))
    }

    /// As when a card is pulled out, whatever is being done with it.
    private func pullOut(_ contents: TestCardContents) async throws {
        guard let card = await place(of: contents) else { return }
        try await DiskImages.run("detach", "-force", card.path(percentEncoded: false))
    }

    /// Erases a real card, then puts test shots on it.
    func format(_ card: SpareCard, with contents: TestCardContents) async {
        await work {
            guard Sandbox.isTestMode || ProcessInfo.isRunningTests else { return }
            guard await letGo(card) else { throw SpareCard.Refusal.inUse }
            isErasing = true
            defer { isErasing = false }
            let url = try await card.erase()
            isErasing = false
            try await fill(url, with: contents)
            ActivityLog.note("test", "Erased the card \(card.name) and filled it with test shots")
            open(url)
        }
    }
    #else
    /// Hidden while it's out.
    private func stored(_ contents: TestCardContents) -> URL { folder.appending(path: ".\(contents.cardName)", directoryHint: .isDirectory) }
    private func inserted(_ contents: TestCardContents) -> URL { folder.appending(path: contents.cardName, directoryHint: .isDirectory) }

    private func place(of contents: TestCardContents) async -> URL? { inserted(contents).fileExists ? Self.asListed(inserted(contents)) : nil }

    private func fillNew(_ contents: TestCardContents) async throws {
        let card = newUnfinished()
        do {
            try await fill(card, with: contents)
        } catch {
            try? await clearUnfinished()
            throw error
        }
        try FileManager.default.moveItem(at: card, to: stored(contents))
    }

    private func putIn(_ contents: TestCardContents) async throws {
        guard !inserted(contents).fileExists else { return }
        try FileManager.default.moveItem(at: stored(contents), to: inserted(contents))
        open(Self.asListed(inserted(contents)))
    }

    private func pullOut(_ contents: TestCardContents) async throws {
        guard inserted(contents).fileExists else { return }
        try FileManager.default.moveItem(at: inserted(contents), to: stored(contents))
    }
    #endif
}

#if os(macOS)
nonisolated enum CommandLineTool {
    static func run(_ path: String, _ arguments: [String]) throws -> (status: Int32, output: Data, problem: String) {
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        let output = Pipe(), problems = Pipe()
        process.standardOutput = output
        process.standardError = problems
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let problem = String(decoding: problems.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, data, problem.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// `hdiutil`, as no framework makes or mounts disk images.
nonisolated enum DiskImages {
    struct Failed: LocalizedError {
        let output: String
        var errorDescription: String? { "The test card's disk image couldn't be used: \(output.isEmpty ? "no reason given" : output)" }
    }

    @concurrent
    static func run(_ arguments: String...) async throws {
        // It fails now and then while the system still has a disk busy.
        var attempt = 1
        while true {
            let (status, _, problem) = try CommandLineTool.run("/usr/bin/hdiutil", arguments)
            if status == 0 { return }
            if attempt == 4 { throw Failed(output: problem) }
            attempt += 1
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    /// Where `image` is mounted, if it is. A real card can have its name, so that isn't enough to go by.
    @concurrent
    static func volume(of image: URL, named name: String) async -> URL? {
        guard image.fileExists else { return nil }
        for volume in Volume.current() where volume.isLocal && volume.url.lastPathComponent.hasPrefix(name) {
            guard let system = FileSystem(at: volume.url), system.isDiskImage, let info = try? CommandLineTool.run("/usr/bin/hdiutil", ["info", "-plist"]).output,
                  let images = (try? PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any])?["images"] as? [[String: Any]]
            else { continue }
            let file = images.first { ($0["system-entities"] as? [[String: Any]])?.contains { $0["dev-entry"] as? String == system.source } == true }?["image-path"] as? String
            if let file, URL(filePath: file).resolvingSymlinksInPath() == image.resolvingSymlinksInPath() { return volume.url }
        }
        return nil
    }
}

/// A real card to erase and fill with test shots, which only its name says may be.
nonisolated struct SpareCard: Identifiable, Equatable, Sendable {
    let url: URL
    let name: String
    /// Some cameras give a card none.
    let volume: String?
    /// Its partition, such as `/dev/disk4s1`.
    let device: String
    let size: Int64
    let isLocked: Bool
    private let rules: Rules
    var id: String { "\(device) \(volume ?? "")" }

    /// Tests use a disk image of another name, as any Takeup in Test Mode would see one of this.
    struct Rules: Equatable {
        var prefix = Sandbox.cardPrefix
        var allowsDiskImages = false
    }

    enum Refusal: LocalizedError {
        case notACard, locked, tooSmall, changed, inUse, notErased(String), notBack
        var errorDescription: String? {
            switch self {
            case .notACard: "This isn't a removable card named \(Sandbox.cardPrefix)…"
            case .locked: "This card is locked. Slide the switch on its side, then put it back in."
            case .tooSmall: "This card is too small."
            case .changed: "This isn't the card you chose anymore, so nothing was erased."
            case .inUse: "Takeup is still using this card, so nothing was erased. Finish or cancel its import first."
            case .notErased(let reason): "The card couldn't be erased: \(reason)"
            case .notBack: "The card was erased, but nothing was put on it, as it didn't come back. Take it out, put it in again and try once more."
            }
        }
    }

    init(_ url: URL, rules: Rules = Rules()) throws {
        let keys: Set<URLResourceKey> = [.volumeIsRemovableKey, .volumeIsLocalKey, .volumeIsReadOnlyKey, .volumeIsRootFileSystemKey,
                                         .volumeNameKey, .volumeUUIDStringKey, .volumeTotalCapacityKey, .isVolumeKey]
        let values = try url.freshValues(forKeys: keys)
        // A disk image isn't one, as it may be kept for something else.
        guard let name = values.volumeName, name.hasPrefix(rules.prefix), values.isVolume == true, values.volumeIsRemovable == true,
              values.volumeIsLocal == true, values.volumeIsRootFileSystem != true, let size = values.volumeTotalCapacity,
              let system = FileSystem(at: url), system.source.hasPrefix("/dev/disk"), rules.allowsDiskImages || !system.isDiskImage,
              ["exfat", "msdos"].contains(system.type)
        else { throw Refusal.notACard }
        guard size > 1_000_000_000 else { throw Refusal.tooSmall }
        self.url = url
        self.name = name
        self.rules = rules
        self.size = Int64(size)
        volume = values.volumeUUIDString
        device = system.source
        isLocked = values.volumeIsReadOnly != false
    }

    /// Those that are in now.
    static func all() -> [SpareCard] {
        Volume.current().filter { $0.isLocal && !$0.isHidden && $0.url.lastPathComponent.hasPrefix(Sandbox.cardPrefix) }.compactMap { try? SpareCard($0.url) }
    }

    struct Contents: Equatable, Sendable {
        var files = 0
        var bytes: Int64 = 0
        var newest: Date?
    }

    /// What erasing it would lose.
    @concurrent
    func contents() async -> Contents {
        var contents = Contents()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
        while let file = files?.nextObject() as? URL {
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            contents.files += 1
            contents.bytes += Int64(values.fileSize ?? 0)
            contents.newest = [contents.newest, values.contentModificationDate].compactMap(\.self).max()
        }
        return contents
    }

    /// Erases it, keeping its name and format, and returns where it is then.
    @concurrent
    func erase() async throws -> URL {
        // It may have been swapped while the question was on screen.
        guard let now = try? SpareCard(url, rules: rules), now.id == id, now.name == name, now.size == size else { throw Refusal.changed }
        guard !now.isLocked else { throw Refusal.locked }
        // `diskutil` erases a card even while its files are open. It touches only this partition.
        let (status, output, problem) = try CommandLineTool.run("/usr/sbin/diskutil", ["reformat", device])
        guard status == 0 else {
            let reason = problem.isEmpty ? String(decoding: output, as: UTF8.self).split(separator: "\n").last.map(String.init) : problem
            throw Refusal.notErased(reason ?? "no reason given")
        }
        for _ in 0..<50 {
            // Another disk of its name may have its place.
            let back = Volume.current().first { $0.isLocal && FileSystem(at: $0.url)?.source == device }
            if let back, let card = try? SpareCard(back.url, rules: rules), card.name == name, !card.isLocked,
               await card.contents().files == 0 { return card.url }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw Refusal.notBack
    }
}
#endif
#endif
