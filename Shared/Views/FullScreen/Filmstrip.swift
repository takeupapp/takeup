// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The shots full screen steps through, with the current one held in the middle at full
/// brightness and its neighbours slightly dimmed. Only the thumbnails near the window are built.
struct Filmstrip: View {
    let session: CardSession
    /// The shot full screen shows: the view's own, which it keeps as it fades away once closed,
    /// rather than the session's, which is gone by then and would send the strip back to its start.
    let current: MediaItem.ID

    #if os(iOS)
    static let height: CGFloat = 72
    #else
    static let height: CGFloat = 62
    #endif
    fileprivate static let spacing: CGFloat = 4

    @State private var position = ScrollPosition()
    @State private var phase: ScrollPhase = .idle
    @State private var places = StripPlaces()
    /// The shots on screen and for half a window beyond either side, which alone have views.
    @State private var nearby: Range<Int> = 0..<0

    var body: some View {
        GeometryReader { geometry in
            let strip = places.strip(of: session.fullScreenShots)
            let layout = strip.layout
            let width = geometry.size.width
            let current = session.fullScreenIndex(of: self.current) ?? 0
            let target = StripTarget(index: current, centre: layout.centre(of: current), width: width)
            let inBurstView = session.openBurst != nil
            // Settings, read once for every thumbnail rather than twice for each on every step.
            let offersPhotos = session.offersPhotos
            let forPhotos = session.forPhotos
            // A scroll view, for the system's own momentum, around content whose every place is
            // worked out here: a lazy stack only estimates the shots it hasn't built, so the scroll
            // view's idea of where a shot is could differ from where it's told to go. Half a window
            // at each end lets the first and last shots reach the middle, so a content offset of x
            // puts the strip's point x in the middle.
            ScrollView(.horizontal) {
                ZStack(alignment: .leading) {
                    ForEach(Self.shown(nearby, around: target.centre, in: layout, width: width).map { (index: $0, shot: strip.shots[$0]) }, id: \.shot.id) { index, shot in
                        let stack = inBurstView ? nil : session.stack(of: shot.id)
                        let route = inBurstView ? session.route(of: shot, forPhotos: forPhotos) : session.tileRoute(of: shot, forPhotos: forPhotos)
                        FilmstripThumb(item: stack?.cover ?? shot,
                                       rejected: stack.map { $0.kept == 0 } ?? (session.bucket(of: shot) == .rejected),
                                       imported: session.tab != .onNAS && session.bucket(of: shot) == .onNAS,
                                       frames: stack?.frames.count,
                                       isForPhotos: offersPhotos && route == .destinationAndPhotos,
                                       isCurrent: index == current)
                            .equatable()
                            .frame(width: layout.widths[index], height: Self.height)
                            .offset(x: width / 2 + layout.starts[index])
                            .onTapGesture { session.pickInFullScreen(shot.id) }
                    }
                }
                .frame(width: layout.length + width, height: Self.height, alignment: .leading)
            }
            .scrollIndicators(.never)
            .scrollPosition($position)
            .scrollTargetBehavior(CentreSnapping(layout: layout))
            .onScrollPhaseChange { _, newPhase, context in
                phase = newPhase
                // A flick ends on a shot's centre, but a step taken while it glided goes elsewhere.
                if newPhase == .idle, let centre = target.centre, abs(context.geometry.contentOffset.x - centre) > 0.5 {
                    withAnimation(Motion.unlessReduced(.snappy(duration: 0.25))) { position.scrollTo(x: centre) }
                }
            }
            .onScrollGeometryChange(for: Range<Int>.self) { geometry in
                let x = geometry.contentOffset.x, width = geometry.containerSize.width
                return layout.indices(from: x - width, to: x + width)
            } action: { _, range in
                nearby = range
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, x in
                // Only the user's scrolling picks the shot; scrolling to follow a step doesn't.
                guard phase == .interacting || phase == .decelerating, let index = layout.index(at: x) else { return }
                let id = strip.shots[index].id
                if id != session.fullScreenID { session.pickInFullScreen(id, animated: false) }
            }
            // The shot's place moves too when one before it turns out a different shape, as a clip
            // does once its video is read, and when the window changes width.
            .onChange(of: target, initial: true) { old, new in
                // Not while the user is scrolling the strip; but while it's still gliding to the last
                // shot, as happens with every step of a held arrow key, it heads for this one instead.
                guard phase != .interacting, phase != .decelerating, let centre = new.centre else { return }
                let animated = old.index != new.index && session.lastStepAnimated
                withAnimation(animated ? Motion.unlessReduced(.snappy(duration: 0.25)) : nil) { position.scrollTo(x: centre) }
            }
            // A new strip for each level, scrolled to the shot from the start: the shot's place can
            // be the same in both lists, so nothing above would see it change.
            .id(session.openBurst)
        }
        .frame(height: Self.height)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { session.layout.filmstrip = $0 }
    }

    /// The shots to build: those the scroll view last reported near its window, and those around
    /// where it's headed, which it hasn't reported yet when it jumps there.
    private static func shown(_ nearby: Range<Int>, around centre: CGFloat?, in layout: FilmstripLayout, width: CGFloat) -> [Int] {
        let nearby = nearby.clamped(to: 0..<layout.count)
        guard let centre else { return Array(nearby) }
        let ahead = layout.indices(from: centre - width, to: centre + width)
        if nearby.overlaps(ahead) || nearby.upperBound == ahead.lowerBound || ahead.upperBound == nearby.lowerBound {
            return Array(min(nearby.lowerBound, ahead.lowerBound)..<max(nearby.upperBound, ahead.upperBound))
        }
        return nearby.lowerBound < ahead.lowerBound ? Array(nearby) + Array(ahead) : Array(ahead) + Array(nearby)
    }

    private struct StripTarget: Equatable {
        let index: Int
        let centre: CGFloat?
        let width: CGFloat
    }
}

/// Where each shot sits along the strip, from the left end of the first to the right end of the last.
nonisolated struct FilmstripLayout: Equatable {
    let widths: [CGFloat]
    /// Each shot's left end, rising.
    let starts: [CGFloat]
    let spacing: CGFloat

    init(widths: [CGFloat], spacing: CGFloat) {
        self.widths = widths
        self.spacing = spacing
        var starts: [CGFloat] = []
        starts.reserveCapacity(widths.count)
        var x: CGFloat = 0
        for width in widths {
            starts.append(x)
            x += width + spacing
        }
        self.starts = starts
    }

    /// Each shot as wide as it is at the strip's height, but no narrower than half that or wider than twice.
    init(aspectRatios: [Double], height: CGFloat, spacing: CGFloat) {
        self.init(widths: aspectRatios.map { height * CGFloat(min(max($0, 0.5), 2)) }, spacing: spacing)
    }

    var count: Int { widths.count }

    var length: CGFloat { (starts.last ?? 0) + (widths.last ?? 0) }

    func centre(of index: Int) -> CGFloat? {
        widths.indices.contains(index) ? starts[index] + widths[index] / 2 : nil
    }

    /// The shot at `x`, each taking half the gap on either side; the first or last beyond the ends.
    func index(at x: CGFloat) -> Int? {
        guard count > 0 else { return nil }
        return max(firstIndex { starts[$0] - spacing / 2 > x } - 1, 0)
    }

    /// The shots any part of which lies between `lower` and `upper`.
    func indices(from lower: CGFloat, to upper: CGFloat) -> Range<Int> {
        let first = firstIndex { starts[$0] + widths[$0] > lower }
        let end = firstIndex { starts[$0] >= upper }
        return first..<max(first, end)
    }

    /// The first index for which `test`, which turns true once and stays so along the strip, holds,
    /// or `count` if none.
    private func firstIndex(where test: (Int) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if test(middle) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

/// The strip's layout, worked out again only when the shots change rather than on every step.
private final class StripPlaces {
    struct Strip {
        var shots: [MediaItem] = []
        var layout = FilmstripLayout(widths: [], spacing: Filmstrip.spacing)
    }

    private var strip = Strip()

    func strip(of shots: [MediaItem]) -> Strip {
        guard shots != strip.shots else {
            // The same shots in a new array: kept, so the next comparison is instant again.
            strip.shots = shots
            return strip
        }
        strip = Strip(shots: shots, layout: FilmstripLayout(aspectRatios: shots.map(\.aspectRatio), height: Filmstrip.height, spacing: Filmstrip.spacing))
        return strip
    }
}

/// Brings the strip to rest with the shot it would stop on centred.
private struct CentreSnapping: ScrollTargetBehavior {
    let layout: FilmstripLayout

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        guard let index = layout.index(at: target.rect.minX), let centre = layout.centre(of: index) else { return }
        target.rect.origin.x = centre
    }
}

/// Compared before its body is asked for, so a step redraws only the two thumbnails it changes.
private struct FilmstripThumb: View, Equatable {
    let item: MediaItem
    let rejected: Bool
    /// Already at the destination, among shots that aren't.
    let imported: Bool
    /// A stack's frame count.
    var frames: Int?
    var isForPhotos = false
    var isCurrent = false

    var body: some View {
        ShotThumbnail(item: item)
            .overlay {
                if rejected {
                    Color.rejectShade.opacity(0.6)
                        .overlay {
                            Image(systemName: "xmark")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(Color.rejectGlyph)
                        }
                } else if imported {
                    Color.black.opacity(0.45)
                        .overlay {
                            Image(systemName: "checkmark")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.white)
                        }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if item.kind == .video {
                    Image(systemName: "play.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                        .padding(4)
                }
            }
            .overlay(alignment: .topTrailing) {
                if isForPhotos {
                    // As on a tile's Photos button when on.
                    PhotosGlyph(isOn: true, size: 11)
                        .frame(width: 20, height: 20)
                        .background(.white, in: Circle())
                        .shadow(color: .black.opacity(0.3), radius: 1.5)
                        .padding(3)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let frames {
                    Label("\(frames)", systemImage: "square.stack.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1.5)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(3)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .overlay {
                if rejected {
                    RoundedRectangle(cornerRadius: 3).strokeBorder(Color.tomato, lineWidth: 1.5)
                }
            }
            .opacity(isCurrent ? 1 : 0.55)
            .contentShape(Rectangle())
    }
}
