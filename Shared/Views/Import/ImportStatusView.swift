// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// How an import goes, shown from the moment Import is confirmed. It can be closed at any point but
/// while it asks something, and opened again from the status bar: see `ImportStatus`.
struct ImportStatusView: View {
    let importer: Importer
    var place = StatusPlace.sheet
    let showImports: () -> Void

    @AppStorage(ImportsPanel.isShownKey) private var showsImports = false
    @State private var confirming = false
    @State private var milestones = ProgressMilestones()
    #if os(macOS)
    @AppStorage(EjectOption.key) private var ejects = EjectOption.default
    #endif

    private static let popoverWidth: CGFloat = 360

    private var status: ImportStatus {
        importer.importStatus ?? ImportStatus(tone: .done, symbol: Symbol.done, title: "Nothing is being imported")
    }

    var body: some View {
        layout
            .interactiveDismissDisabled(importer.step == .choosing)
            .alert(question, isPresented: $confirming) {
                Button("Cancel", role: .cancel) {}
                Button(importer.eraseMode == .now ? "Erase Now" : "Erase When Uploaded", role: .destructive) {
                    importer.finish(importer.eraseMode == .now ? .eraseNow : .eraseWhenUploaded)
                }
            } message: {
                Text(confirmation)
            }
            .onAppear { Announcer.say(status.spoken, .important) }
            .onChange(of: status.title) { Announcer.say(status.spoken, .important) }
            .onChange(of: importer.step) { milestones = ProgressMilestones() }
            .onChange(of: stepProgress) { _, progress in
                if let percent = milestones.reached(progress) {
                    Announcer.say("\(percent)% \(importer.step == .copying ? "copied" : "checked")")
                }
            }
    }

    @ViewBuilder
    private var layout: some View {
        if place == .sheet {
            FittedSheet { content } buttons: { buttons }
                .presentationDragIndicator(importer.step == .choosing ? .hidden : .visible)
        } else {
            VStack(spacing: 0) {
                // With large text, it can be taller than the screen.
                ViewThatFits(in: .vertical) {
                    content
                    ScrollView { content }
                }
                buttons
                    .padding(.horizontal, Space.sheet)
                    .padding(.bottom, Space.sheet)
            }
            .frame(width: Self.popoverWidth)
            .background(Color.paper)
        }
    }

    private var content: some View {
        VStack(spacing: Space.group) {
            heading
            if !status.unread.isEmpty { UnreadNotice(files: status.unread, hasHeading: importer.step != .choosing) }
            if !status.steps.isEmpty {
                VStack(alignment: .leading, spacing: Space.tile) {
                    ForEach(status.steps) { StepRow(step: $0) }
                }
                .sheetTile()
            }
            if !status.others.isEmpty {
                VStack(alignment: .leading, spacing: Space.icon) {
                    ForEach(status.others) { other in
                        LabeledContent(other.cardName, value: other.detail)
                            .monospacedDigit()
                    }
                }
                .font(.callout)
                .sheetTile()
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Space.sheet)
        .padding(.top, Space.sheet + Space.line)
        .padding(.bottom, Space.group)
        .animation(.default, value: status.steps.map(\.state))
    }

    private var heading: some View {
        VStack(spacing: Space.line * 2) {
            Image(systemName: status.symbol)
                .font(.system(size: 44))
                .foregroundStyle(status.tone.color)
                .contentTransition(.symbolEffect(.replace))
                .frame(height: 50)
                .accessibilityHidden(true)
            Text(status.title)
                .font(.sheetTitle)
            if let subtitle = status.subtitle {
                Text(subtitle).foregroundStyle(.secondary)
            }
            if let card = status.card {
                CardStateView(state: card)
                    .font(.callout)
                    .padding(.top, Space.line)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var stepProgress: Double {
        switch importer.step {
        case .copying: importer.copyProgress
        case .cleaning: Double(importer.filesChecked) / Double(max(importer.filesToCheck, 1))
        default: 0
        }
    }

    // MARK: Buttons

    @ViewBuilder
    private var buttons: some View {
        Group {
            switch importer.step {
            case .copying, .cleaning:
                fullWidth("Hide") { importer.hideStatus() }
                    .help("It carries on. Click the status bar to see this again.")
            case .choosing: choices
            case .failed: prominent("OK") { importer.hideStatus() }
            case .idle:
                VStack(spacing: Space.icon) {
                    if status.tone == .trouble, let job = importer.statusJob {
                        prominent("Try Again") {
                            importer.tryAgain(job.id)
                            importer.pickedStatus = job.id
                        }
                        // Sending it elsewhere, exporting its copies and the rest are there.
                        fullWidth("More Options in Imports") {
                            importer.hideStatus()
                            showImports()
                        }
                    } else if place == .bar {
                        if !showsImports {
                            fullWidth("Show All Imports") {
                                importer.hideStatus()
                                showImports()
                            }
                        }
                    } else {
                        prominent("Done") { importer.hideStatus() }
                    }
                }
            }
        }
        .controlSize(.large)
    }

    @ViewBuilder
    private var choices: some View {
        if importer.eraseMode == .never {
            prominent(importer.readsCard ? "Done" : doneTitle) {
                if importer.readsCard { importer.finishReadingCard() } else { importer.finish(.leave) }
            }
            .help("Leaves every shot on the card")
        } else {
            VStack(spacing: Space.icon) {
                Button(role: .destructive) { confirming = true } label: {
                    Text(importer.eraseMode == .now ? "Erase Now…" : "Erase When Uploaded…").frame(maxWidth: .infinity)
                }
                .accessibilityLabel(importer.eraseMode == .now ? "Erase \(importer.cardName) Now" : "Erase \(importer.cardName) When Uploaded")
                .accessibilityHint("Asks you to confirm first. \(eraseHint)")
                .accessibilityInputLabels([importer.eraseMode == .now ? "Erase Now" : "Erase When Uploaded"])
                fullWidth(leaveTitle) { importer.finish(.leave) }
                    .help("Leaves every shot on the card")
            }
        }
    }

    private func prominent(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).frame(maxWidth: .infinity) }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
            .onAccentLabel()
    }

    private func fullWidth(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).frame(maxWidth: .infinity) }
            .buttonStyle(.bordered)
    }

    // MARK: Asking about the card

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

    // iPadOS has no ejecting: the card is simply pulled out.
    #if os(macOS)
    private var leaveTitle: String { ejects ? "Eject Only" : "Leave Card as Is" }
    /// When there's no erasing to turn down.
    private var doneTitle: String { ejects ? "Eject" : "Done" }
    #else
    private var leaveTitle: String { "Leave Card as Is" }
    /// When there's no erasing to turn down.
    private var doneTitle: String { "Done" }
    #endif
}

/// Which files an import went on without.
private struct UnreadNotice: View {
    let files: [String]
    /// Off where the screen's own title says the same.
    let hasHeading: Bool

    private static let shown = 5

    var body: some View {
        let one = files.count == 1
        HStack(alignment: .firstTextBaseline, spacing: Space.icon) {
            if hasHeading {
                Image(systemName: Symbol.trouble)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: Space.line) {
                if hasHeading {
                    Text("\(files.count) \(one ? "file" : "files") couldn't be read, so \(one ? "it's" : "they're") only on the card")
                        .fontWeight(.medium)
                }
                Text(files.prefix(Self.shown).joined(separator: "\n"))
                if files.count > Self.shown { Text("and \(files.count - Self.shown) more, listed in Imports") }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .foregroundStyle(.marigoldBadgeText)
        .padding(Space.tile)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.marigoldBadge, in: .rect(cornerRadius: Radius.tile))
        .accessibilityElement(children: .combine)
    }
}

private struct StepRow: View {
    let step: ImportStep

    @ScaledMetric(relativeTo: .body) private var iconWidth = 20

    private var percent: Int? { step.progress.map { min(99, $0.wholePercent) } }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.icon) {
            Image(systemName: step.state.symbol)
                .foregroundStyle(step.state.tint)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: iconWidth)
            VStack(alignment: .leading, spacing: Space.line * 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(step.title)
                        .fontWeight(step.state == .now ? .medium : .regular)
                        .foregroundStyle(step.state == .toCome ? .secondary : .primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let percent {
                        Text("\(percent)%").foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                if let progress = step.progress { ProgressView(value: progress) }
                if let detail = step.detail {
                    Text(detail).font(.detail).foregroundStyle(.secondary).monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(step.title)
        .accessibilityValue([step.state.spoken, percent.map { "\($0)%" }, step.detail].compactMap(\.self).joined(separator: ", "))
        .accessibilityAddTraits(step.state == .now ? .updatesFrequently : [])
    }
}

private extension ImportStep.State {
    var symbol: String {
        switch self {
        case .done: Symbol.done
        case .now: "circle.dotted.circle"
        case .waiting: Symbol.waiting
        case .trouble: Symbol.trouble
        case .toCome: Symbol.toCome
        }
    }

    var tint: AnyShapeStyle {
        switch self {
        case .done: AnyShapeStyle(.fernIcon)
        case .now: AnyShapeStyle(.tint)
        case .waiting: AnyShapeStyle(.secondary)
        case .trouble: AnyShapeStyle(.marigoldIcon)
        case .toCome: AnyShapeStyle(.tertiary)
        }
    }

    var spoken: String {
        switch self {
        case .done: "Done"
        case .now: "Under way"
        case .waiting: "Waiting"
        case .trouble: "Needs attention"
        case .toCome: "To come"
        }
    }
}

extension ImportStatus.Tone {
    var color: Color {
        switch self {
        case .keep, .trouble: .marigoldIcon
        case .done: .fernIcon
        case .working: .lake
        }
    }
}
