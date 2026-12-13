// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Photos taken in quick succession, as a camera's burst or continuous mode takes them, so the
/// frames can be judged against each other and the best kept.
///
/// Worked out from what the camera wrote: an iPhone names each burst, Canon and Nikon say when
/// they shot in continuous drive, and most cameras date each frame to a fraction of a second.
/// Where it wrote only whole seconds, how many frames fell in them has to do.
nonisolated enum Bursts {
    /// Continuous drive takes 3 to 30 frames a second, so its frames are at most about a third of a
    /// second apart, where pressing the shutter for each one rarely comes in under half a second.
    static let gap: TimeInterval = 0.5
    /// How long a burst can stall, as when the camera stops to empty its buffer, once it has
    /// shown itself to be one; and the most two frames shot in continuous drive can be apart.
    static let stall: TimeInterval = 1
    /// For frames dated in whole seconds, which neighbours up to a second apart could be anything
    /// up to two: a run of them is a burst only at this many frames a second or more, so pressing
    /// the shutter about once a second, as at a portrait session, isn't taken for one.
    static let wholeSecondRate = 2.0
    /// Two frames are as quickly culled one at a time.
    static let minimumFrames = 3

    /// The sort menu's Show Bursts, kept per device.
    static let shownKey = "showsBursts"
    /// The sort menu's Stack Bursts, kept per device.
    static let stackedKey = "stacksBursts"

    /// Each burst's frames in the order they were taken, the bursts oldest first. Only photos dated
    /// by the camera count, as a file's own date is when it was written, not taken; and only frames
    /// in one folder, which a camera fills one at a time. Anything else between two frames ends a burst.
    static func group(_ items: [MediaItem]) -> [[MediaItem]] {
        let folders = Dictionary(grouping: items) { $0.displayFile.url.deletingLastPathComponent() }
        var bursts: [[MediaItem]] = []
        for shots in folders.values {
            var run: [MediaItem] = []
            for shot in shots.sorted(by: takenBefore) {
                if isFrame(shot), joins(shot, run) {
                    run.append(shot)
                    continue
                }
                if isBurst(run) { bursts.append(run) }
                run = isFrame(shot) ? [shot] : []
            }
            if isBurst(run) { bursts.append(run) }
        }
        return bursts.sorted { takenBefore($0[0], $1[0]) }
    }

    private static func isFrame(_ item: MediaItem) -> Bool {
        item.kind == .photo && item.exifDate != nil
    }

    /// Whether `shot` carries on from the last frame of `run`.
    private static func joins(_ shot: MediaItem, _ run: [MediaItem]) -> Bool {
        guard let last = run.last else { return false }
        let apart = shot.captureDate.timeIntervalSince(last.captureDate)
        switch (last.drive, shot.drive) {
        case let (.burst(one)?, .burst(other)?): return one == other
        case (.single?, _), (_, .single?): return false
        case (.continuous?, .continuous?): return apart <= stall
        default: break
        }
        guard isPrecise(last), isPrecise(shot) else { return apart <= 1 }
        return apart <= gap || (run.count >= minimumFrames && apart <= stall)
    }

    private static func isBurst(_ run: [MediaItem]) -> Bool {
        guard run.count >= minimumFrames else { return false }
        if run.allSatisfy(isPrecise) || run.allSatisfy({ $0.drive != nil }) { return true }
        let seconds = run[run.count - 1].captureDate.timeIntervalSince(run[0].captureDate).rounded() + 1
        return Double(run.count) / seconds >= wholeSecondRate
    }

    /// Dated to a fraction of a second.
    private static func isPrecise(_ item: MediaItem) -> Bool { item.exifSubsecond != nil }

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
