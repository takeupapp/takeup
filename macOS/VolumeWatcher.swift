import AppKit
import OSLog

@Observable
final class VolumeWatcher {
    private(set) var cards: [URL] = []
    /// Camera cards this mode leaves alone: test cards outside Test Mode, real ones inside it.
    /// Always empty without `TEST_MODE`.
    private(set) var otherModeCards: [URL] = []
    /// A card inserted while the app is running, so the window can switch to it. Each insertion
    /// is distinct: the same card inserted again has the same URL, which alone wouldn't register
    /// as a change.
    struct Insertion: Equatable {
        let id = UUID()
        let card: URL
    }

    private(set) var lastInserted: Insertion?
    /// Counts volumes mounted, unmounted and renamed, cards or not, as the NAS's share is one too.
    private(set) var mountChanges = 0

    private var renames = VolumeRenames()

    private var observers: [NSObjectProtocol] = []

    private static let log = Logger(category: "volumes")

    init() {
        refresh()
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] note in
            let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            MainActor.assumeIsolated {
                if let url { self?.renames.mounted(url) }
                self?.refresh()
                self?.mountChanges += 1
                if let url, self?.cards.contains(where: { $0.isSameCard(as: url) }) == true { self?.lastInserted = Insertion(card: url) }
            }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didRenameVolumeNotification, object: nil, queue: .main) { [weak self] note in
            let old = note.userInfo?[NSWorkspace.oldVolumeURLUserInfoKey] as? URL
            let new = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            MainActor.assumeIsolated {
                guard let self, let old, let new else { return }
                Self.log.debug("\(old.lastPathComponent, privacy: .public) renamed to \(new.lastPathComponent, privacy: .public)")
                self.renames.renamed(from: old, to: new)
                Task { await self.refresh(awaiting: new) }
            }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] note in
            let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            MainActor.assumeIsolated {
                if let url { self?.renames.unmounted(url) }
                self?.refresh()
                self?.mountChanges += 1
            }
        })
    }

    /// Where a card, or a folder on one or on any other drive, is now.
    func whereabouts(of source: URL) -> VolumeRenames.Whereabouts {
        renames.whereabouts(of: source, mounted: Volume.current().map(\.url))
    }

    /// The rename notification arrives before the mounted-volume list catches up: for ~0.1 s
    /// (measured on macOS 26 with an exFAT card) the card is listed under neither name, and
    /// nothing else is posted once it reappears.
    private func refresh(awaiting url: URL) async {
        for _ in 0..<20 {
            refresh()
            if Volume.current().contains(where: { $0.isLocal && $0.url.isSameCard(as: url) && $0.url.fileExists }) {
                // It may have turned up since.
                refresh()
                mountChanges += 1
                return
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    func refresh() {
        let cameraCards = Self.cameraCards(among: Volume.current())
        let found = cameraCards.filter(Sandbox.allows)
        let others = SampleShots.isOn ? [] : cameraCards.filter { !Sandbox.allows($0) }
        if others != otherModeCards { otherModeCards = others }
        guard found != cards else { return }
        Self.log.debug("Cards: \(found.map(\.lastPathComponent).joined(separator: ", "), privacy: .public)")
        cards = found
    }

    /// Network shares aren't looked at, as one whose server has gone can take many seconds to answer.
    static func cameraCards(among volumes: [Volume], isCameraCard: (URL) -> Bool = CardScanner.isCameraCard) -> [URL] {
        volumes.filter { $0.isLocal && (!$0.isHidden || Sandbox.holds($0.url)) && $0.url.path(percentEncoded: false) != "/" && isCameraCard($0.url) }.map(\.url)
    }
}

nonisolated struct Volume {
    let url: URL
    let isLocal: Bool
    /// Not shown in Finder.
    let isHidden: Bool

    /// Asked of the system's own table, without waiting on any server; see `SMBMount.current()`.
    static func current() -> [Volume] {
        var table: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&table, MNT_NOWAIT)
        defer { free(table) }
        guard let table, count > 0 else { return [] }
        return UnsafeBufferPointer(start: table, count: Int(count)).map { mount in
            let path = withUnsafeBytes(of: mount.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            return Volume(url: URL(filePath: path, directoryHint: .isDirectory),
                          isLocal: mount.f_flags & UInt32(MNT_LOCAL) != 0,
                          isHidden: mount.f_flags & UInt32(MNT_DONTBROWSE) != 0)
        }
    }
}

/// Where cards and other drives renamed while mounted went. One is forgotten once it's gone, or
/// another has its old name.
struct VolumeRenames {
    enum Whereabouts: Equatable {
        case there
        case ejected
        /// Renamed, but not yet listed under its new name.
        case renaming
        case renamed(URL)
    }

    private var renames: [(old: URL, new: URL)] = []

    mutating func renamed(from old: URL, to new: URL) {
        renames.removeAll { $0.old.isSameCard(as: old) || $0.old.isSameCard(as: new) }
        renames.append((old, new))
    }

    mutating func mounted(_ volume: URL) {
        renames.removeAll { $0.old.isSameCard(as: volume) }
    }

    mutating func unmounted(_ volume: URL) {
        renames.removeAll { $0.new.isSameCard(as: volume) }
    }

    /// Where `source` is, with `mounted` there now.
    func whereabouts(of source: URL, mounted: [URL]) -> Whereabouts {
        // Everything is on the startup disk's volume.
        if mounted.contains(where: { $0.path(percentEncoded: false) != "/" && source.isOnVolume($0) }) { return .there }
        guard let rename = renames.first(where: { source.isOnVolume($0.old) }) else { return .ejected }
        guard let volume = mounted.first(where: { $0.isSameCard(as: rename.new) }) else { return .renaming }
        return .renamed(source.isSameCard(as: rename.old) ? volume : volume.appending(path: source.path(within: rename.old), directoryHint: .isDirectory))
    }
}
