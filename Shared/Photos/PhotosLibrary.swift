// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Photos
import Synchronization

/// Settings → Destination → Photos: whether shots are added to the Photos library as well as imported, whether a
/// keeper goes there unless the user says otherwise, and what of each goes. Off unless the user
/// turns it on.
nonisolated enum PhotosOption {
    static let key = "addsToPhotos"
    static let rawKey = "photosIncludesRaw"
    /// Set for every keeper to go to Photos unless the user takes it off, rather than only those they choose.
    static let everyKey = "photosAddsEveryKeeper"

    /// Which keepers go to Photos when the user hasn't said.
    enum Shots: Sendable {
        /// None: only those the user sends there.
        case marked
        /// All of them, except those the user takes off.
        case every
    }

    /// Which shots imported to `destination` are added to Photos as well, when the user hasn't said;
    /// nil when none can be, as when Photos is the destination itself.
    static func shots(to destination: Destination = NAS.destination, in defaults: UserDefaults = Sandbox.defaults) -> Shots? {
        guard isAvailable, destination.kind != .photos, defaults.bool(forKey: key) else { return nil }
        return defaults.bool(forKey: everyKey) ? .every : .marked
    }

    /// Whether shots can be sent to Photos as well as to the destination.
    static func isOn(in defaults: UserDefaults = Sandbox.defaults) -> Bool {
        shots(in: defaults) != nil
    }

    /// On unless turned off: without its RAW file, a RAW and JPEG shot is never wholly copied, so
    /// erasing the card leaves it there.
    static let includesRawByDefault = true

    static func includesRaw(in defaults: UserDefaults = Sandbox.defaults) -> Bool {
        defaults.object(forKey: rawKey) as? Bool ?? includesRawByDefault
    }

    /// The sample shots' imports never reach the library. Test Mode's go to `TestPhotos` instead,
    /// unless it's told to use the real one.
    static var isAvailable: Bool { !SampleShots.isOn }
}

/// The shots of an import to add to Photos once they're on the destination, and how each went.
nonisolated struct PhotosRequest: Codable, Equatable, Sendable {
    /// `ImportRecord.Entry.shot` of each shot still to add.
    var waiting: [String]
    var includesRaw: Bool
    /// The asset's `localIdentifier` in Photos, by shot.
    var added: [String: String] = [:]
    /// Why it couldn't be added, by shot.
    var failed: [String: String] = [:]

    /// Test Mode's stand-in for Photos names what it added this way (see `TestPhotos`).
    static let testPrefix = "test-"

    /// Where the shots added went, e.g. "Photos".
    var addedTo: String {
        #if TEST_MODE
        added.values.allSatisfy { $0.hasPrefix(Self.testPrefix) } ? "Test Mode's Photos folder" : "Photos"
        #else
        "Photos"
        #endif
    }

    mutating func settle(_ shot: String, added id: String) {
        waiting.removeAll { $0 == shot }
        added[shot] = id
    }

    mutating func settle(_ shot: String, failed reason: String) {
        waiting.removeAll { $0 == shot }
        failed[shot] = reason
    }
}

/// One shot as Photos takes it: its picture or clip, and its RAW paired with the picture when asked
/// for. The files go as they are and keep their names, so a copy synced back from Photos can be
/// matched to the one on the destination.
nonisolated struct PhotosAsset: Equatable, Sendable {
    enum Role: Equatable, Sendable {
        case photo, alternatePhoto, video

        var resourceType: PHAssetResourceType {
            switch self {
            case .photo: .photo
            case .alternatePhoto: .alternatePhoto
            case .video: .video
            }
        }
    }

    struct Resource: Equatable, Sendable {
        let url: URL
        let name: String
        let role: Role
    }

    let resources: [Resource]

    /// The files of a shot on the card that its asset would be made of; empty when there are none.
    static func files(of shot: [CardFile], includesRaw: Bool) -> [CardFile] {
        let urls = PhotosAsset(files: shot.map { ($0.url.lastPathComponent, $0.url) }, includesRaw: includesRaw).map { Set($0.resources.map(\.url)) } ?? []
        return shot.filter { urls.contains($0.url) }
    }

    /// Nil when nothing of the shot is a picture or clip Photos takes, as when only its edits or
    /// a clip's proxy were imported.
    init?(files: [(name: String, url: URL)], includesRaw: Bool) {
        func ext(_ name: String) -> String { (name as NSString).pathExtension.lowercased() }
        let media = files.filter { !CardScanner.isSideFile(ext($0.name)) }
        if let clip = media.first(where: { CardScanner.videoExtensions.contains(ext($0.name)) }) {
            resources = [Resource(url: clip.url, name: clip.name, role: .video)]
            return
        }
        let raw = media.first { CardScanner.rawExtensions.contains(ext($0.name)) }
        let picture = media.first { CardScanner.previewExtensions.contains(ext($0.name)) }
        if let picture {
            resources = [Resource(url: picture.url, name: picture.name, role: .photo)]
                + (includesRaw ? raw.map { [Resource(url: $0.url, name: $0.name, role: .alternatePhoto)] } ?? [] : [])
        } else if let raw {
            resources = [Resource(url: raw.url, name: raw.name, role: .photo)]
        } else {
            return nil
        }
    }
}

nonisolated enum PhotosLibrary {
    /// Adds a shot and returns its asset's `localIdentifier`.
    typealias Adding = @Sendable (PhotosAsset) async throws -> String

    struct NotAllowed: NeedsUser {
        var errorDescription: String? {
            "Takeup isn't allowed to add to Photos. Allow it in \(Device.settingsApp) → Privacy & Security → Photos."
        }
    }

    /// A sandbox run stands in for this device's own data, which its Photos library is part of.
    struct Unavailable: NeedsUser {
        var errorDescription: String? { "Shots aren't added to Photos in a sandbox." }
    }

    /// Photos took the shot's files but gave nothing to know its asset by.
    struct NoAsset: LocalizedError {
        var errorDescription: String? { "Photos didn't say what it added." }
    }

    /// Asks for add-only access if it hasn't been asked for yet: Takeup never sees what else is in
    /// the library. Whether it's allowed.
    static func requestAccess() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        return status == .authorized || status == .limited
    }

    @concurrent
    static func add(_ asset: PhotosAsset) async throws -> String {
        if Sandbox.root != nil { throw Unavailable() }
        return try await addToLibrary(asset)
    }

    /// `add` without the sandbox's guard, for Test Mode when it's told to use the real library.
    @concurrent
    static func addToLibrary(_ asset: PhotosAsset) async throws -> String {
        if ProcessInfo.isRunningTests { throw Unavailable() }
        guard await requestAccess() else { throw NotAllowed() }
        let added = Mutex<String?>(nil)
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            for resource in asset.resources {
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = resource.name
                request.addResource(with: resource.role.resourceType, fileURL: resource.url, options: options)
            }
            let id = request.placeholderForCreatedAsset?.localIdentifier
            added.withLock { $0 = id }
        }
        // Recorded as added, the shot would count as in Photos with nothing there to show for it.
        guard let id = added.withLock({ $0 }), !id.isEmpty else { throw NoAsset() }
        return id
    }
}

nonisolated extension ImportRecord {
    /// Asks for the plan's shots for Photos to be added there, those it copied anything of.
    mutating func requestPhotos(of plan: ImportPlan) {
        let shots = Set(entries.map(\.shot)).intersection(plan.photosShots)
        photos = shots.isEmpty ? nil : PhotosRequest(waiting: shots.sorted(), includesRaw: plan.photosIncludesRaw)
    }

    /// The files of `shot` to add to Photos, once every one it has here is on the destination; nil
    /// until then.
    func photosFiles(of shot: String) -> [(name: String, url: URL)]? {
        let files = entries.filter { $0.shot == shot && !$0.isSideFile }
        guard files.allSatisfy({ $0.state == .uploaded }) else { return nil }
        return files.map { ($0.originalName, sourceURL(of: $0)) }
    }
}

nonisolated extension ImportRecord {
    /// e.g. "4 added to Photos; 1 couldn't be: …", once it's done. Nil when Photos is the destination,
    /// which says as much already.
    var photosNote: String? {
        guard let photos, photos.waiting.isEmpty, destination?.kind != .photos else { return nil }
        let added = photos.added.count, failed = photos.failed.count
        var parts: [String] = []
        if added > 0 { parts.append("\(added) added to \(photos.addedTo).") }
        if failed > 0, let reason = Set(photos.failed.values).count == 1 ? photos.failed.values.first : nil {
            parts.append("\(failed) couldn't be added to Photos: \(reason)")
        } else if failed > 0 {
            parts.append("\(failed) couldn't be added to Photos. See the activity log for why.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}
