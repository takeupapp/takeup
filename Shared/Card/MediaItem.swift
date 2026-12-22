// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

nonisolated enum MediaKind: String, Sendable {
    case photo, video
}

nonisolated struct CardFile: Hashable, Sendable {
    let url: URL
    let size: Int64

    var ext: String { url.pathExtension.lowercased() }
    var stem: String { url.deletingPathExtension().lastPathComponent }
    /// The path of the shot it's named for; a sidecar or a clip's proxy can go by another name
    /// (see `CardScanner.list(roots:relativeTo:)`).
    var shotPath: String { url.deletingPathExtension().path(percentEncoded: false) }
    /// Its modification date, as of when it was listed.
    var modified: Date? { try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
    var isSidecar: Bool { CardScanner.sidecarExtensions.contains(ext) }

    /// Base name plus exact byte size, for finding a file's possible copies on the NAS. The
    /// extension is left out so an iCloud copy (`DSCF0318.HEIC`) matches the original (`DSCF0318.HIF`).
    var matchKey: String { MatchKey.make(stem: stem, size: size) }
}

nonisolated enum MatchKey {
    static func make(stem: String, size: Int64) -> String { "\(stem.uppercased())|\(size)" }
}

/// One shot as the user sees it: every file on the card that shares a folder and base name,
/// e.g. `DSCF0412.HIF` + `DSCF0412.RAF`.
nonisolated struct MediaItem: Identifiable, Hashable, Sendable {
    let id: String
    let stem: String
    let files: [CardFile]
    let kind: MediaKind
    let captureDate: Date
    let displayFile: CardFile
    /// Width over height as displayed, after the camera's orientation flag is applied.
    var aspectRatio: Double
    /// A clip's length in seconds, once read.
    var duration: Double? = nil
    /// `captureDate` as the camera wrote it, if it did: its own clock's time, with no time zone.
    let exifDate: String?
    /// The fraction of a second after `exifDate`, as its digits, for a camera that writes it.
    let exifSubsecond: String?
    /// What the camera says about the drive mode it was shot in, if it says anything.
    let drive: DriveMode?
    /// What `RejectMemory` remembers the shot by: its folder's name, when it was taken, and its files
    /// by base name and size. Cameras use a name again (a second body, numbering reset, or run past
    /// 9999) and uncompressed RAW files can all be one size, so name and size alone could be
    /// another shot's. Sidecars are left out, as an edit doesn't make it another shot. Kept rather
    /// than worked out on each read, as sorting a card into sections asks for it of every shot.
    let memoryKey: String
    /// Begins every `memoryKey`. Those saved before the folder and date were part of it don't have
    /// it, and match nothing.
    static let memoryKeyPrefix = "2|"

    init(
        id: String, stem: String, files: [CardFile], kind: MediaKind, captureDate: Date,
        displayFile: CardFile, aspectRatio: Double, duration: Double? = nil, exifDate: String? = nil,
        exifSubsecond: String? = nil, drive: DriveMode? = nil
    ) {
        self.id = id
        self.stem = stem
        self.files = files
        self.kind = kind
        self.captureDate = captureDate
        self.displayFile = displayFile
        self.aspectRatio = aspectRatio
        self.duration = duration
        self.exifDate = exifDate
        self.exifSubsecond = exifSubsecond
        self.drive = drive
        let folder = displayFile.url.deletingLastPathComponent().lastPathComponent.uppercased()
        // The camera's own words where it wrote them, as a card's file dates are read by the time
        // zone this device is in.
        let taken = exifDate ?? "m\(Int(captureDate.timeIntervalSince1970))"
        let shot = files.filter { !$0.isSidecar }.map(\.matchKey).sorted().joined(separator: ",")
        memoryKey = "\(Self.memoryKeyPrefix)\(folder)|\(taken)|\(shot)"
    }

    var totalSize: Int64 { files.reduce(0) { $0 + $1.size } }

    /// What every file of it is grouped by, wherever it sits: a card, or the Rejected bin.
    var shotPath: String { displayFile.shotPath }

    /// The files `sidecar` is about: the one it's named for (`DSCF0001.RAF.xmp`), otherwise the
    /// shot's RAW, which is what edits are kept apart from, or whatever it has instead.
    func owners(of sidecar: CardFile) -> [CardFile] {
        let shot = files.filter { !CardScanner.isSideFile($0.ext) }
        let named = shot.filter { $0.url.lastPathComponent.caseInsensitiveCompare(sidecar.stem) == .orderedSame }
        if !named.isEmpty { return named }
        let raw = shot.filter { CardScanner.rawExtensions.contains($0.ext) }
        return raw.isEmpty ? shot : raw
    }

    var label: String { Self.formats(of: files) }

    /// e.g. `HIF + RAF`.
    static func formats(of files: [CardFile]) -> String {
        var seen: Set<String> = []
        return files.map { $0.ext.uppercased() }.filter { seen.insert($0).inserted }.joined(separator: " + ")
    }
}

/// How a photo was taken, from the camera's maker notes, which only some cameras' are read for.
nonisolated enum DriveMode: Hashable, Codable, Sendable {
    /// One frame for each press of the shutter.
    case single
    /// Continuous drive, as long as the shutter was held.
    case continuous
    /// One of the frames of a burst the camera names, as an iPhone does.
    case burst(String)
}

nonisolated enum Bucket: String, Sendable {
    case selected, rejected, onNAS
}
