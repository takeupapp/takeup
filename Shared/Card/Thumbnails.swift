// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import CryptoKit
import ImageIO
import Synchronization
import UniformTypeIdentifiers

/// Thumbnails come from a memory cache, then a JPEG cache on disk, and only then from the card.
/// Reading from an SD card is the slow part, so a card's grid is prefetched as soon as it opens
/// and a card seen before opens instantly.
/// `@unchecked` for `NSCache`, which is documented as thread-safe but not marked `Sendable`.
nonisolated final class Thumbnails: @unchecked Sendable {
    static var shared: Thumbnails { perPlace.value }
    private static let perPlace = PerPlace { Thumbnails() }
    static let gridSize = 800
    static let fullSize = 3000

    private let memory = NSCache<NSString, CGImage>()
    /// Loads in progress, so a shot requested by the view while the prefetcher is already
    /// reading it is read once.
    private let inFlight = Mutex<[String: Task<CGImage?, Never>]>([:])
    private let diskDirectory: URL

    init() {
        // About 12 full-size images (~24 MB each) plus some 400 of a card's grid thumbnails (1.7 MB
        // each), on a device with 8 GB or more; an eighth of what a smaller one has.
        memory.totalCostLimit = Int(min(ProcessInfo.processInfo.physicalMemory / 8, 1024 * 1024 * 1024))
        diskDirectory = AppPaths.support.appending(path: "Thumbnails", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
        // The first thumbnail is asked for by a view on the main thread, and the cache can hold
        // thousands of files to look at.
        Task.detached(priority: .utility) { [diskDirectory] in
            Self.pruneDiskCache(diskDirectory, olderThan: 30)
        }
    }

    func cached(for item: MediaItem, maxPixelSize: Int) -> CGImage? {
        memory.object(forKey: key(item, maxPixelSize) as NSString)
    }

    /// Whoever asked, the result is cached: a shot the user skipped past is ready when they come back.
    @concurrent
    func image(for item: MediaItem, maxPixelSize: Int) async -> CGImage? {
        let key = key(item, maxPixelSize)
        if let image = memory.object(forKey: key as NSString) { return image }
        let task = inFlight.withLock { inFlight in
            if let running = inFlight[key] { return running }
            let task = Task { await self.load(item, maxPixelSize: maxPixelSize, key: key) }
            inFlight[key] = task
            return task
        }
        let image = await task.value
        inFlight.withLock { _ = $0.removeValue(forKey: key) }
        return image
    }

    @concurrent
    private func load(_ item: MediaItem, maxPixelSize: Int, key: String) async -> CGImage? {
        let diskURL = diskDirectory.appending(path: "\(Self.fileName(for: key)).jpg")
        let usesDisk = maxPixelSize <= Self.gridSize
        var image = usesDisk ? Self.decode(diskURL) : nil
        if image == nil {
            image = await Self.render(item, maxPixelSize: maxPixelSize)
            if usesDisk, let image { Self.writeJPEG(image, to: diskURL) }
        }
        if let image { memory.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * image.height) }
        return image
    }

    /// Four at a time: enough to keep a card reader busy without starving the shots the user is
    /// looking at, which are requested on demand alongside.
    @concurrent
    func prefetch(_ items: [MediaItem], maxPixelSize: Int = gridSize) async {
        let started = ContinuousClock.now
        let missing = Mutex(0)
        defer {
            if maxPixelSize == Self.gridSize, !Task.isCancelled {
                ActivityLog.note("thumbnails", "Prefetched \(items.count) grid thumbnails in \(started.duration(to: .now).formattedSeconds); \(missing.withLock { $0 }) missing")
            }
        }
        await withTaskGroup(of: Void.self) { group in
            var pending = items[...]
            for _ in 0..<4 {
                guard let item = pending.popFirst() else { break }
                group.addTask { if await self.image(for: item, maxPixelSize: maxPixelSize) == nil { missing.withLock { $0 += 1 } } }
            }
            while await group.next() != nil {
                if Task.isCancelled { group.cancelAll(); return }
                guard let item = pending.popFirst() else { continue }
                group.addTask { if await self.image(for: item, maxPixelSize: maxPixelSize) == nil { missing.withLock { $0 += 1 } } }
            }
        }
    }

    private static func render(_ item: MediaItem, maxPixelSize: Int) async -> CGImage? {
        switch item.kind {
        case .photo:
            #if os(iOS)
            if isHEIF(item.displayFile.url) {
                // A RAW's embedded JPEG skips the HEVC decoder, and only part of its file is read
                // rather than all of the HIF. A RAF's is 4416 pixels wide and rotated correctly;
                // a Sony ARW's 1616-pixel one does for the grid only.
                if let raw = item.files.first(where: { CardScanner.rawExtensions.contains($0.ext) }),
                   let preview = await reading(raw, { rawPreview(at: $0, maxPixelSize: maxPixelSize) }) {
                    return preview
                }
                return await decodeHEIF(item.displayFile, maxPixelSize: maxPixelSize)
            }
            #endif
            return await reading(item.displayFile) { url in
                PhotoSource.open(url).flatMap { photo($0, isHEIF: isHEIF(url), maxPixelSize: maxPixelSize) }
            }
        case .video:
            return await reading(item.displayFile) { await videoFrame(at: $0, maxPixelSize: maxPixelSize) }
        }
    }

    /// `body` given this device's copy of `file` if there is one, otherwise the file itself,
    /// counted as a read of the card, which copying ahead gives way to.
    private static func reading<T>(_ file: CardFile, _ body: (URL) async -> T) async -> T {
        if let copy = CopyAhead.localCopy(of: file.url) { return await body(copy) }
        return await CardReads.shared.reading { await body(file.url) }
    }

    private static func isHEIF(_ url: URL) -> Bool {
        ["hif", "heic", "heif"].contains(url.pathExtension.lowercased())
    }

    #if os(iOS)
    /// HEIF decoding hung for good with several images at once in the iPad simulator (Xcode 27.2,
    /// iOS 27.2 runtime), every decoding thread waiting inside the HEVC decoder.
    private static let decoding = AsyncSemaphore(limit: 2)

    /// Reads the whole file before taking one of the few decoding slots. Reading a card on an
    /// M1 iPad Pro (iPadOS 27.2, USB-C reader) stalled again and again, about 8.5 s at a time,
    /// for HIF, RAF, ARW and JPG files alike; a stall now holds up only its own thumbnail.
    private static func decodeHEIF(_ file: CardFile, maxPixelSize: Int) async -> CGImage? {
        let name = file.url.lastPathComponent
        let started = ContinuousClock.now
        guard let data = await reading(file, { try? Data(contentsOf: $0) }) else {
            ActivityLog.problem("thumbnails", "Couldn't read \(name)")
            return nil
        }
        let read = started.duration(to: .now)
        if read > .seconds(2) {
            ActivityLog.note("thumbnails", "Slow read of \(name): \(data.count.formatted(.byteCount(style: .file))) in \(read.formattedSeconds)")
        }
        let queued = ContinuousClock.now
        return await decoding.run {
            let waited = queued.duration(to: .now)
            return watched(name, waited: waited) {
                CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
                    .flatMap { photo($0, isHEIF: true, maxPixelSize: maxPixelSize) }
            }
        }
    }

    /// Logs a decode that fails, is slow, or never finishes. The check for one that never finishes
    /// runs on a dispatch queue, as a decode stuck in the HEVC decoder can hold up the threads
    /// Swift's tasks run on.
    private static func watched(_ name: String, waited: Duration, _ decode: () -> CGImage?) -> CGImage? {
        let done = Flag()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10) {
            if !done.isSet { ActivityLog.problem("thumbnails", "Still decoding \(name) after 10 sec (waited \(public: waited.formattedSeconds) for a decoder)") }
        }
        let started = ContinuousClock.now
        let image = decode()
        done.set(true)
        let took = started.duration(to: .now)
        if image == nil {
            ActivityLog.problem("thumbnails", "Couldn't decode \(name) (in \(public: took.formattedSeconds))")
        } else if took > .seconds(2) || waited > .seconds(5) {
            ActivityLog.note("thumbnails", "Slow thumbnail for \(name): decoded in \(took.formattedSeconds) after waiting \(waited.formattedSeconds) for a decoder")
        }
        return image
    }

    /// A RAW file's embedded JPEG, if it's big enough, without decoding the RAW itself.
    private static func rawPreview(at url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = PhotoSource.open(url) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              max(preview.width, preview.height) >= maxPixelSize * 3 / 4
        else { return nil }
        return preview
    }
    #endif

    private func key(_ item: MediaItem, _ maxPixelSize: Int) -> String {
        // By name, exact size and the camera's date, so a shot's copies on the card, on this device
        // after importing and on the NAS share one thumbnail, but another shot given its name again
        // has its own. Clips have no such date, but no two are likely to be of one size.
        "v5|\(item.displayFile.matchKey)|\(item.exifDate ?? "")|\(maxPixelSize)"
    }

    /// A key as a file's name on disk. Hashed only here, as views look in memory at every redraw.
    private static func fileName(for key: String) -> String {
        FileTransfer.hex(SHA256.hash(data: Data(key.utf8)).prefix(16))
    }

    /// Fuji HIF files carry a preview big enough for the grid, which is about twice as fast to
    /// read as decoding the image; fall back to a full decode when the embedded one is too small.
    /// A HIF's preview is stored unrotated, and ImageIO's transform turns the canvas without
    /// turning the picture (a sideways image in the top of a portrait frame), so rotated HIFs are
    /// decoded in full. A RAF's 4416-pixel preview rotates correctly, and decoding the RAW itself
    /// measured 4.7 s against 0.2 s for the preview, read from the NAS.
    /// On an M1 iPad Pro (iPadOS 27.2) a HIF's preview comes out solid black, so the iPad decodes
    /// every HIF in full.
    private static func photo(_ source: CGImageSource, isHEIF: Bool, maxPixelSize: Int) -> CGImage? {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        #if os(iOS)
        let skipsPreview = isHEIF
        #else
        let skipsPreview = isHEIF && (properties?[kCGImagePropertyOrientation] as? Int ?? 1) != 1
        #endif
        func thumbnail(_ mode: CFString) -> CGImage? {
            let options: [CFString: Any] = [
                mode: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
        let embedded = skipsPreview ? nil : thumbnail(kCGImageSourceCreateThumbnailFromImageIfAbsent)
        if let embedded, max(embedded.width, embedded.height) >= maxPixelSize * 3 / 4 { return embedded }
        // A small preview is better than none, for a RAW that can't be decoded.
        return thumbnail(kCGImageSourceCreateThumbnailFromImageAlways) ?? embedded
    }

    private static func videoFrame(at url: URL, maxPixelSize: Int) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        return try? await generator.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)).image
    }

    /// Decoded here rather than when first drawn, on the main thread: 2.4 ms a thumbnail against
    /// 0.1 ms, on an M1 Max. ImageIO keeps the pixels in purgeable memory either way.
    private static func decode(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    private static func writeJPEG(_ image: CGImage, to url: URL) {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        CGImageDestinationFinalize(destination)
    }

    private static func pruneDiskCache(_ diskDirectory: URL, olderThan days: Int) {
        let cutoff = Date.now.addingTimeInterval(-Double(days) * 86_400)
        let files = (try? FileManager.default.contentsOfDirectory(at: diskDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, modified < cutoff { try? FileManager.default.removeItem(at: file) }
        }
    }
}
