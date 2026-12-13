// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization

/// "Try with sample shots": a card that comes with the app, and a folder on this device in place of
/// the NAS, so Takeup can be tried without either. Each visit has a folder of its own for the
/// card, the stand-in NAS and the app's data, made fresh and deleted afterwards.
///
/// `AppHost` switches while the app runs, as iPadOS apps can't relaunch themselves. `Sandbox.root`
/// and what follows from it change with it, so whatever was working before is stopped first, and
/// `PerPlace` makes anew what would otherwise be shared between the two.
nonisolated enum SampleShots {
    struct Visit: Sendable, Equatable {
        let root: URL

        var card: URL { root.appending(path: "Sample Card", directoryHint: .isDirectory) }
        var nas: URL { root.appending(path: "NAS", directoryHint: .isDirectory) }
    }

    private struct State {
        var visit: Visit?
        var changes = 0
    }

    private static let state = Mutex(State())

    static var visit: Visit? { state.withLock { $0.visit } }
    static var isOn: Bool { visit != nil }
    /// Changes whenever sample shots are entered or left, or Takeup is reset.
    static var place: Int { state.withLock { $0.changes } }

    static func set(_ visit: Visit?) {
        state.withLock {
            $0.visit = visit
            $0.changes += 1
        }
    }

    /// Every visit's folder is in here.
    static let folder = (Sandbox.launchRoot ?? URL.applicationSupportDirectory)
        .appending(path: "Takeup Sample Shots", directoryHint: .isDirectory)

    /// The sample card opens only while sample shots are on, and nothing else does then, so it can't be
    /// imported to the real NAS, nor a real card to the folder that's deleted afterwards.
    static func allows(_ card: URL) -> Bool {
        guard let visit else { return !card.isInside(folder) }
        return card.isInside(visit.root)
    }

    // MARK: Settings

    /// Named by a path in the sandbox, whose settings never go in `~/Library`.
    private static let suite = Sandbox.launchRoot.map { $0.appending(path: "sample-settings").path(percentEncoded: false) }
        ?? "\(Bundle.main.bundleIdentifier ?? "Takeup").SampleShots"

    /// `UserDefaults` is documented as thread-safe.
    nonisolated(unsafe) static let defaults = UserDefaults(suiteName: suite)!

    /// Where sample imports go. It names no server, so outside sample shots it leads nowhere.
    static let destination: Destination = {
        var settings = NASSettings()
        settings.importFolder = "Photos"
        return Destination(smb: settings)
    }()

    // MARK: Making a visit

    /// How many of the card's oldest shots the stand-in NAS already has.
    static let alreadyOnNAS = 2

    /// Copies the sample card out of the app and puts its first shots on the stand-in NAS.
    @concurrent
    static func makeVisit() async throws -> Visit {
        let visit = Visit(root: folder.appending(path: UUID().uuidString, directoryHint: .isDirectory))
        let manager = FileManager.default
        do {
            guard let bundled = Bundle.main.url(forResource: "Sample Shots", withExtension: nil) else { throw CocoaError(.fileNoSuchFile) }
            try manager.createDirectory(at: visit.nas.appending(path: destination.importFolder), withIntermediateDirectories: true)
            try manager.copyItem(at: bundled, to: visit.card)
            var shots = CardScanner.items(in: CardScanner.list(volume: visit.card))
            for shot in shots {
                // Copying the app sets its files' dates, and a clip goes by its file's date.
                var taken = shot.captureDate
                if shot.kind == .video, let date = await CardScanner.creationDate(ofClip: shot.displayFile.url) { taken = date }
                for file in shot.files {
                    try manager.setAttributes([.modificationDate: taken], ofItemAtPath: file.url.path(percentEncoded: false))
                }
            }
            shots.removeAll { $0.kind == .video }
            for shot in shots.prefix(alreadyOnNAS) {
                let month = visit.nas.appending(path: destination.importFolder(for: shot.captureDate), directoryHint: .isDirectory)
                try manager.createDirectory(at: month, withIntermediateDirectories: true)
                for file in shot.files { try manager.copyItem(at: file.url, to: month.appending(path: file.url.lastPathComponent)) }
            }
        } catch {
            remove(visit)
            throw error
        }
        return visit
    }

    /// Starts the visit's settings afresh. Erasing is offered, as trying it out is part of the point.
    static func resetDefaults() {
        for key in defaults.persistentDomain(forName: suite)?.keys.map(\.self) ?? [] { defaults.removeObject(forKey: key) }
        destination.save(to: defaults)
        EraseMode.afterUpload.save(to: defaults)
    }

    /// Moved aside first: a thumbnail still being written would otherwise put a file back while the
    /// folder is deleted, which then fails.
    static func remove(_ visit: Visit) {
        let aside = folder.appending(path: "Deleted \(visit.root.lastPathComponent)", directoryHint: .isDirectory)
        try? FileManager.default.moveItem(at: visit.root, to: aside)
        try? FileManager.default.removeItem(at: aside)
    }

    /// Deletes what a visit left behind when the app was quit during it. Takeup always opens outside
    /// sample shots.
    static func removeLeftovers() {
        guard !isOn, folder.fileExists else { return }
        try? FileManager.default.removeItem(at: folder)
    }
}

/// Something shared by the whole app that belongs to its data folder, made again from that folder
/// when sample shots are entered or left or Takeup is reset, as it would be by relaunching.
nonisolated final class PerPlace<Value: Sendable>: Sendable {
    private let made = Mutex<(place: Int, value: Value)?>(nil)
    private let make: @Sendable () -> Value

    init(_ make: @escaping @Sendable () -> Value) {
        self.make = make
    }

    var value: Value {
        made.withLock { made in
            let place = SampleShots.place
            if let made, made.place == place { return made.value }
            let value = make()
            made = (place, value)
            return value
        }
    }
}
