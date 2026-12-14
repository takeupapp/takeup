// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if TEST_MODE
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What a test card can hold, made from the sample shots that come with the app.
nonisolated enum TestCardContents: String, CaseIterable, Identifiable, Sendable {
    case mixed, raw, sidecars, repeated, bursts, large

    var id: Self { self }

    var title: String {
        switch self {
        case .mixed: "A bit of everything"
        case .raw: "RAW and JPEG pairs"
        case .sidecars: "Clips, edits and voice memos"
        case .repeated: "The same names twice"
        case .bursts: "Bursts"
        case .large: "2,000 shots"
        }
    }

    /// Takeup opens it in Test Mode for how it begins. ExFAT and FAT32 names have up to 11 characters.
    var cardName: String {
        let end = switch self {
        case .mixed: "MIX"
        case .raw: "RAW"
        case .sidecars: "CLP"
        case .repeated: "DUP"
        case .bursts: "BST"
        case .large: "BIG"
        }
        return Sandbox.cardPrefix + end
    }

    private struct Shot {
        var folder = "100TAKUP"
        let stem: String
        /// Which sample it's made from.
        let sample: Int
        var extensions = ["JPG"]
        var isClip = false
        /// When it was taken, in seconds into the card's day, for shots that are timed together.
        var second: Double? = nil
        /// Whether the camera dates it to a fraction of a second.
        var isPrecise = true
        /// Held upright: stored on its side, with an orientation that turns it, as cameras do.
        var isPortrait = false
    }

    private var shots: [Shot] {
        func number(_ n: Int) -> String { "TST_" + String(format: "%04d", n) }
        func photos(_ range: ClosedRange<Int>, _ extensions: [String] = ["JPG"], folder: String = "100TAKUP", from sample: Int = 0) -> [Shot] {
            range.map { Shot(folder: folder, stem: number($0), sample: $0 + sample, extensions: extensions) }
        }
        let clip = Shot(stem: "GX010011", sample: 0, extensions: ["MOV", "THM", "LRV"], isClip: true)
        let plainClip = Shot(stem: "TST_0090", sample: 0, extensions: ["MOV"], isClip: true)
        let edited = photos(12...12, ["RAF", "JPG", "xmp"]) + photos(13...13, ["RAF", "JPG", "RAF.xmp"])
        let spoken = photos(14...14, ["JPG", "WAV"])
        return switch self {
        case .mixed: photos(1...2) + [Shot(stem: number(3), sample: 3, isPortrait: true)] + photos(4...6) + photos(7...10, ["RAF", "JPG"]) + [clip, plainClip] + edited + spoken + photos(1...2, folder: "101TAKUP", from: 8)
        case .raw: photos(1...24, ["RAF", "JPG"])
        case .sidecars: [clip, plainClip] + edited + spoken + photos(15...16, ["JPG", "WAV"])
        case .repeated: photos(1...6) + photos(1...6, folder: "101TAKUP", from: 6)
        case .bursts: Self.burstShots
        case .large: photos(1...2000)
        }
    }

    /// In the bundled sample shots, after the twelve still photos: DSC_0114–0119, a hand-held
    /// burst of dunes, then DSC_0120–0129, a burst of waves.
    private static let dunes = 12, waves = 18

    /// Each sort of run of frames: bursts as a camera shoots them, a long one, frames a stall
    /// interrupts, shots taken one at a time close together, and a camera that dates frames
    /// only to the second.
    private static var burstShots: [Shot] {
        var shots: [Shot] = []
        var number = 1
        func add(_ count: Int, from second: Double, every interval: Double, sample: (Int) -> Int, precise: Bool = true) {
            for n in 0..<count {
                shots.append(Shot(stem: "TST_" + String(format: "%04d", number), sample: sample(n), second: ((second + Double(n) * interval) * 100).rounded() / 100, isPrecise: precise))
                number += 1
            }
        }
        add(1, from: 0, every: 0, sample: { _ in 0 })
        add(6, from: 60, every: 0.125, sample: { dunes + $0 })
        add(1, from: 120, every: 0, sample: { _ in 4 })
        add(10, from: 180, every: 0.1, sample: { waves + $0 })
        // Pressed for each frame, as at a portrait session: not a burst.
        add(4, from: 240, every: 0.8, sample: { _ in 8 })
        // At 15 frames a second until the buffer fills, which stalls it for most of a second.
        add(24, from: 300, every: 1.0 / 15, sample: { waves + $0 % 10 })
        add(16, from: 300 + 24.0 / 15 + 0.8, every: 1.0 / 15, sample: { waves + ($0 + 4) % 10 })
        add(1, from: 360, every: 0, sample: { _ in 9 })
        // Whole seconds only: three frames a second is a burst, one a second isn't.
        add(6, from: 420, every: 1.0 / 3, sample: { dunes + $0 }, precise: false)
        add(4, from: 480, every: 1, sample: { _ in 10 }, precise: false)
        return shots
    }

    /// Yesterday at noon, on the minute, where shots timed together start.
    private static var burstDay: Date {
        Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date.now.addingTimeInterval(-86400)) ?? .now
    }

    /// A day's shooting every so often, up to yesterday.
    private func taken(_ index: Int, of count: Int) -> Date {
        let day = (count - 1 - index) / 40 * 3 + 1
        return Date(timeIntervalSinceReferenceDate: (Date.now.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)
            .addingTimeInterval(TimeInterval(-day * 86400 + index % 40 * 90))
    }

    /// Puts them in `card`, which has none of them yet. Nothing there is ever replaced.
    @concurrent
    func fill(_ card: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        let samples = try Samples()
        let shots = shots
        // Small enough that thousands take seconds to make.
        let width = shots.count > 100 ? 480 : 1920
        for (index, shot) in shots.enumerated() {
            try Task.checkCancellation()
            let folder = card.appending(path: "DCIM/\(shot.folder)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let date = shot.second.map { Self.burstDay.addingTimeInterval($0) } ?? taken(index, of: shots.count)
            let picture = try samples.photo(shot.sample, taken: date, precise: shot.second != nil && shot.isPrecise, isPortrait: shot.isPortrait, width: width, number: index)
            for ext in shot.extensions {
                let data: Data = switch ext {
                case "JPG", "THM": picture
                // Read by what's in it, so it shows, at about the size of a camera's own.
                case "RAF": picture + Self.noise(8_000_000, seed: UInt64(index))
                case "MOV": samples.clip(number: index)
                case "LRV": samples.clip(number: index + 1_000_000)
                case "WAV": Self.silence(seconds: 2)
                default: Data("<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><!-- \(shot.stem) --></x:xmpmeta>\n".utf8)
                }
                // As GoPro names a clip's small copy.
                let stem = ext == "LRV" ? "GL" + shot.stem.dropFirst(2) : shot.stem
                let file = folder.appending(path: "\(stem).\(ext)")
                try data.write(to: file, options: .withoutOverwriting)
                try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path(percentEncoded: false))
            }
            progress(Double(index + 1) / Double(shots.count))
        }
    }

    private struct Samples {
        let photos: [CGImageSource]
        let clip: Data

        init() throws {
            let folder = Bundle.main.url(forResource: "Sample Shots", withExtension: nil)?.appending(path: "DCIM/100TAKUP", directoryHint: .isDirectory)
            let files = try folder.map { try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) } ?? []
            photos = files.filter { $0.pathExtension == "JPG" }.sorted { $0.path() < $1.path() }.compactMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }
            guard !photos.isEmpty, let clip = files.first(where: { $0.pathExtension == "MOV" }) else { throw CocoaError(.fileNoSuchFile) }
            self.clip = try Data(contentsOf: clip)
        }

        /// `number` is in its metadata, so that no two are the same file.
        /// `precise` dates it to the hundredth of a second, as most cameras do.
        func photo(_ sample: Int, taken: Date, precise: Bool = false, isPortrait: Bool = false, width: Int, number: Int) throws -> Data {
            let source = photos[sample % photos.count]
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: width]
            let data = NSMutableData()
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                  let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
            else { throw CocoaError(.fileReadCorruptFile) }
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = "yyyy:MM:dd HH:mm:ss"
            var exif: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: format.string(from: taken), kCGImagePropertyExifUserComment: "Takeup test shot \(number)"]
            if precise {
                let hundredths = Int((taken.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 100).rounded())
                exif[kCGImagePropertyExifSubsecTimeOriginal] = String(format: "%02d", hundredths)
            }
            var properties: [CFString: Any] = [kCGImagePropertyExifDictionary: exif, kCGImageDestinationLossyCompressionQuality: 0.7]
            if isPortrait { properties[kCGImagePropertyOrientation] = CGImagePropertyOrientation.right.rawValue }
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
            return data as Data
        }

        /// With an empty box at its end, which players skip.
        func clip(number: Int) -> Data {
            clip + Data([0, 0, 0, 12]) + Data("free".utf8) + withUnsafeBytes(of: UInt32(number).bigEndian) { Data($0) }
        }
    }

    private static func noise(_ count: Int, seed: UInt64) -> Data {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        var words = [UInt64](repeating: 0, count: count / 8)
        for index in words.indices {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            words[index] = state
        }
        return words.withUnsafeBytes { Data($0) }
    }

    private static func silence(seconds: Int) -> Data {
        let rate = 8000, bytes = rate * seconds
        func little(_ value: Int, _ size: Int) -> Data { Data((0..<size).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }) }
        var file = Data("RIFF".utf8) + little(36 + bytes, 4) + Data("WAVEfmt ".utf8) + little(16, 4)
        // One channel of 8-bit sound.
        for (value, size) in [(1, 2), (1, 2), (rate, 4), (rate, 4), (1, 2), (8, 2)] { file += little(value, size) }
        file += Data("data".utf8) + little(bytes, 4)
        return file + Data(repeating: 128, count: bytes)
    }
}
#endif
