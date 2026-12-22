// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import ImageIO
import Synchronization

nonisolated enum CardScanner {
    /// Whether this device can decode a format has no bearing on its being here.
    static let rawExtensions: Set<String> = [
        "raf", "arw", "sr2", "srf", "cr3", "cr2", "crw", "nef", "nrw", "dng", "orf", "rw2",
        // The single frame an OM System camera saves beside a High Res Shot's ORF.
        "ori",
        "pef", "rwl", "3fr", "fff", "iiq", "x3f", "srw", "gpr",
    ]
    /// INSP is Insta360's 360° photo. TIFF comes from Nikon DSLRs, and older Phase One backs give their
    /// RAW files its extension.
    static let previewExtensions = ["hif", "heic", "heif", "jpg", "jpeg", "png", "insp", "tif", "tiff"]
    static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "mts", "avi"]
    /// Proxies and thumbnails written beside a clip: GoPro's `.LRV` and `.THM`, DJI's `.LRF`.
    /// They're imported and erased with their clip rather than shown as shots of their own.
    static let clipExtraExtensions: Set<String> = ["lrv", "thm", "lrf"]
    /// Voice memos (and the sound some action cameras record apart from a clip), and edits made on
    /// the card. They're imported and erased with the shot they're named for.
    static let sidecarExtensions: Set<String> = ["wav", "xmp"]
    static var photoExtensions: Set<String> { rawExtensions.union(previewExtensions) }
    /// What travels with a shot rather than being one.
    static func isSideFile(_ ext: String) -> Bool { clipExtraExtensions.contains(ext) || sidecarExtensions.contains(ext) }
    static let mediaExtensions = photoExtensions.union(videoExtensions).union(clipExtraExtensions).union(sidecarExtensions)

    /// Camera cards keep stills under DCIM; Sony puts XAVC video under PRIVATE/M4ROOT.
    static func mediaRoots(in volume: URL) -> [URL] {
        ["DCIM", "PRIVATE"]
            .map { volume.appending(path: $0, directoryHint: .isDirectory) }
            .filter { $0.fileExists }
    }

    /// The card's name as Files and Finder show it. iPadOS names an external drive's folder by
    /// an identifier and gives the card's name as the folder's localized name, which can only be
    /// read while the card's security scope is held (see `CardAccess.waitForName(of:)`). A name
    /// once read is kept: an import's records and Rejected bin folder are named for the card,
    /// and nothing can be read once it's pulled out.
    static func name(of card: URL) -> String {
        #if os(iOS)
        if let known = knownNames.withLock({ $0[card] }) { return known }
        let name = (try? card.freshValues(forKeys: [.localizedNameKey]).localizedName) ?? card.lastPathComponent
        if name != card.lastPathComponent { knownNames.withLock { $0[card] = name } }
        return name
        #else
        return card.lastPathComponent
        #endif
    }

    #if os(iOS)
    private static let knownNames = Mutex<[URL: String]>([:])
    #endif

    /// Sony saves a thumbnail JPEG (`THMBNL`) and a low-resolution proxy (`SUB`) beside each clip in
    /// `PRIVATE/M4ROOT/CLIP`; they belong to the clip rather than being shots of their own.
    private static func isSonyExtra(_ url: URL) -> Bool {
        ["THMBNL", "SUB"].contains(url.lastPathComponent)
            && url.deletingLastPathComponent().lastPathComponent == "M4ROOT"
    }

    static func isCameraCard(_ volume: URL) -> Bool {
        volume.appending(path: "DCIM").fileExists
    }

    /// The card's files, grouped into shots by folder and base name.
    struct Listing: Sendable {
        let base: URL
        let groups: [String: [CardFile]]
        /// What was passed over on the way.
        var others = OtherFiles()
    }

    static func list(volume: URL) -> Listing {
        let roots = mediaRoots(in: volume)
        guard !roots.isEmpty else { return list(roots: [volume], relativeTo: volume) }
        var listing = list(roots: roots, relativeTo: volume)
        listing.others.note(filesIn: volume, skipping: Set(roots.map(\.lastPathComponent)))
        return listing
    }

    static func list(roots: [URL], relativeTo base: URL) -> Listing {
        var groups: [String: [CardFile]] = [:]
        var extras: [CardFile] = []
        var sidecars: [CardFile] = []
        var others = OtherFiles()
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        for root in roots {
            guard let walker = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
            ) else { continue }
            for case let url as URL in walker {
                if isSonyExtra(url) {
                    others.note(filesIn: url)
                    walker.skipDescendants()
                    continue
                }
                let ext = url.pathExtension.lowercased()
                guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
                guard mediaExtensions.contains(ext) else {
                    others.note(url)
                    continue
                }
                let file = CardFile(url: url, size: Int64(values.fileSize ?? 0))
                if clipExtraExtensions.contains(ext) {
                    extras.append(file)
                } else if sidecarExtensions.contains(ext) {
                    sidecars.append(file)
                } else {
                    groups[file.shotPath, default: []].append(file)
                }
            }
        }
        let owners = sidecarOwners(sidecars, in: groups)
        // An extra whose clip isn't on the card stays there, as it did before extras were known.
        for extra in extras {
            if let groupID = clipGroupIDs(of: extra.url).first(where: { groups[$0] != nil }) {
                groups[groupID]?.append(extra)
            } else {
                others.note(extra.url)
            }
        }
        for (sidecar, groupID) in owners { groups[groupID]?.append(sidecar) }
        let owned = Set(owners.map(\.0.url))
        for sidecar in sidecars where !owned.contains(sidecar.url) { others.note(sidecar.url) }

        return Listing(base: base, groups: groups, others: others)
    }

    /// The groups an extra could belong to. A GoPro proxy is named `GL` where its clip is `GX`
    /// (HEVC) or `GH` (H.264), so `GL010001.LRV` goes with `GX010001.MP4`; the thumbnail, DJI's
    /// proxy and older GoPros' `GOPR`/`GP` proxies share the clip's name.
    private static func clipGroupIDs(of url: URL) -> [String] {
        let groupID = url.deletingPathExtension().path(percentEncoded: false)
        let stem = url.deletingPathExtension().lastPathComponent
        guard stem.hasPrefix("GL") else { return [groupID] }
        let folder = url.deletingLastPathComponent()
        return [groupID] + ["GX", "GH"].map {
            folder.appending(path: $0 + stem.dropFirst(2)).path(percentEncoded: false)
        }
    }

    /// The shot each sidecar is certain to belong to; one that has none, or could be either of two
    /// shots', is left out and stays on the card. Canon, Nikon and Sony give a voice memo its shot's
    /// own name, in the same folder. An edit is `DSCF0001.xmp` (Adobe) or `DSCF0001.RAF.xmp`
    /// (darktable and others), which names one file of the shot.
    private static func sidecarOwners(_ sidecars: [CardFile], in groups: [String: [CardFile]]) -> [(CardFile, String)] {
        guard !sidecars.isEmpty else { return [] }
        // Cards' file systems don't tell case apart, and apps write names in either.
        let shots = Dictionary(grouping: groups.keys) { $0.lowercased() }
        let files = Dictionary(groups.flatMap { groupID, files in
            files.map { ($0.url.path(percentEncoded: false).lowercased(), [groupID]) }
        }, uniquingKeysWith: +)
        return sidecars.compactMap { sidecar in
            let name = sidecar.shotPath.lowercased()
            let owners = Set((shots[name] ?? []) + (sidecar.ext == "xmp" ? files[name] ?? [] : []))
            return owners.count == 1 ? (sidecar, owners.first!) : nil
        }
    }

    /// Each shot with what its metadata says, oldest first.
    static func items(in listing: Listing) -> [MediaItem] {
        listing.groups.map { groupID, files in
            item(group: groupID, files: files, base: listing.base) { metadata(of: $0, kind: $1).found }
        }
        .sorted { ($0.captureDate, $0.stem) < ($1.captureDate, $1.stem) }
    }

    /// Each group's shot, `width` at a time, taking what `metadata` remembers of shots read before
    /// and remembering the rest. Also says how many had to be read. A shot that couldn't be read
    /// because its file couldn't, as when the card is pulled, is read again next time.
    static func items(
        _ groups: [String: [CardFile]], base: URL, remembering metadata: ShotMetadata, width: Int
    ) async -> (read: [(shot: String, item: MediaItem)], fresh: Int) {
        let read = await Concurrently.map(Array(groups), width: width) { group -> (shot: String, item: MediaItem, isKnown: Bool, isReadable: Bool) in
            var known: ShotMetadata.Entry?
            var isReadable = true
            var item = item(group: group.key, files: group.value, base: base) { file, kind in
                known = metadata.entry(for: file)
                if let known { return Found(exifDate: known.exifDate, exifSubsecond: known.exifSubsecond, drive: known.drive, aspectRatio: known.aspectRatio) }
                var (found, isFromPhoto) = self.metadata(of: file, kind: kind)
                if kind == .photo, !isFromPhoto {
                    isReadable = (try? FileTransfer.sample(of: file.url)) != nil
                    // It may have been out of reach only when first tried.
                    if isReadable { found = self.metadata(of: file, kind: kind).found }
                }
                return found
            }
            item.duration = known?.duration
            // Clips remembered before lengths were kept are read again.
            let complete = known != nil && (item.kind == .photo || known?.duration != nil)
            return (group.key, item, complete, isReadable)
        }
        // Only clips read just now need their shape and length; remembered ones already have them.
        let fresh = read.filter { !$0.isKnown }.map(\.item)
        let shaped = Dictionary(uniqueKeysWithValues: await withVideoDetails(fresh).map { ($0.id, $0) })
        let items = read.map { shot, item, isKnown, isReadable in
            let item = shaped[item.id] ?? item
            if !isKnown, item.kind == .video ? item.duration != nil : isReadable { metadata.remember(item) }
            return (shot: shot, item: item)
        }
        metadata.save()
        return (items, fresh.count)
    }

    /// One shot from its files, with `metadata` supplying its date and shape.
    static func item(
        group groupID: String, files: [CardFile], base: URL,
        metadata: (CardFile, MediaKind) -> Found
    ) -> MediaItem {
        let basePath = base.path(percentEncoded: false)
        let ordered = files.sorted { (order($0.ext), $0.ext) < (order($1.ext), $1.ext) }
        let display = ordered[0]
        let kind: MediaKind = videoExtensions.contains(display.ext) ? .video : .photo
        let id = groupID.hasPrefix(basePath) ? String(groupID.dropFirst(basePath.count)) : groupID
        let found = metadata(display, kind)
        let taken = found.exifDate.flatMap { exifDateFormatter.date(from: $0) }.map { $0.addingTimeInterval(fraction(found.exifSubsecond)) }
        return MediaItem(
            id: id,
            stem: display.stem,
            files: ordered,
            kind: kind,
            captureDate: taken ?? display.modified ?? .distantPast,
            displayFile: display,
            aspectRatio: found.aspectRatio,
            exifDate: found.exifDate,
            exifSubsecond: found.exifSubsecond,
            drive: found.drive
        )
    }

    /// EXIF's subsecond digits are what follows the decimal point: "05" is 0.05 s.
    private static func fraction(_ digits: String?) -> TimeInterval {
        guard let digits = digits?.trimmingCharacters(in: .whitespaces), !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return 0 }
        return Double("0." + digits) ?? 0
    }

    /// Previewable formats first so the tile shows the camera's JPEG/HEIF rendering, then RAW,
    /// then video, then a clip's extras, then sidecars.
    private static func order(_ ext: String) -> Int {
        if let index = previewExtensions.firstIndex(of: ext) { return index }
        if rawExtensions.contains(ext) { return 100 }
        if clipExtraExtensions.contains(ext) { return 300 }
        if sidecarExtensions.contains(ext) { return 400 }
        return 200
    }

    private static let exifDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter
    }()

    /// What's read from inside a shot.
    struct Found {
        /// As the camera wrote it: its own clock's time, with no time zone.
        var exifDate: String?
        var exifSubsecond: String?
        var drive: DriveMode?
        var aspectRatio: Double
    }

    /// Videos start at 16:9; `withVideoDetails` fills in their real shape. `isFromPhoto` is false
    /// when a photo couldn't be opened and its shape is a stand-in.
    private static func metadata(of file: CardFile, kind: MediaKind) -> (found: Found, isFromPhoto: Bool) {
        var found = Found(aspectRatio: kind == .video ? 16.0 / 9 : 1.5)
        guard kind == .photo,
              let source = PhotoSource.open(file.url),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return (found, false) }
        if let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            found.exifDate = exif[kCGImagePropertyExifDateTimeOriginal] as? String
            found.exifSubsecond = (exif[kCGImagePropertyExifSubsecTimeOriginal] as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        found.drive = driveMode(in: properties)
        if let width = properties[kCGImagePropertyPixelWidth] as? Double,
           let height = properties[kCGImagePropertyPixelHeight] as? Double, width > 0, height > 0 {
            // EXIF orientations 5–8 are rotated a quarter turn, so width and height swap.
            let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
            found.aspectRatio = orientation >= 5 ? height / width : width / height
        } else if let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary),
                  preview.width > 0, preview.height > 0 {
            // A RAW ImageIO knows but can't decode has no size, only what's embedded in it.
            found.aspectRatio = Double(preview.width) / Double(preview.height)
        } else {
            return (found, false)
        }
        return (found, true)
    }

    /// From the maker notes ImageIO reads: an iPhone's burst, Canon's continuous drive, and the
    /// continuous bit of Nikon's shooting mode. Other cameras keep it where ImageIO doesn't look.
    private static func driveMode(in properties: [CFString: Any]) -> DriveMode? {
        // Apple's maker note tag 11 is the burst's UUID (exiftool's BurstUUID).
        if let apple = properties[kCGImagePropertyMakerAppleDictionary] as? [String: Any],
           let burst = apple["11"] as? String, !burst.isEmpty {
            return .burst(burst)
        }
        if let canon = properties[kCGImagePropertyMakerCanonDictionary] as? [CFString: Any],
           let drive = canon[kCGImagePropertyMakerCanonContinuousDrive] as? Int {
            return drive == 0 ? .single : .continuous
        }
        if let nikon = properties[kCGImagePropertyMakerNikonDictionary] as? [CFString: Any],
           let mode = nikon[kCGImagePropertyMakerNikonShootingMode] as? Int {
            return mode & 1 == 0 ? .single : .continuous
        }
        return nil
    }

    /// Reads each clip's length and display size (with its rotation applied) so portrait clips get
    /// portrait tiles. Only the movie header is read, a few at a time, so it costs little even on a card.
    static func withVideoDetails(_ items: [MediaItem]) async -> [MediaItem] {
        let videos = items.indices.filter { items[$0].kind == .video }
        guard !videos.isEmpty else { return items }
        var updated = items
        await withTaskGroup(of: (Int, Double?, Double?).self) { group in
            for index in videos {
                let url = items[index].displayFile.url
                group.addTask {
                    let (ratio, duration) = await videoDetails(of: url)
                    return (index, ratio, duration)
                }
            }
            for await (index, ratio, duration) in group {
                if let ratio { updated[index].aspectRatio = ratio }
                updated[index].duration = duration
            }
        }
        return updated
    }

    /// When a clip was filmed, as its own metadata says.
    static func creationDate(ofClip url: URL) async -> Date? {
        guard let item = try? await AVURLAsset(url: url).load(.creationDate) else { return nil }
        return try? await item.load(.dateValue)
    }

    private static func videoDetails(of url: URL) async -> (aspectRatio: Double?, duration: Double?) {
        let asset = AVURLAsset(url: url)
        let duration = (try? await asset.load(.duration)).map(\.seconds).flatMap { $0.isFinite ? $0 : nil }
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let (size, transform) = try? await track.load(.naturalSize, .preferredTransform)
        else { return (nil, duration) }
        let shown = CGRect(origin: .zero, size: size).applying(transform)
        return (shown.height != 0 ? abs(shown.width / shown.height) : nil, duration)
    }
}
