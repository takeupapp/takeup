// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(macOS)
import DiskArbitration
import IOKit.storage
#endif
import Foundation

/// A folder chosen for imports, with enough about where it is to know it again: after a relaunch,
/// plugged in at another path, and apart from another drive of the same name.
nonisolated struct FolderPlace: Codable, Equatable, Sendable {
    enum Storage: String, Codable, Sendable {
        /// Another drive than this device's own.
        case drive
        /// A server's share, mounted by the user.
        case network
        /// This device's own storage, or a disk image's, which may be a file on it.
        case device
        /// Kept in step with a cloud service by its app; see `CloudService`.
        case cloud
    }

    /// What `name` is the name of.
    enum Named: String, Codable, Sendable {
        case drive, folder, service
    }

    let bookmark: Data
    /// Relative to the volume it's on.
    let path: String
    /// Identifies the volume it's on, unless `marker` does.
    let volume: String?
    /// What `markerName` in the folder holds, on a drive the system gives nothing to tell by.
    let marker: String?
    let storage: Storage
    let service: CloudService?
    /// What the UI calls it, e.g. "Samsung T7", "Dropbox" or "Imports".
    let name: String
    let named: Named
    /// Where it is, for a summary, e.g. `Samsung T7/Photos`.
    let place: String

    /// Names the place, the same each time it's chosen; see `Destination.key(testMode:)`.
    var key: String { "folder://\(volume ?? "")/\(marker ?? "")/\(path)" }

    /// Copies there are on this device, or only known to be.
    var copiesStayHere: Bool { storage == .device || storage == .cloud }

    static let markerName = ".takeup-folder"

    /// iPadOS keeps every drive's folder on one volume of its own, so the volume tells no drive
    /// from another there.
    #if os(iOS)
    static let trustsVolumes = false
    #else
    static let trustsVolumes = true
    #endif

    /// Why a folder can't be chosen, or imported to.
    enum Refusal: LocalizedError, Equatable {
        case onCard
        case holdsCard
        case insideTakeup
        case aroundTakeup
        case unreadable(String)
        case unmarkable

        var errorDescription: String? {
            switch self {
            case .onCard: "This folder is on a camera card. Choose one on another drive, so your shots end up in two places."
            case .holdsCard: "The card that's open is inside this folder. Choose a folder somewhere else."
            case .insideTakeup: "Takeup keeps its own files in this folder. Choose another."
            case .aroundTakeup: "Takeup's own files are inside this folder. Choose a folder within it, or make a new one."
            case .unreadable(let reason): "Takeup can't open this folder: \(reason)"
            case .unmarkable: "Takeup can't write to this folder, so it can't be used for imports. Check that the drive isn't locked or read-only."
            }
        }
    }

    /// The folder at `url`, as picked by the user, for which this device must have access now.
    /// `card` is the card open, if any.
    init(choosing url: URL, card: URL?, trustsVolumes: Bool = Self.trustsVolumes, storage: (URL) -> Storage = { Self.storage(of: $0) }) throws {
        // A link would be followed afresh each time, to wherever it then led.
        let url = URL(filePath: url.resolvingSymlinksInPath().path(percentEncoded: false), directoryHint: .isDirectory)
        if let refusal = Self.refusal(for: url, card: card) { throw refusal }
        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: [.isDirectoryKey, .isUbiquitousItemKey, .volumeURLKey, .localizedNameKey, .volumeNameKey])
            _ = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        } catch {
            throw Refusal.unreadable(error.localizedDescription)
        }
        guard values.isDirectory == true else { throw Refusal.unreadable("It isn't a folder.") }

        let found = Self.cloud(at: url)
        service = found?.service
        self.storage = storage(url)
        let volumeID = Self.volumeID(of: url)
        // A disk image can be taken for another just as a drive can.
        let comesAndGoes = self.storage == .drive || self.storage == .device && Drive(of: url) != Drive.own
        if self.storage == .drive && !trustsVolumes || comesAndGoes && volumeID == nil {
            guard let marker = Self.marker(in: url) ?? Self.mark(url) else { throw Refusal.unmarkable }
            self.marker = marker
            volume = nil
        } else {
            marker = nil
            volume = volumeID
        }

        path = (Drive.pathOnDrive(of: url) ?? Self.path(of: url, on: values.volume)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        let folder = Self.isOnMyDevice(url) ? "On My \(Device.name)" : values.localizedName ?? url.lastPathComponent
        if let found, let service = found.service.name {
            name = service
            named = .service
            place = NASPath.join(service, found.inside)
        } else if self.storage == .drive, let drive = Self.driveName(of: url, values: values, isRoot: path.isEmpty) {
            name = drive
            named = .drive
            place = NASPath.join(drive, path)
        } else {
            name = folder
            named = .folder
            let home = URL.homeDirectory
            place = url.isInside(home) && !home.isInside(url) ? url.path(within: home).trimmingCharacters(in: CharacterSet(charactersIn: "/")) : folder
        }
    }

    /// In full where the volume's own path isn't part of the folder's, as with `/System/Volumes/Data`:
    /// folders with the same name must never be taken for each other.
    private static func path(of url: URL, on volume: URL?) -> String {
        let parts = url.standardizedFileURL.pathComponents
        guard let base = volume?.standardizedFileURL.pathComponents, parts.starts(with: base) else { return parts.joined(separator: "/") }
        return parts.dropFirst(base.count).joined(separator: "/")
    }

    /// Files' "On My iPad" itself, which the system names only as its folder is on the disk.
    private static func isOnMyDevice(_ url: URL) -> Bool { url.lastPathComponent == "File Provider Storage" }

    private static func driveName(of url: URL, values: URLResourceValues, isRoot: Bool) -> String? {
        #if os(iOS)
        // The volume's is `LiveFiles`, so only a drive's own folder gives its name.
        isRoot ? values.localizedName : nil
        #else
        values.volumeName
        #endif
    }

    // MARK: Knowing it again

    /// Whether `url` is this folder, there to be used now, rather than one like it: another drive
    /// mounted in its place, a folder left where a drive was, or the folder thrown away.
    func isAt(_ url: URL) -> Bool {
        var url = url
        url.removeAllCachedResourceValues()
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return false }
        let parts = url.pathComponents
        guard !parts.contains(".Trash"), !parts.contains(".Trashes") else { return false }
        if let marker { return Self.marker(in: url) == marker }
        return Self.isSameVolume(Self.volumeID(of: url), volume)
    }

    /// Finder's sidebar mounts a share by another of its server's names than Connect to Server does.
    static func isSameVolume(_ a: String?, _ b: String?) -> Bool {
        func share(_ id: String?) -> (server: SMBMount.Server, name: String)? {
            guard let id, id.hasPrefix("//"), let url = URL(string: "smb:\(id)"), let server = SMBMount.Server(url),
                  url.query() == nil, url.fragment() == nil
            else { return nil }
            return (server, url.path(percentEncoded: false).trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        }
        if a == b { return true }
        guard let a = share(a), let b = share(b) else { return false }
        return a == b && !a.name.isEmpty
    }

    /// The volume's own ID, or for one on a server, where it was mounted from.
    static func volumeID(of url: URL) -> String? {
        guard let values = try? url.freshValues(forKeys: [.volumeUUIDStringKey, .volumeIsLocalKey]) else { return nil }
        if values.volumeIsLocal == false, let source = FileSystem(at: url)?.source {
            // `//anna@nas.local/Photos`: the same place whoever signs in.
            return source.lowercased().replacing(/^\/\/[^\/@]*@/, with: "//")
        }
        return values.volumeUUIDString
    }

    private static func marker(in folder: URL) -> String? {
        guard let data = try? Data(contentsOf: folder.appending(path: markerName)), let text = String(data: data, encoding: .utf8) else { return nil }
        return UUID(uuidString: text.trimmingCharacters(in: .whitespacesAndNewlines))?.uuidString
    }

    private static func mark(_ folder: URL) -> String? {
        let id = UUID().uuidString
        guard (try? Data(id.utf8).write(to: folder.appending(path: markerName), options: .withoutOverwriting)) != nil else { return nil }
        return id
    }

    // MARK: What it is

    private static func cloud(at url: URL) -> (service: CloudService, inside: String)? {
        let isUbiquitous = (try? url.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true || FileManager.default.isUbiquitousItem(at: url)
        return CloudService.find(in: url.path(percentEncoded: false), home: URL.homeDirectory.path(percentEncoded: false), isUbiquitous: isUbiquitous)
    }

    /// Asked again before erasing, as a folder can become a synced one.
    static func storage(of url: URL) -> Storage {
        if cloud(at: url) != nil { return .cloud }
        #if os(iOS)
        let path = url.path(percentEncoded: false)
        guard path.contains("/LiveFiles/") else { return .device }
        return path.contains("/com.apple.filesystems.smbclientd/") ? .network : .drive
        #else
        let values = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsInternalKey])
        // Cloud services' drives made by an app on this Mac, some posing as a server's.
        if let system = FileSystem(at: url), system.type.contains("fuse") || system.source.contains("fuse") || system.source.contains("localhost") || system.source.contains("127.0.0.1") {
            return .cloud
        }
        if values?.volumeIsLocal == false { return .network }
        return Drive(of: url) == Drive.own || values?.volumeIsInternal == true || FileSystem(at: url)?.isDiskImage == true ? .device : .drive
        #endif
    }

    // MARK: Where it mustn't be

    static func refusal(for folder: URL, card: URL?) -> Refusal? {
        let support = AppPaths.support
        // Sample shots' folder is deleted whenever they're left, and at launch.
        if folder.isInside(support) || folder.isInside(SampleShots.folder) { return .insideTakeup }
        if support.isInside(folder) { return .aroundTakeup }
        if let card {
            if card.isInside(folder), !folder.isInside(card) { return .holdsCard }
            if folder.isInside(card) || Drive.areSame(folder, card) { return .onCard }
        }
        // With no card open, one is known by its DCIM folder.
        if Drive(of: folder) != Drive.own, sequence(first: folder, next: Drive.parent).contains(where: CardScanner.isCameraCard) { return .onCard }
        return nil
    }
}

/// The drive a file is on, for telling a card from where its shots are copied.
nonisolated struct Drive: Equatable, Sendable {
    private let id: String

    static let own = Drive(of: AppPaths.support)

    init?(of url: URL) {
        if let folder = Self.folderOnLiveFiles(url) {
            id = folder.id
            return
        }
        var info = stat()
        guard stat(url.path(percentEncoded: false), &info) == 0 else { return nil }
        id = "\(info.st_dev)"
    }

    /// Whether both are on one drive that isn't this device's own.
    static func areSame(_ a: URL, _ b: URL) -> Bool {
        guard let a = Drive(of: a), let b = Drive(of: b) else { return false }
        return a == b && a != Drive.own
    }

    /// The path below the drive's own folder, where iPadOS gives each drive a folder.
    static func pathOnDrive(of url: URL) -> String? { folderOnLiveFiles(url)?.path }

    /// The folder `folder` is in, on the same drive.
    static func parent(_ folder: URL) -> URL? {
        let parent = folder.deletingLastPathComponent().standardizedFileURL
        guard parent.path(percentEncoded: false) != folder.standardizedFileURL.path(percentEncoded: false), Drive(of: parent) == Drive(of: folder) else { return nil }
        return parent
    }

    /// iPadOS keeps drives at `…/LiveFiles/com.apple.filesystems.userfsd/<drive>/`, on one volume.
    private static func folderOnLiveFiles(_ url: URL) -> (id: String, path: String)? {
        let parts = url.path(percentEncoded: false).split(separator: "/")
        guard let index = parts.firstIndex(of: "LiveFiles"), index + 2 < parts.count else { return nil }
        return (parts[...(index + 2)].joined(separator: "/"), parts.dropFirst(index + 3).joined(separator: "/"))
    }
}

/// What a volume is and where it came from, e.g. `exfat` from `/dev/disk4s1`.
nonisolated struct FileSystem {
    let type: String
    let source: String
    /// e.g. `/Volumes/EOS_DIGITAL`.
    let mountPoint: String
    /// `MNT_LOCAL` and the like.
    let flags: UInt32

    init?(at url: URL) {
        var info = statfs()
        guard statfs(url.path(percentEncoded: false), &info) == 0 else { return nil }
        self.init(info)
    }

    private init(_ info: statfs) {
        func text<T>(_ field: T) -> String {
            withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        type = text(info.f_fstypename)
        source = text(info.f_mntfromname)
        mountPoint = text(info.f_mntonname)
        flags = info.f_flags
    }

    #if os(macOS)
    /// Every volume mounted, asked of the system's own table, without waiting on any server.
    static func mounted() -> [FileSystem] {
        var table: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&table, MNT_NOWAIT)
        defer { free(table) }
        guard let table, count > 0 else { return [] }
        return UnsafeBufferPointer(start: table, count: Int(count)).map(FileSystem.init)
    }

    /// Every kind of disk image says it's attached this way, as does a RAM disk.
    var isDiskImage: Bool {
        guard let session = DASessionCreate(nil), let disk = DADiskCreateFromBSDName(nil, session, source),
              let description = DADiskCopyDescription(disk) as? [CFString: Any]
        else { return false }
        return description[kDADiskDescriptionDeviceProtocolKey] as? String == kIOPropertyPhysicalInterconnectTypeVirtual
    }
    #endif
}

nonisolated extension URL {
    /// Whether this is `folder` or somewhere in it, however each was written.
    func isInside(_ folder: URL) -> Bool {
        func parts(_ url: URL) -> [String] {
            let url = url.resolvingSymlinksInPath()
            // `/private/tmp` and `/tmp`: only some ways of resolving links drop the prefix.
            return url.pathComponents.filter { $0 != "/" }.map { $0.lowercased() }.droppingPrivate
        }
        return parts(self).starts(with: parts(folder))
    }
}

private nonisolated extension [String] {
    var droppingPrivate: [String] { first == "private" ? Array(dropFirst()) : self }
}
