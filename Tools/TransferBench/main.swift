// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

// Times the app's own copying code (FileTransfer.swift, compiled in alongside) between real drives,
// so ways of copying can be compared by measurement. See Tools/bench-transfer.sh.

struct Options {
    var from: URL?
    /// Where to make a source file of random bytes, when there's no `from`: on a card, to time reading one.
    var makeOn: URL?
    var to: URL
    var gigabytes = 2.0
}

func parse() -> Options {
    var from: URL?
    var makeOn: URL?
    var to: URL?
    var gigabytes = 2.0
    var args = CommandLine.arguments.dropFirst().makeIterator()
    while let arg = args.next() {
        switch arg {
        case "--from": from = args.next().map { URL(filePath: $0) }
        case "--make-on": makeOn = args.next().map { URL(filePath: $0, directoryHint: .isDirectory) }
        case "--to": to = args.next().map { URL(filePath: $0, directoryHint: .isDirectory) }
        case "--gb": gigabytes = args.next().flatMap(Double.init) ?? gigabytes
        default:
            FileHandle.standardError.write(Data("Unknown argument \(arg)\n".utf8))
            exit(2)
        }
    }
    guard let to else {
        FileHandle.standardError.write(Data("Usage: bench-transfer --to <folder> [--from <file or folder> | --make-on <folder>] [--gb 2]\n".utf8))
        exit(2)
    }
    return Options(from: from, makeOn: makeOn, to: to, gigabytes: gigabytes)
}

/// Files to copy from `from`, largest first, until they add up to `bytes`. Only read.
func sources(in from: URL, upTo bytes: Int64) -> [URL] {
    let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
    var isFolder: ObjCBool = false
    FileManager.default.fileExists(atPath: from.path(percentEncoded: false), isDirectory: &isFolder)
    guard isFolder.boolValue else { return [from] }
    let all = (FileManager.default.enumerator(at: from, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)?.allObjects as? [URL] ?? [])
        .compactMap { url -> (URL, Int64)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true, let size = values.fileSize else { return nil }
            return (url, Int64(size))
        }
        .sorted { $0.1 > $1.1 }
    var picked: [URL] = []
    var total: Int64 = 0
    for (url, size) in all where total < bytes {
        picked.append(url)
        total += size
    }
    return picked
}

func makeSource(bytes: Int64, in folder: URL) throws -> URL {
    let url = folder.appending(path: "source.bin")
    FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil)
    let handle = try FileHandle(forWritingTo: url)
    // Or reading it would time memory rather than the drive.
    _ = fcntl(handle.fileDescriptor, F_NOCACHE, 1)
    var generator = SystemRandomNumberGenerator()
    var chunk = Data(count: 8 << 20)
    var written: Int64 = 0
    while written < bytes {
        chunk.withUnsafeMutableBytes { raw in
            for i in stride(from: 0, to: raw.count, by: 8) { raw.storeBytes(of: generator.next() as UInt64, toByteOffset: i, as: UInt64.self) }
        }
        try handle.write(contentsOf: chunk)
        written += Int64(chunk.count)
    }
    try handle.synchronize()
    try handle.close()
    return url
}

func size(of url: URL) -> Int64 {
    Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
}

func timed(_ body: () throws -> Void) rethrows -> Double {
    let start = ContinuousClock.now
    try body()
    let elapsed = ContinuousClock.now - start
    return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
}

func report(_ what: String, bytes: Int64, seconds: Double) {
    let rate = Double(bytes) / seconds / 1_000_000
    print(what.padding(toLength: 44, withPad: " ", startingAt: 0) + String(format: "%7.1f s %8.0f MB/s", seconds, rate))
}

setvbuf(stdout, nil, _IONBF, 0)
let options = parse()
let scratch = (options.makeOn ?? FileManager.default.temporaryDirectory).appending(path: "transfer-bench-\(UUID().uuidString)", directoryHint: .isDirectory)
let target = options.to.appending(path: "transfer-bench-\(UUID().uuidString)", directoryHint: .isDirectory)
try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
defer {
    try? FileManager.default.removeItem(at: scratch)
    try? FileManager.default.removeItem(at: target)
}

let wanted = Int64(options.gigabytes * 1_000_000_000)
let files = try options.from.map { sources(in: $0, upTo: wanted) } ?? [makeSource(bytes: wanted, in: scratch)]
let bytes = files.reduce(0) { $0 + size(of: $1) }
print("\(files.count) file(s), \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)), from \(options.from?.path(percentEncoded: false) ?? options.makeOn?.path(percentEncoded: false) ?? "this Mac") to \(options.to.path(percentEncoded: false))\n")

/// Reads on one thread while writing on another, with `depth` chunks of `chunk` bytes between them.
func pipelinedCopy(_ source: URL, to destination: URL, chunk: Int, depth: Int) throws {
    let reader = try FileHandle(forReadingFrom: source)
    _ = fcntl(reader.fileDescriptor, F_NOCACHE, 1)
    FileManager.default.createFile(atPath: destination.path(percentEncoded: false), contents: nil)
    let writer = try FileHandle(forWritingTo: destination)
    // Started at 0, as a semaphore that ends below its starting count traps when freed.
    let free = DispatchSemaphore(value: 0)
    for _ in 0..<depth { free.signal() }
    let ready = DispatchSemaphore(value: 0)
    let lock = NSLock()
    nonisolated(unsafe) var queue: [Data] = []
    nonisolated(unsafe) var failure: Error?
    let thread = Thread {
        while true {
            free.wait()
            let data = autoreleasepool { try? reader.read(upToCount: chunk) } ?? Data()
            lock.withLock { queue.append(data) }
            ready.signal()
            if data.isEmpty { return }
        }
    }
    thread.start()
    var hasher = SHA256Hasher()
    while true {
        ready.wait()
        let data = lock.withLock { queue.removeFirst() }
        if data.isEmpty { break }
        hasher.update(data)
        do { try writer.write(contentsOf: data) } catch { failure = error }
        free.signal()
    }
    try writer.close()
    try reader.close()
    if let failure { throw failure }
}

import CryptoKit
struct SHA256Hasher {
    var inner = SHA256()
    mutating func update(_ data: Data) { inner.update(data: data) }
}

func hashRead(_ url: URL, chunk: Int) throws {
    let reader = try FileHandle(forReadingFrom: url)
    _ = fcntl(reader.fileDescriptor, F_NOCACHE, 1)
    var hasher = SHA256()
    while let data = try autoreleasepool(invoking: { try reader.read(upToCount: chunk) }), !data.isEmpty { hasher.update(data: data) }
    _ = hasher.finalize()
    try reader.close()
}

@MainActor func copy(_ name: String, _ body: (URL, URL) throws -> Void) throws {
    var made: [URL] = []
    report(name, bytes: bytes, seconds: try timed {
        for file in files {
            let copy = target.appending(path: "\(UUID().uuidString)-\(file.lastPathComponent)")
            try body(file, copy)
            made.append(copy)
        }
    })
    copies = made
}

@MainActor func readBack(_ name: String, chunk: Int) throws {
    report(name, bytes: bytes, seconds: try timed { for copy in copies { try hashRead(copy, chunk: chunk) } })
}

@MainActor func clear() {
    for copy in copies { try? FileManager.default.removeItem(at: copy) }
    copies = []
}

var copies: [URL] = []
report("Read the source whole (hash)", bytes: bytes, seconds: try timed {
    for file in files { _ = try FileTransfer.hash(of: file) }
})

let strategies = ProcessInfo.processInfo.environment["STRATEGIES"]?.split(separator: ",").map(String.init)
    ?? ["now", "write4", "pipe4", "pipe16", "copyfile", "back16"]
for strategy in strategies {
    switch strategy {
    case "now":
        try copy("Copy, verified (as the app does now)") { try FileTransfer.copyVerified($0, to: $1) }
        try readBack("  Read the copy back alone, 4 MB reads", chunk: 4 << 20)
    case "write4":
        try copy("Write only, 4 MB, one thread") { try pipelinedCopy($0, to: $1, chunk: 4 << 20, depth: 1) }
    case "pipe4":
        try copy("Write only, 4 MB, read ahead 4") { try pipelinedCopy($0, to: $1, chunk: 4 << 20, depth: 4) }
    case "pipe16":
        try copy("Write only, 16 MB, read ahead 4") { try pipelinedCopy($0, to: $1, chunk: 16 << 20, depth: 4) }
    case "copyfile":
        try copy("Write only, copyfile (as Finder)") { source, destination in
            guard copyfile(source.path(percentEncoded: false), destination.path(percentEncoded: false), nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else { throw POSIXError(.EIO) }
        }
    case "back16":
        try copy("Write only, 16 MB, read ahead 4") { try pipelinedCopy($0, to: $1, chunk: 16 << 20, depth: 4) }
        try readBack("  Read back, 16 MB reads", chunk: 16 << 20)
        try readBack("  Read back, 1 MB reads", chunk: 1 << 20)
    case "overlap":
        // One copy already there to read back while the next is written, and then one after the other.
        let source = files[0]
        let size = size(of: source)
        func fresh() -> URL { target.appending(path: "\(UUID().uuidString)-\(source.lastPathComponent)") }
        let first = fresh()
        try pipelinedCopy(source, to: first, chunk: 4 << 20, depth: 1)
        let second = fresh()
        report("Write one, then read back another", bytes: size * 2, seconds: try timed {
            try pipelinedCopy(source, to: second, chunk: 4 << 20, depth: 1)
            try hashRead(first, chunk: 4 << 20)
        })
        let third = fresh()
        report("Write one while reading back another", bytes: size * 2, seconds: try timed {
            let group = DispatchGroup()
            DispatchQueue.global().async(group: group) { try? hashRead(second, chunk: 4 << 20) }
            try pipelinedCopy(source, to: third, chunk: 4 << 20, depth: 1)
            group.wait()
        })
        copies = [first, second, third]
    default:
        print("Unknown strategy \(strategy)")
    }
    clear()
}
