// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.


import SwiftUI

/// The shots full screen steps through, with the current one held in the middle at full
/// brightness and its neighbours slightly dimmed. Only the thumbnails near the window are built.
struct Filmstrip: View {
    let session: CardSession

    #if os(iOS)
    static let height: CGFloat = 72
    #else
    static let height: CGFloat = 62
    #endif
    fileprivate static let spacing: CGFloat = 4

    @State private var position = ScrollPosition()
    @State private var phase: ScrollPhase = .idle
    @State private var places = StripPlaces()

    var body: some View {
        GeometryReader { geometry in
            let strip = places.strip(of: session.fullScreenShots)
            let shots = strip.shots
            let widths = strip.widths
            let starts = strip.starts
            let current = session.fullScreenIndex(of: session.fullScreenID) ?? 0
            let centres = strip.centres
            // A scroll view, for the system's own momentum. Half a window of padding at each end lets
            // the first and last shots reach the middle, so a content offset of x puts the strip's
            // point x in the middle.
            ScrollView(.horizontal) {
                LazyHStack(spacing: Self.spacing) {
                    ForEach(strip.enumerated, id: \.element.id) { index, shot in
                        let inBurstView = session.openBurst != nil
                        let stack = inBurstView ? nil : session.stack(of: shot.id)
                        let route = inBurstView ? session.route(of: shot) : session.tileRoute(of: shot)
                        FilmstripThumb(item: stack?.cover ?? shot,
                                       rejected: stack.map { $0.kept == 0 } ?? (session.bucket(of: shot) == .rejected),
                                       frames: stack?.frames.count,
                                       isForPhotos: session.offersPhotos && route == .destinationAndPhotos)
                            .frame(width: widths[index], height: Self.height)
                            .opacity(index == current ? 1 : 0.55)
                            .onTapGesture { session.showInFullScreen(shot.id) }
                    }
                }
                .padding(.horizontal, geometry.size.width / 2)
            }
            .scrollIndicators(.never)
            .scrollPosition($position)
            .scrollTargetBehavior(CentreSnapping(centres: centres))
            .onScrollPhaseChange { _, newPhase in phase = newPhase }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, x in
                // Only the user's scrolling picks the shot; scrolling to follow a swipe doesn't.
                guard phase == .interacting || phase == .decelerating, !shots.isEmpty else { return }
                let index = starts.lastIndex { $0 - Self.spacing / 2 <= x } ?? 0
                if shots[index].id != session.fullScreenID { session.showInFullScreen(shots[index].id, animated: false) }
            }
            // The shot's place moves too when one before it turns out a different shape, as a clip
            // does once its video is read.
            .onChange(of: StripTarget(index: current, centre: centres.indices.contains(current) ? centres[current] : nil), initial: true) { old, new in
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

    private struct StripTarget: Equatable {
        let index: Int
        let centre: CGFloat?
    }
}

/// Where each shot sits along the strip, worked out again only when the shots change rather than
/// on every step.
private final class StripPlaces {
    struct Strip {
        var shots: [MediaItem] = []
        var widths: [CGFloat] = []
        var starts: [CGFloat] = []
        var centres: [CGFloat] = []
        var enumerated: [(offset: Int, element: MediaItem)] = []
    }

    private var strip = Strip()

    func strip(of shots: [MediaItem]) -> Strip {
        guard shots != strip.shots else {
            // The same shots in a new array: kept, so the next comparison is instant again.
            strip.shots = shots
            return strip
        }
        let widths = shots.map { Filmstrip.height * CGFloat(min(max($0.aspectRatio, 0.5), 2)) }
        var starts: [CGFloat] = []
        var x: CGFloat = 0
        for width in widths {
            starts.append(x)
            x += width + Filmstrip.spacing
        }
        strip = Strip(shots: shots, widths: widths, starts: starts,
                      centres: shots.indices.map { starts[$0] + widths[$0] / 2 },
                      enumerated: Array(shots.enumerated()))
        return strip
    }
}

/// Brings the strip to rest with the shot nearest where it would stop centred.
private struct CentreSnapping: ScrollTargetBehavior {
    let centres: [CGFloat]

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        let x = target.rect.minX
        guard let nearest = centres.min(by: { abs($0 - x) < abs($1 - x) }) else { return }
        target.rect.origin.x = nearest
    }
}

private struct FilmstripThumb: View {
    let item: MediaItem
    let rejected: Bool
    /// A stack's frame count.
    var frames: Int?
    var isForPhotos = false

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
            .contentShape(Rectangle())
    }
}
