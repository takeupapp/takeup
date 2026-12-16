// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Shown from the moment Import is confirmed until the card is dealt with, and then, until it's
/// dismissed, what became of it: see `CardReceipt`.
struct ImportProgressView: View {
    let importer: Importer

    @State private var confirming = false
    @State private var milestones = ProgressMilestones()
    #if os(macOS)
    @AppStorage(EjectOption.key) private var ejects = EjectOption.default
    #endif

    #if os(iOS)
    private static let minHeight: CGFloat = 560
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Copying and the receipt share a medium sheet, so it doesn't jump between them; choosing, with
    /// any files that couldn't be read, and large text take the whole height.
    private var phoneDetent: PresentationDetent {
        importer.step == .choosing || typeSize.isAccessibilitySize ? .large : .medium
    }
    #else
    private static let minHeight: CGFloat = 360
    #endif

    /// Once the card is dealt with, what became of it.
    private var receipt: CardReceipt? { importer.isBusy ? nil : importer.cardReceipt }

    var body: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            if Device.isPhone {
                // The standard iPhone sheet: the buttons float in glass over what's under them.
                ScrollView { content }
                    .scrollBounceBehavior(.basedOnSize)
                    .safeAreaBar(edge: .bottom) {
                        buttons
                            .controlSize(.large)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 8)
                    }
                    .presentationDetents([phoneDetent])
                    // A medium sheet is otherwise glass, which the shots show through behind the words.
                    .presentationBackground(.background)
            } else {
                // It scrolls only where it's taller than the sheet, as with large text.
                ViewThatFits(in: .vertical) {
                    content
                    ScrollView { content }
                }
                .frame(maxHeight: .infinity)
                bar
            }
            #else
            content
                .frame(maxHeight: .infinity)
            bar
            #endif
        }
        // The Mac's sheet grows to fit the explanation. The iPad's keeps the size it opened at,
        // copying, so it starts as tall as the most an import goes on to show.
        .frame(width: Device.isPhone ? nil : 460)
        .frame(minHeight: Device.isPhone ? nil : Self.minHeight)
        .interactiveDismissDisabled(importer.isBusy)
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

    @ViewBuilder
    private var content: some View {
        if let receipt {
            ReceiptContent(receipt: receipt)
        } else {
            status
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

    /// What the bar of the step under way says.
    private var progressDetail: String? {
        switch importer.step {
        case .copying: "\(importer.copiedBytes.formatted(.byteCount(style: .file, spellsOutZero: false))) of \(importer.copyTotal.formatted(.byteCount(style: .file)))"
        case .cleaning: "\(importer.filesChecked) of \(importer.filesToCheck) files checked"
        default: nil
        }
    }

    /// The card's state, once there's anything to say of it.
    private var cardState: CardState? {
        guard let card = importer.choice?.card else { return nil }
        let state = CardState(importer.safety(of: card), cardName: importer.cardName)
        return state.tone == .quiet ? nil : state
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                if case .failed = importer.step {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.marigold)
                        .accessibilityHidden(true)
                        .padding(.bottom, 6)
                }
                Text(title).font(.title2.weight(.semibold))
                if let subtitle {
                    Text(subtitle)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            if let progressDetail {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: stepProgress)
                    Text(progressDetail).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
                .accessibilityElement()
                .accessibilityLabel(title)
                .accessibilityValue("\(stepProgress.formatted(.percent.precision(.fractionLength(0)))), \(progressDetail)")
                .accessibilityAddTraits(.updatesFrequently)
            }

            if importer.step == .choosing, let unread = importer.currentJob?.unread {
                UnreadNotice(files: unread, cardName: importer.cardName)
            }

            switch importer.step {
            case .copying, .choosing, .cleaning: StepList(steps: importer.steps)
            case .failed, .idle: EmptyView()
            }

            if let cardState { CardStateView(state: cardState) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 28)
        .padding(.top, 26)
        .padding(.bottom, 24)
    }

    @ViewBuilder
    private var bar: some View {
        if hasButtons {
            buttons
                .controlSize(.large)
                .padding(20)
                .background(.bar)
        }
    }

    private var hasButtons: Bool {
        switch importer.step {
        case .copying, .cleaning: false
        case .choosing, .failed: true
        case .idle: receipt != nil
        }
    }

    @ViewBuilder
    private var buttons: some View {
        switch importer.step {
        case .copying, .cleaning:
            // The bar above says how far it's got.
            EmptyView()
        case .choosing:
            HStack {
                if importer.eraseMode == .never {
                    Spacer()
                    Button(importer.readsCard ? "Done" : doneTitle) {
                        if importer.readsCard { importer.finishReadingCard() } else { importer.finish(.leave) }
                    }
                        .help("Leaves every shot on the card")
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .onAccentLabel()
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
            if receipt != nil {
                HStack {
                    Spacer()
                    Button { importer.dismissCardReceipt() } label: {
                        Text("Done").frame(minWidth: Device.isPhone ? 200 : 60)
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .onAccentLabel()
                    if Device.isPhone { Spacer() }
                }
            }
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
        case .copying: "Nothing on the card is changed."
        case .choosing where importer.readsCard && importer.eraseMode == .never: "Its shots are uploaded straight from the card."
        case .choosing:
            switch importer.eraseMode {
            case .never: "Nothing on \(importer.cardName) was changed."
            case .afterUpload: "\(importer.cardName) can be erased once every shot on it is \(importer.destination.copiesStayHere ? "copied" : "uploaded") and checked."
            case .now: "\(importer.cardName) can be erased now."
            }
        case .cleaning: "Nothing is deleted before it's compared with its copy."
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

/// The import's steps, without bars: the sheet has one, for the step under way, and the upload's is in Imports.
private struct StepList: View {
    let steps: [ImportStep]

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(steps, id: \.title) { step in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: step.state.symbol)
                        .foregroundStyle(step.state.tint)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    Text(step.title)
                        .fontWeight(step.state == .now ? .semibold : .regular)
                        .foregroundStyle(step.state == .toCome ? .secondary : .primary)
                    if step.state == .behind {
                        Text("in Imports").foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(step.title)
                .accessibilityValue(step.state.spoken)
            }
        }
        .font(.callout)
    }
}

private extension ImportStep.State {
    var symbol: String {
        switch self {
        case .done: "checkmark.circle.fill"
        case .now: "circle.inset.filled"
        case .behind: "arrow.up.circle"
        case .toCome: "circle"
        }
    }

    var tint: AnyShapeStyle {
        switch self {
        case .done: AnyShapeStyle(.fern)
        case .now: AnyShapeStyle(.tint)
        case .behind: AnyShapeStyle(.lake)
        case .toCome: AnyShapeStyle(.tertiary)
        }
    }

    var spoken: String {
        switch self {
        case .done: "Done"
        case .now: "Under way"
        case .behind: "Carries on in Imports"
        case .toCome: "To come"
        }
    }
}

/// What became of the card: whether it can come out, said as firmly either way, then what was done.
private struct ReceiptContent: View {
    let receipt: CardReceipt

    var body: some View {
        VStack(spacing: 18) {
            CardStateView(state: receipt.cardState, style: .hero)
            Text(receipt.detail)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let warning = receipt.unreadWarning {
                VStack(alignment: .leading, spacing: 4) {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .fontWeight(.medium)
                    Text(receipt.unread.prefix(5).joined(separator: "\n"))
                        .padding(.leading, 26)
                        .opacity(0.8)
                    if receipt.unread.count > 5 {
                        Text("and \(receipt.unread.count - 5) more, listed in Imports")
                            .padding(.leading, 26)
                            .opacity(0.8)
                    }
                }
                .font(.callout)
                .foregroundStyle(.marigoldBadgeText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.marigoldBadge, in: .rect(cornerRadius: 10))
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 28)
        .padding(.top, 32)
        .padding(.bottom, 24)
        .onAppear {
            Announcer.say([receipt.cardState.sentence, receipt.detail, receipt.unreadWarning].compactMap(\.self).joined(separator: ". "), .important)
        }
    }
}
