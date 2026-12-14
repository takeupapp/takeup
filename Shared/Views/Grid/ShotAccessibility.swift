// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// What VoiceOver says of a shot, in the grid and in full screen.
struct SpokenShot {
    let item: MediaItem
    let bucket: Bucket
    var isPast = false
    var alreadyOnNAS: [CardFile] = []
    let destination: Destination
    var isForPhotos = false

    /// e.g. "DSCF0412, photo, HIF and RAF", or "DSC_0107, video, MOV, 14 seconds".
    var name: String {
        var parts = [item.stem, item.kind == .video ? "video" : "photo", Self.formats(of: item.files)]
        if let seconds = item.duration { parts.append(Self.length(seconds)) }
        return parts.joined(separator: ", ")
    }

    /// Where the shot stands.
    var standing: String {
        var parts: [String] = []
        switch bucket {
        case .selected: parts.append(isPast ? "Imported" : "Keeper")
        case .rejected: parts.append("Rejected")
        case .onNAS: parts.append("Already \(destination.located)")
        }
        if bucket != .onNAS, !alreadyOnNAS.isEmpty {
            let present = Self.formats(of: alreadyOnNAS)
            let missing = Self.formats(of: item.files.filter { !alreadyOnNAS.contains($0) })
            parts.append(bucket == .selected
                ? "\(present) already \(destination.located), only \(missing) will import"
                : "\(present) stays \(destination.located)")
        }
        if isForPhotos { parts.append("To be added to Photos") }
        return parts.joined(separator: ", ")
    }

    private static func formats(of files: [CardFile]) -> String {
        var seen: Set<String> = []
        return files.map { $0.ext.uppercased() }.filter { seen.insert($0).inserted }.formatted(.list(type: .and))
    }

    static func length(_ seconds: Double) -> String {
        Duration.seconds(seconds.rounded()).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
    }
}

/// What clicks, touching and holding, and swipes do to a shot, as accessibility actions.
struct ShotActions: ViewModifier {
    let item: MediaItem
    let bucket: Bucket
    let session: CardSession
    let isHighlighted: Bool

    func body(content: Content) -> some View {
        content
            .accessibilityAction {
                #if os(macOS)
                session.highlightOnly(item.id)
                #else
                session.handleClick(on: item.id)
                #endif
            }
            .accessibilityActions {
                if let moveTitle { Button(moveTitle, action: move) }
                if session.past == nil, bucket != .onNAS, session.burst(of: item.id) != nil {
                    BurstButtons(item: item, session: session)
                }
                if let photosTitle { Button(photosTitle, action: togglePhotos) }
                Button("View") {
                    session.isPicking = false
                    session.highlightOnly(item.id)
                    session.toggleFullScreen()
                }
                if bucket != .onNAS {
                    Button(canRemoveHighlight ? "Remove Highlight" : "Highlight", action: toggleHighlight)
                }
            }
    }

    /// The shots an action acts on: every highlighted one if this is among them, as X does.
    private var shots: [MediaItem] {
        // The tile alone needs no search through every shot in the grid.
        guard isHighlighted, session.highlighted.count > 1 else { return [item] }
        let ids = session.highlighted
        return session.displayOrder.filter { ids.contains($0.id) }
    }

    private var moveTitle: String? {
        let shots = shots
        let count = shots.count > 1 ? " \(shots.count) Shots" : ""
        if let past = session.past {
            return bucket == .rejected && past.bin != nil ? "Upload\(count) to \(session.library.destination.displayName)" : nil
        }
        guard bucket != .onNAS else { return nil }
        return session.wouldReject(shots) ? "Reject\(count)" : "Keep\(count)"
    }

    private var photosTitle: String? {
        guard session.offersPhotos, bucket != .onNAS else { return nil }
        let shots = shots.filter { session.route(of: $0) != nil }
        let count = shots.count > 1 ? " \(shots.count) Shots" : ""
        return shots.allSatisfy { session.route(of: $0) == .destinationAndPhotos } ? "Don't Add\(count) to Photos" : "Add\(count) to Photos"
    }

    private func togglePhotos() {
        session.togglePhotos(shots.map(\.id))
    }

    private func move() {
        let shots = shots
        if session.past != nil {
            session.requestRecovery(shots.filter { session.bucket(of: $0) == .rejected })
        } else {
            session.toggleRejected(shots.map(\.id))
        }
    }

    /// On the iPad, the shot last viewed is highlighted too, but shots are only picked out in Select mode.
    private var canRemoveHighlight: Bool {
        #if os(macOS)
        isHighlighted
        #else
        isHighlighted && session.isPicking
        #endif
    }

    private func toggleHighlight() {
        #if os(macOS)
        session.click(item.id, modifiers: .command)
        #else
        if session.isPicking {
            session.togglePicked(item.id)
        } else {
            session.isPicking = true
            session.highlightOnly(item.id)
        }
        #endif
    }
}

/// The shot in full screen as VoiceOver sees it. Its own view, as pulling the photo down redraws the
/// rest many times a second.
struct FullScreenShot: View {
    let session: CardSession
    let item: MediaItem
    let bucket: Bucket
    let alreadyOnNAS: [CardFile]

    @AccessibilityFocusState private var isFocused: Bool
    /// VoiceOver reads the shot itself after an adjustment.
    @State private var isAdjusting = false

    private var spoken: SpokenShot {
        SpokenShot(item: item, bucket: bucket, isPast: session.past != nil, alreadyOnNAS: alreadyOnNAS, destination: session.destination,
                   isForPhotos: session.isForPhotos(item))
    }

    private var description: String {
        let shots = session.fullScreenShots
        let place = session.fullScreenIndex(of: item.id).map { "\($0 + 1) of \(shots.count)" }
        let burst = session.burst(of: item.id).map { "burst, \($0.position) of \($0.count)" }
        return [spoken.name, spoken.standing, burst, item.captureDate.formatted(date: .long, time: .shortened), place]
            .compactMap(\.self).joined(separator: ", ")
    }

    var body: some View {
        Color.clear
            .accessibilityElement()
            .accessibilityLabel("Full screen")
            .accessibilityValue(description)
            .accessibilityIdentifier("full-screen-shot")
            .accessibilityAddTraits(.isImage)
            .accessibilityFocused($isFocused)
            #if os(iOS)
            .accessibilityAdjustableAction { direction in
                isAdjusting = true
                session.moveFocus(direction == .increment ? .right : .left, animated: false)
            }
            .accessibilityAction(.magicTap) { _ = session.togglePlayback() }
            #endif
            .accessibilityActions {
                if let moveTitle { Button(moveTitle) { session.toggleRejected() } }
                if session.past == nil, bucket != .onNAS, session.burst(of: item.id) != nil {
                    Button("Keep Only This in Burst") { session.keepOnlyThis() }
                }
                if session.offersPhotos, bucket != .onNAS {
                    Button(session.isForPhotos(item) ? "Don't Add to Photos" : "Add to Photos") { session.togglePhotos() }
                }
                if item.kind == .video { Button("Play or Pause") { _ = session.togglePlayback() } }
                #if os(macOS)
                Button("Next Shot") { session.moveFocus(.right, animated: false) }
                Button("Previous Shot") { session.moveFocus(.left, animated: false) }
                #endif
                Button("Close") { session.closeFullScreen() }
            }
            .onChange(of: session.fullScreenPresented) { _, presented in
                if presented { isFocused = true }
            }
            .onChange(of: item.id) {
                if !isAdjusting { Announcer.say(description, .normal) }
                isAdjusting = false
            }
    }

    private var moveTitle: String? {
        if session.past != nil {
            return bucket == .rejected && session.past?.bin != nil ? "Upload to \(session.library.destination.displayName)" : nil
        }
        return switch bucket {
        case .selected: "Reject"
        case .rejected: "Keep"
        case .onNAS: nil
        }
    }
}
