import Foundation

/// Photos taken in quick succession, as a camera's burst or continuous mode takes them, so the
/// frames can be judged against each other and the best kept with one key.
///
/// Worked out from the date the camera wrote. EXIF has no standard key for a burst or a frame's
/// place in one, and the cameras that record it do so in their own undocumented maker notes.
nonisolated enum Bursts {
    /// The most two neighbouring frames can be apart. `DateTimeOriginal` is in whole seconds, so
    /// the frames of anything shot at one a second or faster are 0 or 1 s apart; at 2 s, frames a
    /// photographer took one at a time, a moment apart, would join up too.
    static let gap: TimeInterval = 1
    /// Two frames are as quickly culled one at a time, and would mark half a card as bursts.
    static let minimumFrames = 3

    /// The sort menu's Show Bursts, kept per device.
    static let shownKey = "showsBursts"

    /// Each burst's frames in the order they were taken, the bursts oldest first. Only photos dated
    /// by the camera count, as a file's own date is when it was written, not taken; and only frames
    /// in one folder, which a camera fills one at a time. Anything else between two frames ends a burst.
    static func group(_ items: [MediaItem]) -> [[MediaItem]] {
        let folders = Dictionary(grouping: items) { $0.displayFile.url.deletingLastPathComponent() }
        var bursts: [[MediaItem]] = []
        for shots in folders.values {
            var run: [MediaItem] = []
            for shot in shots.sorted(by: takenBefore) {
                if let last = run.last, isFrame(shot), shot.captureDate.timeIntervalSince(last.captureDate) <= gap {
                    run.append(shot)
                    continue
                }
                if run.count >= minimumFrames { bursts.append(run) }
                run = isFrame(shot) ? [shot] : []
            }
            if run.count >= minimumFrames { bursts.append(run) }
        }
        return bursts.sorted { takenBefore($0[0], $1[0]) }
    }

    private static func isFrame(_ item: MediaItem) -> Bool {
        item.kind == .photo && item.exifDate != nil
    }

    /// As `ShotOrder` breaks ties: frames taken in the same second go by their numbers.
    private static func takenBefore(_ a: MediaItem, _ b: MediaItem) -> Bool {
        (a.captureDate, a.stem, a.id) < (b.captureDate, b.stem, b.id)
    }
}

/// Which burst each shot is in, and where.
nonisolated struct BurstIndex: Sendable {
    /// A shot's place in its burst.
    struct Place: Equatable, Sendable {
        /// Every frame, in the order taken.
        let frames: [MediaItem.ID]
        let index: Int

        /// Counted from 1, as said and shown: "3 of 8".
        var position: Int { index + 1 }
        var count: Int { frames.count }
        /// Tells one burst from another.
        var id: MediaItem.ID { frames[0] }
    }

    private let places: [MediaItem.ID: Place]

    init(_ bursts: [[MediaItem]] = []) {
        var places: [MediaItem.ID: Place] = [:]
        for burst in bursts {
            let frames = burst.map(\.id)
            for (index, id) in frames.enumerated() {
                places[id] = Place(frames: frames, index: index)
            }
        }
        self.places = places
    }

    func place(of id: MediaItem.ID?) -> Place? { id.flatMap { places[$0] } }
}
