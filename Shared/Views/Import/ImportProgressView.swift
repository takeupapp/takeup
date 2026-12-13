// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Shown from the moment Import is confirmed until the card is ejected (or left alone).
struct ImportProgressView: View {
    let importer: Importer

    @State private var confirming = false
    @State private var milestones = ProgressMilestones()
    #if os(macOS)
    @AppStorage(EjectOption.key) private var ejects = EjectOption.default
    #endif

    var body: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            if Device.isPhone {
                // The standard iPhone sheet: the buttons float in glass over what's under them.
                ScrollView { status }
                    .scrollBounceBehavior(.basedOnSize)
                    .safeAreaBar(edge: .bottom) {
                        buttons
                            .controlSize(.large)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 8)
                    }
            } else {
                // With large text, it can be taller than the screen.
                ScrollView { status }
                    .scrollBounceBehavior(.basedOnSize)
                bar
            }
            #else
            status
            bar
            #endif
        }
        // Grows to fit the explanation rather than cutting it off.
        .frame(width: Device.isPhone ? nil : 460)
        .frame(minHeight: Device.isPhone ? nil : 400)
        .interactiveDismissDisabled()
        .alert(question, isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button(importer.eraseMode == .now ? "Erase Now" : "Erase When Uploaded", role: .destructive) {
                importer.finish(importer.eraseMode == .now ? .eraseNow : .eraseWhenUploaded)
            }
        } message: {
            Text(confirmation)
        }
        .onChange(of: importer.step) { _, step in
            guard step != .idle else { return }
            milestones = ProgressMilestones()
            Announcer.say([title, subtitle].compactMap(\.self).joined(separator: ". "), .important)
        }
        .onChange(of: stepProgress) { _, progress in
            if let percent = milestones.reached(progress) {
                Announcer.say("\(percent)% \(importer.step == .copying ? "copied" : "checked")")
            }
        }
    }

    private var stepProgress: Double {
        switch importer.step {
        case .copying: importer.copyProgress
        case .cleaning: cleaningProgress
        default: 0
        }
    }

    private var cleaningProgress: Double { Double(importer.filesChecked) / Double(max(importer.filesToCheck, 1)) }

    private var status: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 34))
                    .foregroundStyle(iconTint)
                    .accessibilityHidden(true)
                    .padding(.bottom, 4)
                Text(title).font(.title2.weight(.semibold))
                if let subtitle {
                    Text(subtitle)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .padding(.top, 26)
            .padding(.horizontal, 28)
            .padding(.bottom, 20)

            VStack(alignment: .leading, spacing: 16) {
                switch importer.step {
                case .copying:
                    ProgressRow(title: importer.readsCard ? "Reading the card" : "Copying to this \(Device.name)", value: importer.copyProgress,
                                detail: "\(importer.copiedBytes.formatted(.byteCount(style: .file, spellsOutZero: false))) of \(importer.copyTotal.formatted(.byteCount(style: .file)))")
                case .choosing, .cleaning:
                    if importer.step == .choosing, let unread = importer.currentJob?.unread { UnreadNotice(files: unread, cardName: importer.cardName) }
                    ProgressRow(title: importer.readsCard ? "Read from the card" : "Copied to this \(Device.name) and checked", value: 1, detail: nil)
                    if importer.step == .cleaning {
                        ProgressRow(title: "Checking the card against its copies",
                                    value: cleaningProgress,
                                    detail: "\(importer.filesChecked) of \(importer.filesToCheck) files")
                    }
                    uploadRow
                default:
                    EmptyView()
                }
            }
            .padding(.horizontal, 28)

            Spacer(minLength: 20)
        }
    }

    @ViewBuilder
    private var uploadRow: some View {
        if let job = importer.currentJob {
            let progress = importer.uploadProgress(of: job)
            ProgressRow(title: job.entries.isEmpty ? "Nothing to upload" : progress >= 1 ? importer.destination.sent : importer.destination.sending,
                        value: progress,
                        detail: progress >= 1 ? nil : importer.eraseMode == .afterUpload || importer.readsCard
                            ? "Carries on in the background. Follow it in Imports."
                            : "Carries on in the background after the card is \(removed). Follow it in Imports.")
        }
    }

    private var bar: some View {
        buttons
            .controlSize(.large)
            .padding(20)
            .background(.bar)
    }

    @ViewBuilder
    private var buttons: some View {
        switch importer.step {
        case .copying, .cleaning:
            HStack {
                Spacer()
                ProgressView().controlSize(.small)
                    // The rows above say how far it's got.
                    .accessibilityHidden(true)
            }
        case .choosing:
            HStack {
                if importer.eraseMode == .never {
                    Spacer()
                    Button(importer.readsCard ? "Done" : doneTitle) { importer.finish(.leave) }
                        .help("Leaves every shot on the card")
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(.onAccent)
                } else {
                    Button(leaveTitle) { importer.finish(.leave) }
                        .help("Leaves every shot on the card")
                    Spacer()
                    Button(importer.eraseMode == .now ? "Erase Now…" : "Erase When Uploaded…", role: .destructive) { confirming = true }
                        .accessibilityLabel(importer.eraseMode == .now ? "Erase \(importer.cardName) Now" : "Erase \(importer.cardName) When Uploaded")
                        .accessibilityHint("Asks you to confirm first. \(eraseHint)")
                        .accessibilityInputLabels([importer.eraseMode == .now ? "Erase Now" : "Erase When Uploaded"])
                }
            }
        case .failed:
            HStack {
                Spacer()
                Button("OK") { importer.dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        case .idle:
            EmptyView()
        }
    }

    private var title: String {
        switch importer.step {
        case .copying where importer.importedShots == 0: "Setting aside rejects"
        case .copying: "Importing \(importer.importedShots) \(importer.importedShots == 1 ? "shot" : "shots")"
        case .choosing where importer.readsCard: importer.currentJob?.unread.map { "Read, except \($0.count) \($0.count == 1 ? "file" : "files")" } ?? "Uploading from \(importer.cardName)"
        case .choosing: importer.currentJob?.unread.map { "Copied, except \($0.count) \($0.count == 1 ? "file" : "files")" } ?? "Copied to this \(Device.name)"
        case .cleaning: "Erasing \(importer.cardName)"
        case .failed: "Something went wrong"
        case .idle: ""
        }
    }

    private var subtitle: String? {
        switch importer.step {
        case .copying where importer.readsCard:
            "Each file is read in full, so its upload can be checked against it. Nothing on the card is changed."
        case .copying:
            "Everything is copied to this \(Device.name) and checked. Nothing on the card is changed."
        case .choosing where importer.readsCard && importer.eraseMode == .never:
            "Leave \(importer.cardName) in until every shot is \(importer.destination.located): they're uploaded straight from it. If it's removed, uploading waits until it's back."
        case .choosing:
            switch importer.eraseMode {
            case .never: "Every shot is still on \(importer.cardName). It stays as it is."
            case .afterUpload: "\(importer.cardName) can be erased once every shot on it is \(importer.destination.copiesStayHere ? "copied" : "uploaded") and checked. Leave it in until then; if it's removed sooner, it isn't erased."
            case .now: onlyCopy.map { "\(importer.cardName) can be erased now. \($0)" } ?? "\(importer.cardName) can be erased now."
            }
        case .cleaning:
            "Shots already \(importer.destination.located), and rejects, are compared in full with their copies before anything is deleted. This can take a while."
        case .failed(let message): message
        default: nil
        }
    }

    private var onlyCopy: String? {
        let count = importer.shotsOnlyHere
        guard count > 0 else { return nil }
        if importer.destination.copiesStayHere { return importer.destination.onlyHereNote }
        return "Until the upload finishes, the only copy of \(count) \(count == 1 ? "shot" : "shots") will be on this \(Device.name)."
    }

    private var eraseHint: String {
        importer.eraseMode == .now ? onlyCopy ?? "" : "Each shot is deleted only after it's confirmed \(importer.destination.located)."
    }

    private var question: String {
        let count = importer.shotsOnCard
        let shots = "\(count) \(count == 1 ? "shot" : "shots")"
        return importer.eraseMode == .now
            ? "Erase \(shots) from \(importer.cardName) now?"
            : "Erase \(shots) from \(importer.cardName) once \(count == 1 ? "it's" : "they're") \(importer.destination.copiesStayHere ? "copied" : "uploaded")?"
    }

    /// What erasing would do, kind of shot by kind of shot.
    private var confirmation: String {
        var lines: [String] = []
        if importer.eraseMode == .now {
            if let onlyCopy { lines.append(onlyCopy) }
        } else {
            lines.append("Each shot is deleted once it's confirmed \(importer.destination.located).")
            if importer.destination.copiesStayHere { lines.append(importer.destination.onlyHereNote) }
        }
        if importer.rejectedShots > 0 {
            lines.append("\(importer.rejectedShots) \(importer.rejectedShots == 1 ? "reject is" : "rejects are") kept only in the Rejected bin on this \(Device.name), for up to \(RejectedBin.keepDays) days.")
        }
        if importer.shotsStaying > 0 {
            lines.append("\(importer.shotsStaying) \(importer.shotsStaying == 1 ? "shot" : "shots") couldn't be found \(importer.destination.located) just now, so \(importer.shotsStaying == 1 ? "it stays" : "they stay") on the card unless confirmed.")
        }
        if let unread = importer.currentJob?.unread {
            lines.append("\(unread.count == 1 ? "The file" : "The \(unread.count) files") that couldn't be copied \(unread.count == 1 ? "stays" : "stay") on the card, with the rest of \(unread.count == 1 ? "its shot" : "their shots").")
        }
        lines.append("Nothing is deleted until its copy is checked. Anything that can't be stays on the card, as do files Takeup doesn't import.")
        return lines.joined(separator: "\n\n")
    }

    private var icon: String {
        switch importer.step {
        case .failed: "exclamationmark.triangle.fill"
        case .choosing where importer.currentJob?.unread != nil: "exclamationmark.triangle.fill"
        case .choosing: "checkmark.circle.fill"
        default: "sdcard.fill"
        }
    }

    private var iconTint: Color {
        switch importer.step {
        case .failed: .marigold
        case .choosing where importer.currentJob?.unread != nil: .marigold
        case .choosing: .fern
        default: .accentColor
        }
    }

    // iPadOS has no ejecting: the card is simply pulled out.
    #if os(macOS)
    private var leaveTitle: String { ejects ? "Eject Only" : "Leave Card as Is" }
    /// When there's no erasing to turn down.
    private var doneTitle: String { ejects ? "Eject" : "Done" }
    private var removed: String { ejects ? "ejected" : "removed" }
    #else
    private var leaveTitle: String { "Leave Card as Is" }
    /// When there's no erasing to turn down.
    private var doneTitle: String { "Done" }
    private var removed: String { "removed" }
    #endif
}

/// Which files an import went on without.
private struct UnreadNotice: View {
    let files: [String]
    let cardName: String

    private static let shown = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(files.count == 1 ? "This file" : "These files") couldn't be copied, as \(cardName) has trouble being read. \(files.count == 1 ? "It's" : "They're") still on it, and won't be erased:")
                .fixedSize(horizontal: false, vertical: true)
            Text(files.prefix(Self.shown).joined(separator: "\n"))
                .foregroundStyle(.secondary)
            if files.count > Self.shown { Text("and \(files.count - Self.shown) more, listed in Imports").foregroundStyle(.secondary) }
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

private struct ProgressRow: View {
    let title: String
    let value: Double
    let detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.body.weight(.medium))
                Spacer()
                if value >= 1 {
                    Image(systemName: "checkmark").foregroundStyle(.fern)
                }
            }
            ProgressView(value: value)
            if let detail {
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue([value >= 1 ? "Done" : value.formatted(.percent.precision(.fractionLength(0))), detail].compactMap(\.self).joined(separator: ", "))
        .accessibilityAddTraits(value >= 1 ? [] : .updatesFrequently)
    }
}
