// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Makes the sample card in "Sample Shots/": swift Design/DrawSampleShots.swift [card folder] [shot...]
// Every picture is computed from Design/SampleShots.metal; nothing is photographed or downloaded.
// Naming shots (e.g. DSC_0104) makes only those. Takes a few minutes on an Apple silicon Mac.
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

/// Laid out as `Shot` in SampleShots.metal.
struct Shot {
    var eye: SIMD4<Float>
    var look: SIMD4<Float>
    var sun: SIMD4<Float>
    var tint: SIMD4<Float>
    var land: SIMD4<Float>
    var more: SIMD4<Float>
    var size = SIMD4<UInt32>(0, 0, 0, 0)
}

struct Picture {
    let name: String
    /// When it was taken, as EXIF has it.
    let taken: String
    /// The fraction of a second after `taken`, as EXIF's subsecond digits.
    var subsecond: String? = nil
    /// Held upright: the file is the sensor's own landscape frame, turned by its orientation flag.
    var isPortrait = false
    let focalLength: Double
    let aperture: Double
    let shutter: Double
    let iso: Int
    let shot: Shot
}

func landscape(
    eye: SIMD3<Float>, look: SIMD3<Float>, zoom: Float, exposure: Float, sun: SIMD3<Float>, tint: SIMD3<Float>,
    clouds: Float = 0, haze: Float, height: Float = 1.5, snow: Float = 1, water: Float = -1, forest: Float = 0.6,
    seed: Float, sea: Bool = false, night: Float = 0
) -> Shot {
    Shot(eye: SIMD4(eye, zoom), look: SIMD4(look, exposure), sun: SIMD4(sun, clouds), tint: SIMD4(tint, haze),
         land: SIMD4(height, snow, water, forest), more: SIMD4(sea ? 1 : 0, seed, 0, night))
}

/// Scenes 2 to 6 in SampleShots.metal; `blur` is the aperture's radius.
func stillLife(
    _ scene: Float, eye: SIMD3<Float>, look: SIMD3<Float>, zoom: Float, exposure: Float,
    window: SIMD3<Float>, tint: SIMD3<Float>, wall: SIMD3<Float>, blur: Float
) -> Shot {
    Shot(eye: SIMD4(eye, zoom), look: SIMD4(look, exposure), sun: SIMD4(window, 0), tint: SIMD4(tint, 0),
         land: SIMD4(wall, blur), more: SIMD4(scene, 0, 0, 0))
}

let gold = SIMD3<Float>(1.0, 0.66, 0.38), white = SIMD3<Float>(1.0, 0.95, 0.88), rose = SIMD3<Float>(1.0, 0.55, 0.36)
let daylight = SIMD3<Float>(1.0, 0.93, 0.84)

func lake(look: SIMD3<Float>, zoom: Float) -> Shot {
    landscape(eye: [0, 0.3, 0], look: look, zoom: zoom, exposure: 1.0, sun: [-0.8, 0.26, 0.05], tint: gold,
              clouds: 0.35, haze: 0.05, height: 1.7, snow: 0.95, water: 0.06, seed: 6)
}

func sea(exposure: Float) -> Shot {
    landscape(eye: [0, 1.5, 0], look: [1.2, 1.35, 10], zoom: 0.4, exposure: exposure, sun: [0.12, 0.085, 1], tint: rose,
              clouds: 0.5, haze: 0.012, water: 0, seed: 12, sea: true)
}

/// Frames of a burst, `interval` seconds apart from `second` on, numbered on from `first`.
func burst(first: Int, taken: String, interval: Double, count: Int, focalLength: Double, aperture: Double, shutter: Double,
           frame: (Int) -> Shot) -> [Picture] {
    (0..<count).map { n in
        let offset = Double(n) * interval
        let whole = Int(offset), digits = String(format: "%02d", Int((offset - Double(whole)) * 100 + 0.5))
        let second = String(format: "%02d", Int(taken.suffix(2))! + whole)
        return Picture(name: String(format: "DSC_%04d", first + n), taken: taken.dropLast(2) + second, subsecond: digits,
                       focalLength: focalLength, aperture: aperture, shutter: shutter, iso: 100, shot: frame(n))
    }
}

/// DSC_0113's dunes, held by hand: the frame drifts a little from one to the next.
func dunes(_ n: Int) -> Shot {
    let drift: [SIMD2<Float>] = [[0, 0], [0.006, -0.003], [0.011, -0.002], [0.009, 0.004], [0.015, 0.003], [0.02, -0.001]]
    return landscape(eye: [0, 1.3, 0], look: [0.2 + drift[n].x, 0.8 + drift[n].y, 4], zoom: 0.4, exposure: 0.8, sun: [-0.9, 0.3, 0.3], tint: gold,
                     clouds: 0.15, haze: 0.03, height: 1, snow: 9, water: -2, forest: 0, seed: 2)
}

/// Waves breaking at sunset, closer in than DSC_0106, moving on from frame to frame.
func surf(_ n: Int) -> Shot {
    var shot = landscape(eye: [0, 1.1, 0], look: [0.9 + Float(n) * 0.02, 1.0, 10], zoom: 0.55, exposure: 0.66, sun: [0.12, 0.085, 1], tint: rose,
                         clouds: 0.5, haze: 0.012, water: 0, seed: 12, sea: true)
    shot.more.z = 3 + Float(n) * 0.35
    return shot
}

let pictures = [
    Picture(name: "DSC_0101", taken: "2026:10:03 07:41:08", focalLength: 35, aperture: 8, shutter: 1 / 60, iso: 100,
            shot: lake(look: [0.2, 0.42, 4], zoom: 0.4)),
    Picture(name: "DSC_0102", taken: "2026:10:03 07:41:31", focalLength: 50, aperture: 8, shutter: 1 / 60, iso: 100,
            shot: lake(look: [0.5, 0.5, 4], zoom: 0.31)),
    Picture(name: "DSC_0103", taken: "2026:10:03 09:15:55", focalLength: 35, aperture: 8, shutter: 1 / 125, iso: 100, shot: landscape(
        eye: [0, 0.34, 0], look: [0.5, 0.42, 4], zoom: 0.36, exposure: 1.0, sun: [-0.7, 0.4, 0.25], tint: gold,
        clouds: 0.3, haze: 0.09, height: 1.7, snow: 0.95, water: 0.06, seed: 10)),
    Picture(name: "DSC_0104", taken: "2026:10:03 11:02:17", isPortrait: true, focalLength: 35, aperture: 8, shutter: 1 / 250, iso: 100, shot: landscape(
        eye: [0, 0.34, 0], look: [-0.75, 0.75, 4], zoom: 0.42, exposure: 0.95, sun: [-0.75, 0.55, -0.1], tint: white,
        clouds: 0.3, haze: 0.04, height: 1.7, snow: 0.8, water: 0.06, seed: 8)),
    Picture(name: "DSC_0105", taken: "2026:10:03 12:48:40", focalLength: 50, aperture: 8, shutter: 1 / 320, iso: 100, shot: landscape(
        eye: [0, 0.3, 0], look: [0.1, 0.5, 4], zoom: 0.32, exposure: 0.95, sun: [-0.6, 0.75, -0.3], tint: white,
        clouds: 0.5, haze: 0.03, height: 1.7, snow: 0.5, water: 0.06, forest: 0.4, seed: 1)),
    Picture(name: "DSC_0106", taken: "2026:10:03 18:31:22", focalLength: 35, aperture: 11, shutter: 1 / 200, iso: 100, shot: sea(exposure: 0.62)),
    Picture(name: "DSC_0108", taken: "2026:10:03 21:54:03", focalLength: 35, aperture: 2, shutter: 8, iso: 1600, shot: landscape(
        eye: [0, 0.3, 0], look: [0, 0.75, 4], zoom: 0.45, exposure: 2.6, sun: [-0.8, 0.5, -0.2], tint: SIMD3(0.75, 0.85, 1),
        haze: 0.03, height: 1.7, snow: 0.95, water: 0.06, seed: 4, night: 1)),
    Picture(name: "DSC_0109", taken: "2026:10:04 08:26:45", focalLength: 50, aperture: 2.8, shutter: 1 / 125, iso: 400, shot: stillLife(
        5, eye: [0.5, 1.9, -3.6], look: [-0.12, 0.28, 0.1], zoom: 0.25, exposure: 0.8, window: [-0.8, 0.5, 0.25],
        tint: daylight, wall: [0.42, 0.36, 0.3], blur: 0.07)),
    Picture(name: "DSC_0110", taken: "2026:10:04 10:07:12", focalLength: 50, aperture: 4, shutter: 1 / 100, iso: 400, shot: stillLife(
        2, eye: [0.3, 1.5, -4.2], look: [0.04, 0.42, 0], zoom: 0.22, exposure: 0.8, window: [-0.8, 0.5, -0.3],
        tint: daylight, wall: [0.3, 0.36, 0.38], blur: 0.04)),
    Picture(name: "DSC_0111", taken: "2026:10:04 10:15:38", focalLength: 85, aperture: 2.8, shutter: 1 / 125, iso: 400, shot: stillLife(
        4, eye: [-0.4, 0.95, -4.0], look: [-0.04, 0.42, 0], zoom: 0.19, exposure: 0.75, window: [0.82, 0.45, -0.15],
        tint: gold * 1.15, wall: [0.16, 0.2, 0.19], blur: 0.06)),
    Picture(name: "DSC_0112", taken: "2026:10:04 10:40:09", isPortrait: true, focalLength: 50, aperture: 4, shutter: 1 / 100, iso: 400, shot: stillLife(
        6, eye: [0.3, 1.6, -4.6], look: [0.02, 1.12, 0], zoom: 0.33, exposure: 0.82, window: [-0.8, 0.5, -0.25],
        tint: daylight, wall: [0.5, 0.45, 0.36], blur: 0.04)),
    Picture(name: "DSC_0113", taken: "2026:10:04 17:20:51", focalLength: 35, aperture: 11, shutter: 1 / 160, iso: 100, shot: landscape(
        eye: [0, 1.3, 0], look: [0.2, 0.8, 4], zoom: 0.4, exposure: 0.8, sun: [-0.9, 0.3, 0.3], tint: gold,
        clouds: 0.15, haze: 0.03, height: 1, snow: 9, water: -2, forest: 0, seed: 2)),
] + burst(first: 114, taken: "2026:10:04 17:21:04", interval: 0.125, count: 6, focalLength: 35, aperture: 11, shutter: 1 / 160, frame: dunes)
  + burst(first: 120, taken: "2026:10:04 18:02:41", interval: 0.1, count: 10, focalLength: 85, aperture: 8, shutter: 1 / 1000, frame: surf)

/// The sea of DSC_0106, moving.
let clip = (name: "DSC_0107", taken: "2026-10-03T18:33:10-0700", seconds: 5, shot: sea(exposure: 0.62))

// MARK: Rendering

let device = MTLCreateSystemDefaultDevice()!
let queue = device.makeCommandQueue()!
let source = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "SampleShots.metal")
let library = try device.makeLibrary(source: String(contentsOf: source, encoding: .utf8), options: nil)
let render = try device.makeComputePipelineState(function: library.makeFunction(name: "render")!)
let develop = try device.makeComputePipelineState(function: library.makeFunction(name: "develop")!)

/// BGRA pixels, as many samples to each as `samples`.
func pixels(of shot: Shot, width: Int, height: Int, samples: Int) -> [UInt8] {
    func texture(_ format: MTLPixelFormat, _ storage: MTLStorageMode) -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = storage
        return device.makeTexture(descriptor: descriptor)!
    }
    let sum = texture(.rgba32Float, .shared), out = texture(.bgra8Unorm, .shared)
    let empty = [Float](repeating: 0, count: width * height * 4)
    sum.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: empty, bytesPerRow: width * 16)
    var shot = shot
    func run(_ pipeline: MTLComputePipelineState, _ textures: [MTLTexture]) {
        let commands = queue.makeCommandBuffer()!
        let encoder = commands.makeComputeCommandEncoder()!
        encoder.setComputePipelineState(pipeline)
        encoder.setTextures(textures, range: 0..<textures.count)
        encoder.setBytes(&shot, length: MemoryLayout<Shot>.stride, index: 0)
        encoder.dispatchThreads(MTLSizeMake(width, height, 1), threadsPerThreadgroup: MTLSizeMake(16, 16, 1))
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { fatalError("\(error)") }
    }
    // A few at a time, as macOS stops work that holds the GPU for long.
    let batch = 2
    for first in stride(from: 0, to: samples, by: batch) {
        shot.size = SIMD4(UInt32(width), UInt32(height), UInt32(first), UInt32(min(batch, samples - first)))
        run(render, [sum])
    }
    run(develop, [sum, out])
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    out.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
    return bytes
}

func image(_ bytes: [UInt8], width: Int, height: Int) -> CGImage {
    CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue)],
            provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

/// Turned a quarter turn anticlockwise, as a camera held upright records it; orientation 6 turns it back.
func asRecorded(_ upright: CGImage) -> CGImage {
    let context = CGContext(data: nil, width: upright.height, height: upright.width, bitsPerComponent: 8, bytesPerRow: 0,
                            space: upright.colorSpace!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.translateBy(x: CGFloat(upright.height), y: 0)
    context.rotate(by: .pi / 2)
    context.draw(upright, in: CGRect(x: 0, y: 0, width: upright.width, height: upright.height))
    return context.makeImage()!
}

func write(_ picture: Picture, long: Int, short: Int, samples: Int, to url: URL) {
    let (width, height) = picture.isPortrait ? (short, long) : (long, short)
    let upright = image(pixels(of: picture.shot, width: width, height: height, samples: samples), width: width, height: height)
    var exif: [CFString: Any] = [
        kCGImagePropertyExifDateTimeOriginal: picture.taken, kCGImagePropertyExifDateTimeDigitized: picture.taken,
        kCGImagePropertyExifFNumber: picture.aperture, kCGImagePropertyExifExposureTime: picture.shutter,
        kCGImagePropertyExifISOSpeedRatings: [picture.iso], kCGImagePropertyExifFocalLength: picture.focalLength,
        kCGImagePropertyExifLensModel: "Sample Lens \(Int(picture.focalLength)) mm",
    ]
    if let subsecond = picture.subsecond { exif[kCGImagePropertyExifSubsecTimeOriginal] = subsecond }
    let properties: [CFString: Any] = [
        kCGImageDestinationLossyCompressionQuality: 0.72,
        kCGImagePropertyOrientation: picture.isPortrait ? 6 : 1,
        kCGImagePropertyTIFFDictionary: [
            kCGImagePropertyTIFFMake: "Takeup", kCGImagePropertyTIFFModel: "Sample Camera",
            kCGImagePropertyTIFFDateTime: picture.taken, kCGImagePropertyTIFFSoftware: "DrawSampleShots",
        ],
        kCGImagePropertyExifDictionary: exif,
    ]
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, picture.isPortrait ? asRecorded(upright) : upright, properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { fatalError("Couldn't write \(url.path)") }
}

/// H.264 in a QuickTime file, dated as a camera dates its clips.
func writeClip(to url: URL) async throws {
    let (width, height, rate) = (1280, 720, 24)
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let date = AVMutableMetadataItem()
    date.identifier = .quickTimeMetadataCreationDate
    date.value = clip.taken as NSString
    writer.metadata = [date]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 2_000_000],
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
    ])
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<(clip.seconds * rate) {
        var shot = clip.shot
        shot.more.z = Float(frame) / Float(rate)
        let bytes = pixels(of: shot, width: width, height: height, samples: 8)
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        CVPixelBufferLockBaseAddress(buffer!, [])
        let stride = CVPixelBufferGetBytesPerRow(buffer!)
        bytes.withUnsafeBytes { source in
            for y in 0..<height { memcpy(CVPixelBufferGetBaseAddress(buffer!)! + y * stride, source.baseAddress! + y * width * 4, width * 4) }
        }
        CVPixelBufferUnlockBaseAddress(buffer!, [])
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
        adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(rate)))
    }
    input.markAsFinished()
    await writer.finishWriting()
    if let error = writer.error { throw error }
}

// MARK: Main

let arguments = CommandLine.arguments.dropFirst()
let root = URL(filePath: arguments.first ?? "Sample Shots", directoryHint: .isDirectory)
let wanted = Set(arguments.dropFirst())
let draft = ProcessInfo.processInfo.environment["DRAFT"] != nil
let folder = root.appending(path: "DCIM/100TAKUP", directoryHint: .isDirectory)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for picture in pictures where wanted.isEmpty || wanted.contains(picture.name) {
    let started = Date.now
    let isStill = picture.shot.more.x > 1.5
    write(picture, long: draft ? 600 : 1920, short: draft ? 400 : 1280, samples: isStill ? (draft ? 48 : 600) : (draft ? 4 : 12),
          to: folder.appending(path: "\(picture.name).JPG"))
    print(picture.name, Date.now.timeIntervalSince(started).formatted(.number.precision(.fractionLength(1))), "s")
}
if wanted.isEmpty || wanted.contains(clip.name) {
    try await writeClip(to: folder.appending(path: "\(clip.name).MOV"))
    print(clip.name)
}
