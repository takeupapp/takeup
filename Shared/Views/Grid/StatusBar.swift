// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Along the bottom of the window: the destination, the import, the card and a hint. On the
/// iPhone, `isCompact` gives the one line that matters most, over the tab bar.
struct StatusBar: View {
    let session: CardSession
    let library: NASIndex
    let importer: Importer
    var isCompact = false
    /// Shows imports, where they're a tab rather than a panel.
    var showImports: (() -> Void)?
    /// Shows settings, where they're a tab rather than a sheet.
    var showSettings: (() -> Void)?
    @AppStorage(ImportsPanel.isShownKey) private var showsImports = false

    var body: some View {
        if isCompact { compactBar } else { fullBar }
    }

    @ViewBuilder
    private var compactBar: some View {
        if let link = compactLink {
            Button(action: link.go) { compactLine(isLink: true) }
                .buttonStyle(.plain)
                .accessibilityHint(link.hint)
        } else {
            compactLine(isLink: false)
                .accessibilityElement(children: .combine)
        }
    }

    /// A chevron, as on a list row, marks the line as going somewhere when tapped.
    private func compactLine(isLink: Bool) -> some View {
        HStack(spacing: 10) {
            if case .upload = mostPressing, let status = importer.uploadStatus(showsPercent: false), let card = shownCardState {
                // Two lines rather than lose whether the card can come out.
                ViewThatFits(in: .horizontal) {
                    if case .uploading = importer.activity {
                        HStack(spacing: 10) {
                            compactUploadLabel(status, card).frame(maxWidth: .infinity, alignment: .leading)
                            // Beside the words, which leave out the percentage it shows.
                            ProgressView(value: importer.uploadProgress)
                                .frame(width: 70)
                        }
                    }
                    compactUploadLabel(status, card).frame(maxWidth: .infinity, alignment: .leading)
                    compactUploadLabel(status, card).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if case .upload = mostPressing, case .uploading = importer.activity {
                HStack(spacing: 10) {
                    mostPressingLabel.frame(maxWidth: .infinity, alignment: .leading)
                    ProgressView(value: importer.uploadProgress)
                        .frame(width: 70)
                }
            } else {
                mostPressingLabel
                    .frame(maxWidth: .infinity, alignment: .leading)
                if case .copyAhead = mostPressing, CopyAhead.shared.state == .copying {
                    ProgressView(value: CopyAhead.shared.progress)
                        .frame(width: 70)
                }
            }
            if isLink {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .font(.footnote.weight(.medium))
        .lineLimit(1)
        .padding(.horizontal, 16)
        .contentShape(Rectangle())
    }

    /// Where tapping the compact line goes: only where there's more to see about what it says.
    private var compactLink: (go: () -> Void, hint: String)? {
        switch mostPressing {
        case .upload, .arrived:
            showImports.map { ($0, "Shows imports") }
        case .card(let state) where state.tone == .keep && importer.step == .idle:
            showImports.map { ($0, "Shows imports") }
        case .destination where library.status == .notConnected:
            showSettings.map { ($0, "Shows settings") }
        case .card, .copyAhead, .destination:
            nil
        }
    }

    private enum Subject {
        case upload, card(CardState), arrived, copyAhead, destination
    }

    /// An upload that needs looking at, then a card that has to stay in, then an upload under way,
    /// then everything having arrived, then a card that can come out, then copying ahead, then the
    /// destination.
    private var mostPressing: Subject {
        if importer.uploadStatus(showsPercent: false)?.tone == .attention { return .upload }
        let card = shownCardState
        if let card, card.tone == .keep { return .card(card) }
        if importer.activity != .idle { return .upload }
        if importer.uploadReceipt != nil { return .arrived }
        if let card, card.tone == .safe { return .card(card) }
        if session.source != nil, session.past == nil, copyAheadStatus(showsPercent: false) != nil { return .copyAhead }
        return .destination
    }

    @ViewBuilder
    private var mostPressingLabel: some View {
        switch mostPressing {
        case .upload, .arrived: uploadLabel(showsPercent: false, onGlass: Self.isOnGlass)
        case .card(let state): cardLabel(state)
        case .copyAhead: copyAheadLabel(showsPercent: false)
        case .destination: nasStatus
        }
    }

    /// The upload, and in a few words whether the card can come out, e.g. "Uploading · safe to remove
    /// SANDCARD" or "Stopped before erasing SANDCARD · it can come out". While uploading, the status is
    /// always the plain verb, as `uploadStatus` gives it.
    private func compactUploadLabel(_ status: StatusLine, _ card: CardState) -> some View {
        let isUploading = if case .uploading = importer.activity { true } else { false }
        let name = session.card.map(CardScanner.name(of:)) ?? ""
        var words = isUploading ? card.sentence : card.title
        if !name.isEmpty, status.text.contains(name) { words = words.replacingOccurrences(of: name, with: "it") }
        if !words.hasPrefix(name) || name.isEmpty { words = words.lowercasedFirst }
        // The bar beside it says where to; trouble keeps its own icon.
        return Label {
            Text("\(isUploading ? importer.uploadingTo?.sendingVerb ?? "Uploading" : status.text) · \(words)")
        } icon: {
            if isUploading {
                Image(systemName: card.symbol).foregroundStyle(card.tone.color)
            } else {
                Image(systemName: status.symbol).foregroundStyle(status.tone.color)
            }
        }
        .accessibilityLabel("\(importer.uploadStatus(showsPercent: true)?.text ?? status.text). \(card.spoken)")
    }

    /// Whether the compact line has more to say than that all is well, which is the only time
    /// the iPhone gives it room over the tabs.
    var hasNews: Bool {
        if case .destination = mostPressing { return library.destination.isConfigured && library.status == .notConnected }
        return true
    }

    /// Whether the open card may come out, once that's worth saying: nothing while it hasn't been
    /// imported, where copying ahead says so, and nothing once it's ejected, when it isn't open.
    private var shownCardState: CardState? {
        guard let card = session.card, session.past == nil else { return nil }
        let state = CardState(importer.safety(of: card), cardName: CardScanner.name(of: card))
        return state.tone == .quiet ? nil : state
    }

    private var fullBar: some View {
        HStack(spacing: 14) {
            #if TEST_MODE
            if Sandbox.isTestMode {
                Label("Test Mode", systemImage: "testtube.2").font(.caption.weight(.semibold)).foregroundStyle(.marigoldBadgeText)
                    .padding(.horizontal, 8).padding(.vertical, 1).background(.marigoldBadge, in: Capsule())
                    .help("Data, log and destination are in \(Sandbox.root?.path(percentEncoded: false) ?? "")")
            } else if Sandbox.isOn, !SampleShots.isOn {
                Text("SANDBOX").font(.caption.weight(.bold)).foregroundStyle(.paper)
                    .padding(.horizontal, 6).background(.ink, in: Capsule())
                    .help("Data, log and destination are in \(Sandbox.root?.path(percentEncoded: false) ?? "")")
            }
            #endif
            // Fewer things rather than cut-off ones, down to the one that matters most. While a card
            // is in that an import has dealt with, whether it can come out is among them.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { statusItems(countingShots: true) }
                HStack(spacing: 14) { statusItems(countingShots: false) }
                if showsUploadStatus, let card = shownCardState {
                    HStack(spacing: 14) {
                        if showsImports { cardLabel(card) }
                        uploadStatus
                        if !showsImports { cardLabel(card) }
                    }
                }
                if showsImports, let card = shownCardState {
                    // Imports shows the upload beside it.
                    cardLabel(card)
                    Label {
                        Text(card.title)
                    } icon: {
                        Image(systemName: card.symbol).foregroundStyle(card.tone.color)
                    }
                    .accessibilityLabel(card.spoken)
                } else {
                    mostPressingLabel
                }
            }
            Spacer()
            if session.source != nil { hint }
        }
        .font(.detail)
        .lineLimit(1)
        #if os(iOS)
        // Floating over the grid in glass, as the iPhone's does over its tab bar.
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .glassEffect(in: .capsule)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        #else
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        #endif
    }

    private func cardLabel(_ state: CardState) -> some View {
        CardStateView(state: state, style: Self.isOnGlass ? .onGlass : .inline)
    }

    @ViewBuilder
    private func statusItems(countingShots: Bool) -> some View {
        // With Imports open beside it showing the upload, the card comes first.
        if showsImports, shownCardState != nil {
            cardItems(countingShots: countingShots)
            destinationItems
        } else {
            destinationItems
            cardItems(countingShots: countingShots)
        }
    }

    @ViewBuilder
    private var destinationItems: some View {
        // An upload's status says enough about the destination.
        if showsUploadStatus { uploadStatus } else { nasStatus }
        #if TEST_MODE
        testFilesStatus
        #endif
    }

    @ViewBuilder
    private func cardItems(countingShots: Bool) -> some View {
        if session.source != nil, session.loading == nil, session.past == nil {
            if countingShots {
                Text("\(session.items.count) \(session.items.count == 1 ? "shot" : "shots") on card")
            }
            if let state = shownCardState {
                cardLabel(state)
            } else {
                // The Imports panel has no bar for it, so the percentage stays.
                copyAheadLabel(showsPercent: true)
            }
        }
    }

    /// The iPad's and iPhone's float in glass over the shots.
    private static var isOnGlass: Bool {
        #if os(iOS)
        true
        #else
        false
        #endif
    }

    /// Gives way to the rest where there isn't room for it.
    private var hint: some View {
        ViewThatFits(in: .horizontal) {
            #if os(macOS)
            if session.past == nil {
                let photos = session.offersPhotos ? " · V keep + Photos" : ""
                if session.burst(of: session.focusedID) != nil {
                    Text("X reject · C keep\(photos) · B keep only this in the burst · Space full screen")
                }
                Text("X reject · C keep\(photos) · Space full screen")
            } else {
                Text("Pick rejects to upload them · Space full screen")
            }
            #else
            if session.isPicking, session.past == nil {
                Text("Tap shots to select them, then choose where they go")
                Text("Tap shots to select them")
            } else if session.past != nil {
                Text("Select rejects to upload them")
            }
            // Otherwise `GridTip` says how to cull, until it's been done.
            #endif
            Color.clear.frame(width: 0, height: 0)
        }
        .foregroundStyle(.secondary)
        .layoutPriority(-1)
        #if os(iOS)
        // VoiceOver has actions on each shot instead of these gestures.
        .accessibilityHidden(true)
        #endif
    }

    @ViewBuilder
    private var nasStatus: some View {
        if !library.destination.isConfigured, !NAS.usesSandboxFolder {
            Label("Imports not set up yet", systemImage: "circle.dashed")
        } else if session.isCheckingNAS {
            Label("Looking for shots already \(library.destination.located)", systemImage: "arrow.triangle.2.circlepath")
        } else {
            libraryStatus
        }
    }

    @ViewBuilder
    private var libraryStatus: some View {
        switch library.status {
        case .refreshing:
            Label("Checking what's \(library.destination.located)", systemImage: "arrow.triangle.2.circlepath")
        case .ready:
            Label("\(library.destination.displayName) connected", systemImage: "circle.fill").foregroundStyle(.fern)
        case .notConnected:
            Label("\(library.destination.displayName) not connected", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.marigold)
        case .idle:
            Label(updatedText.map { "\(library.destination.displayName) checked \($0)" } ?? "\(library.destination.displayName) not checked yet", systemImage: "circle")
        }
    }

    private func copyAheadStatus(showsPercent: Bool) -> StatusLine? {
        guard shownCardState == nil else { return nil }
        let copyAhead = CopyAhead.shared
        return CopyAhead.status(of: copyAhead.state, progress: copyAhead.progress, totalBytes: copyAhead.totalBytes, showsPercent: showsPercent)
    }

    @ViewBuilder
    private func copyAheadLabel(showsPercent: Bool) -> some View {
        if let status = copyAheadStatus(showsPercent: showsPercent) {
            Label(status.text, systemImage: status.symbol)
                .foregroundStyle(status.tone.color)
                .help(CopyAhead.shared.state == .outOfRoom
                      ? "Copying ahead stops with \(CopyAhead.freeSpaceFloor.formatted(.byteCount(style: .file))) left free on this \(Device.name). Import copies the rest, if there's room."
                      : "Copied while you sort, so Import doesn't have to wait for the card. Nothing counts as imported until you choose Import.")
        }
    }

    /// Not while the card's state already says it's being erased.
    private var showsUploadStatus: Bool {
        guard importer.uploadStatus(showsPercent: false) != nil else { return false }
        if case .erasing = importer.activity, shownCardState != nil { return false }
        return true
    }

    /// Opens Imports, which has more to say about it. The percentage is left out while Imports is
    /// open, as its bar shows it.
    private var uploadStatus: some View {
        Button { showsImports = true } label: { uploadLabel(showsPercent: !showsImports, onGlass: Self.isOnGlass) }
            .buttonStyle(.plain)
            .help("Show imports")
    }

    @ViewBuilder
    private func uploadLabel(showsPercent: Bool, onGlass: Bool = false) -> some View {
        if let status = importer.uploadStatus(showsPercent: showsPercent) {
            // Over glass, only the icon takes the colour, so the words stay legible.
            Label {
                Text(status.text)
            } icon: {
                Image(systemName: status.symbol).foregroundStyle(status.tone.color)
            }
            .foregroundStyle(onGlass ? AnyShapeStyle(.primary) : AnyShapeStyle(status.tone.color))
            .monospacedDigit()
        }
    }

    #if TEST_MODE
    @ViewBuilder
    private var testFilesStatus: some View {
        if let cleaner = importer.testCleaner, cleaner.state != .idle || !cleaner.reports.isEmpty {
            Button { showsImports = true } label: {
                switch cleaner.state {
                case .removing: Label("Removing test files \(Int(cleaner.progress * 100))%", systemImage: "trash")
                case .waiting: Label("Test files still to be removed", systemImage: "clock")
                case .idle where cleaner.reports.contains { !$0.notes.isEmpty }: Label("Some test files were left", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.marigold)
                case .idle: Label("Test files removed", systemImage: "checkmark.circle")
                }
            }
            .buttonStyle(.plain)
            .help("Show imports")
        }
    }
    #endif

    private var updatedText: String? {
        library.updatedAt?.formatted(.relative(presentation: .named))
    }
}
