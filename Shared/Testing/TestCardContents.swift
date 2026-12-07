#if TEST_MODE
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What a test card can hold, made from the sample shots that come with the app.
nonisolated enum TestCardContents: String, CaseIterable, Identifiable, Sendable {
    case mixed, raw, sidecars, repeated, large

    var id: Self { self }

    var title: String {
        switch self {
        case .mixed: "A bit of everything"
        case .raw: "RAW and JPEG pairs"
        case .sidecars: "Clips, edits and voice memos"
        case .repeated: "The same names twice"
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
        case .mixed: photos(1...6) + photos(7...10, ["RAF", "JPG"]) + [clip, plainClip] + edited + spoken + photos(1...2, folder: "101TAKUP", from: 8)
        case .raw: photos(1...24, ["RAF", "JPG"])
        case .sidecars: [clip, plainClip] + edited + spoken + photos(15...16, ["JPG", "WAV"])
        case .repeated: photos(1...6) + photos(1...6, folder: "101TAKUP", from: 6)
        case .large: photos(1...2000)
        }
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
            let date = taken(index, of: shots.count)
            let picture = try samples.photo(shot.sample, taken: date, width: width, number: index)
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
        func photo(_ sample: Int, taken: Date, width: Int, number: Int) throws -> Data {
            let source = photos[sample % photos.count]
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: width]
            let data = NSMutableData()
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                  let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
            else { throw CocoaError(.fileReadCorruptFile) }
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = "yyyy:MM:dd HH:mm:ss"
            let exif: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: format.string(from: taken), kCGImagePropertyExifUserComment: "Takeup test shot \(number)"]
            CGImageDestinationAddImage(destination, image, [kCGImagePropertyExifDictionary: exif, kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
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
