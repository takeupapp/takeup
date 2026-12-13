// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreTransferable
import Foundation

/// What's on a card, as plain text for a tester to send: folders, file names and sizes, and what
/// Takeup makes of each file. Nothing is read from inside the files, and nothing outside the card,
/// nor its name, is mentioned.
nonisolated struct CardReport: Sendable {
    /// What an import does with a file. Says nothing of whether it's already at the destination or
    /// rejected.
    enum Use: String, CaseIterable {
        case shot = "import"
        /// A clip's proxy or thumbnail, a voice memo or an edit, imported with its shot.
        case side = "side file"
        case left = "leave"
    }

    struct Limits {
        /// A folder with more files than this lists only the first few of each kind.
        var filesPerFolder = 60
        var ofEachKind = 8
        var folders = 300
        /// Files past this aren't looked at.
        var files = 100_000
    }

    private struct File {
        let name: String
        let size: Int64
        let use: Use

        var kind: Kind { Kind(ext: (name as NSString).pathExtension.uppercased(), use: use) }
    }

    private struct Kind: Hashable {
        let ext: String
        let use: Use

        var title: String { ext.isEmpty ? "no extension" : ".\(ext)" }
    }

    let text: String

    /// Reads the card's folders, away from the caller's actor.
    @concurrent
    static func make(of card: URL, limits: Limits = Limits()) async -> CardReport {
        CardReport(of: card, limits: limits)
    }

    private init(of card: URL, limits: Limits) {
        let paths = RelativePaths(to: card)
        var uses: [String: Use] = [:]
        for file in CardScanner.list(volume: card).groups.values.joined() {
            guard let path = paths.path(of: file.url) else { continue }
            uses[path] = CardScanner.isSideFile(file.ext) ? .side : .shot
        }

        var folders: [String: [File]] = ["": []]
        var unreadable: [String] = []
        var total = 0
        var reachedLimit = false
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey]
        let walker = FileManager.default.enumerator(at: card, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) { url, _ in
            unreadable.append(paths.path(of: url) ?? "")
            return true
        }
        while let url = walker?.nextObject() as? URL {
            guard let path = paths.path(of: url) else { continue }
            guard let values = try? url.resourceValues(forKeys: keys) else {
                unreadable.append(path)
                continue
            }
            if values.isDirectory == true {
                folders[path] = folders[path] ?? []
            } else if values.isRegularFile == true {
                guard total < limits.files else {
                    reachedLimit = true
                    break
                }
                total += 1
                let file = File(name: url.lastPathComponent, size: Int64(values.fileSize ?? 0), use: uses[path] ?? .left)
                folders[(path as NSString).deletingLastPathComponent, default: []].append(file)
            }
        }

        var lines = ["Takeup card report", "Takeup \(AboutSettings.version) on \(Device.system) \(Self.systemVersion)", "Card: \(Self.volume(of: card))", ""]
        let all = folders.values.joined()
        lines.append("\(Self.count(total, "file")) in \(Self.count(folders.count - 1, "folder")), \(Self.size(all))")
        if reachedLimit { lines.append("There are more files than that; the rest weren't looked at.") }
        for use in Use.allCases {
            let files = all.filter { $0.use == use }
            lines.append("  \(Self.explanation(of: use)): \(files.count), \(Self.size(files))")
        }
        if !unreadable.isEmpty {
            lines.append("Couldn't read \(unreadable.count): \(unreadable.prefix(10).map { $0.isEmpty ? "the card's top folder" : $0 }.joined(separator: ", "))")
        }

        lines += ["", "By extension"]
        for (kind, files) in Self.byKind(all) {
            lines.append("  \(kind.title) (\(kind.use.rawValue)): \(files.count), \(Self.size(files))")
        }

        lines += ["", "Folders"]
        let names = folders.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        for name in names.prefix(limits.folders) {
            let files = (folders[name] ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            if name.isEmpty, files.isEmpty { continue }
            lines.append("\(name)/ (\(Self.count(files.count, "file")), \(Self.size(files)))")
            if files.count <= limits.filesPerFolder {
                lines += files.map(Self.line)
            } else {
                for (kind, files) in Self.byKind(files) {
                    lines += files.prefix(limits.ofEachKind).map(Self.line)
                    let rest = files.dropFirst(limits.ofEachKind)
                    if !rest.isEmpty { lines.append("  … and \(rest.count) more \(kind.title) to \(rest.last!.name), \(Self.size(rest)) (\(kind.use.rawValue))") }
                }
            }
        }
        if names.count > limits.folders { lines.append("… and \(names.count - limits.folders) more folders") }
        text = lines.joined(separator: "\n") + "\n"
    }

    /// The commonest first.
    private static func byKind(_ files: some Sequence<File>) -> [(Kind, [File])] {
        Dictionary(grouping: files, by: \.kind)
            .map { ($0.key, $0.value) }
            .sorted { ($1.1.count, $0.0.title) < ($0.1.count, $1.0.title) }
    }

    private static func line(_ file: File) -> String { "  \(file.name)  \(bytes(file.size))  \(file.use.rawValue)" }

    private static func size(_ files: some Sequence<File>) -> String { bytes(files.reduce(0) { $0 + $1.size }) }

    private static func count(_ number: Int, _ noun: String) -> String { "\(number) \(noun)\(number == 1 ? "" : "s")" }

    private static func bytes(_ count: Int64) -> String {
        count.formatted(.byteCount(style: .file, spellsOutZero: false).locale(Locale(identifier: "en_US")))
    }

    private static func explanation(of use: Use) -> String {
        switch use {
        case .shot: "import (photos and videos)"
        case .side: "side file (imported with its shot)"
        case .left: "leave (stays on the card)"
        }
    }

    private static func volume(of card: URL) -> String {
        let values = try? card.resourceValues(forKeys: [.volumeLocalizedFormatDescriptionKey, .volumeTypeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey])
        return [
            values?.volumeLocalizedFormatDescription ?? values?.volumeTypeName ?? "unknown file system",
            values?.volumeTotalCapacity.map { "\(bytes(Int64($0))) in all" },
            values?.volumeAvailableCapacity.map { "\(bytes(Int64($0))) free" },
        ].compactMap(\.self).joined(separator: ", ")
    }

    private static var systemVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    /// Paths from the card's top, however the file system spells the card's own path: a listing of
    /// `/tmp/card` can give `/private/tmp/card/…`.
    private struct RelativePaths {
        private let tops: [String]

        init(to card: URL) {
            let canonical = (try? card.resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath
            tops = [card.path(percentEncoded: false), canonical].compactMap(\.self).map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        }

        /// Nil for anything not on the card.
        func path(of url: URL) -> String? {
            var path = url.path(percentEncoded: false)
            while path.hasSuffix("/") { path.removeLast() }
            return tops.first { path.hasPrefix($0) }.map { String(path.dropFirst($0.count)) }
        }
    }
}

/// Sharing a card's report, made only once the person has chosen where to send it.
nonisolated struct SharedCardReport: Transferable {
    let card: URL

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .plainText) { Data(await CardReport.make(of: $0.card).text.utf8) }
            .suggestedFileName("Takeup Card Report.txt")
    }
}
