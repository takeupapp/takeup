// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Imports under way and past ones, beside the grid so the next card can be sorted meanwhile.
struct ImportsPanel: View {
    /// Whether the panel is open, kept between launches.
    static let isShownKey = "showsImports"

    let importer: Importer
    /// The finished import open in the grid, if any.
    let openJob: ImportRecord.ID?
    /// Says whether the destination in use was there when last looked for.
    var library: NASIndex?
    let open: (ImportRecord) -> Void

    /// The import whose shots left on the card are listed.
    @State private var listingKept: ImportRecord?
    @State private var rescue = ImportRescue()
    @State private var showingTips = false

    private let support = SupportAsk.shared

    var body: some View {
        #if os(macOS)
        ScrollViewReader { scroller in
            list.onChange(of: listed) {
                // The list otherwise keeps its place as rows move between sections, with its first one
                // left under the toolbar. From the bottom, which a short list reaches from its top.
                Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    if let top = importer.history.first?.id ?? importer.pendingJobs.last?.id { scroller.scrollTo(top, anchor: .bottom) }
                }
            }
        }
        #else
        list
        #endif
    }

    #if os(macOS)
    /// What In Progress and the newest of the history show.
    private var listed: [ImportRecord.ID?] {
        [importer.cardAtWork?.job] + InProgressSection.troubled(importer).map(\.id) + importer.pendingJobs.map(\.id) + [importer.history.first?.id]
    }
    #endif

    private var list: some View {
        List {
            if !importer.unreadableImports.isEmpty {
                Section {
                    UnreadableRow(imports: importer.unreadableImports, importer: importer, rescue: rescue)
                        .tile()
                        .panelRow()
                }
            }
            if !importer.keptCopies.isEmpty {
                Section("Didn't Finish") {
                    ForEach(importer.keptCopies) { kept in
                        KeptCopiesRow(kept: kept, importer: importer, rescue: rescue)
                            .tile()
                            .panelRow()
                    }
                }
            }
            if !InProgressSection.isEmpty(importer) {
                InProgressSection(importer: importer, rescue: rescue)
            }
            #if TEST_MODE
            if let cleaner = importer.testCleaner { TestFilesSection(importer: importer, cleaner: cleaner) }
            #endif
            ForEach(days, id: \.day) { day, jobs in
                Section(Self.title(of: day)) {
                    ForEach(jobs) { job in
                        row(job)
                    }
                    if asksForTip(under: jobs, of: day) {
                        SupportAskRow { showingTips = true }
                            .panelRow()
                    }
                }
            }
        }
        #if os(iOS)
        // Each row is its own tile, rather than joined into one rounded box per section. Grouped
        // rather than plain, whose headers stay pinned at the top and sat over the rows scrolling
        // under the bar.
        .listStyle(.grouped)
        .scrollContentBackground(.hidden)
        .scrollEdgeEffectStyle(.soft, for: .top)
        #else
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Color.paper)
        #endif
        .overlay {
            if isEmpty {
                ContentUnavailableView("No Imports Yet", systemImage: "arrow.up.circle", description: Text("Each card you import is listed here."))
            }
        }
        .task { await importer.refreshKeptCopies() }
        #if os(iOS)
        .task(id: support.state.askedUnder) {
            if days.contains(where: { support.asksUnder($0.jobs.map(\.id), of: $0.day) }) { await TipJar.shared.load() }
        }
        .sheet(isPresented: $showingTips) { TipJarSheet() }
        #endif
        .sheet(item: $listingKept) { KeptShotsView(job: $0) }
        .importRescue(rescue, importer: importer)
    }

    private var isEmpty: Bool {
        InProgressSection.isEmpty(importer) && importer.history.isEmpty && importer.unreadableImports.isEmpty && importer.keptCopies.isEmpty
    }

    private func asksForTip(under jobs: [ImportRecord], of day: Date) -> Bool {
        guard support.asksUnder(jobs.map(\.id), of: day) else { return false }
        #if os(iOS)
        // Not offline, say, when there'd be none to show.
        return !TipJar.shared.tips.isEmpty
        #else
        return true
        #endif
    }

    private func row(_ job: ImportRecord) -> some View {
        let bin = importer.rejectBins[job.id]
        let isOpen = job.id == openJob
        // Said under In Progress while its card is erased, or erasing it is in trouble.
        let isInProgress = InProgressSection.erasing(importer).contains { $0.id == job.id }
        return Button { if !isOpen { open(job) } } label: {
            HistoryRow(
                job: job,
                summary: job.summary(rejectsExpire: bin?.expires),
                cardState: isInProgress ? nil : importer.cardState(of: job),
                erasing: isInProgress ? nil : erasingNote(for: job)
            )
        }
        .buttonStyle(TileButtonStyle(isOpen: isOpen))
        .disabled(importer.isBusy)
        .accessibilityAddTraits(isOpen ? .isSelected : [])
        .panelRow()
        .help(bin != nil ? "Show this import's shots and recover its rejects" : "Show this import's shots")
        .contextMenu { menu(for: job, isOpen: isOpen) }
        .accessibilityActions { menu(for: job, isOpen: isOpen) }
    }

    @ViewBuilder
    private func menu(for job: ImportRecord, isOpen: Bool) -> some View {
        Button("Show Shots") { if !isOpen { open(job) } }
        #if os(macOS)
        if let folder = job.folders.first, job.destination?.kind != .photos {
            let destination = job.destination ?? NAS.destination
            let store = NAS.target(for: destination).store
            Button(destination.kind == .smb ? "Show on \(destination.displayName)" : "Show in Finder") {
                Task {
                    guard await store.checkConnected(), let url = store.fileURL(of: folder), NSWorkspace.shared.open(url) else { return NSSound.beep() }
                }
            }
            .disabled(Self.isKnownAway(destination, inUse: NAS.destination, library?.status))
        }
        #endif
        if job.unread != nil || job.eraseReport.map({ !$0.kept.isEmpty || !$0.failed.isEmpty }) == true {
            Button("Show What's Still on the Card") { listingKept = job }
        }
        if job.erasesWhenUploaded { Button("Don't Erase Card") { importer.stopErasing(job) } }
        Button("Remove from History") { rescue.removeFromHistory(job, with: importer) }
            .disabled(!importer.canForget(job))
    }

    /// Why a card waiting to be erased once its import arrived hasn't been yet.
    private func erasingNote(for job: ImportRecord) -> String? {
        guard job.erasesWhenUploaded, case .stopped(let problem) = importer.activity else { return nil }
        return problem.needsUser ? problem.message : problem.title
    }

    /// Without asking the destination itself, which can take many seconds to answer.
    static func isKnownAway(_ destination: Destination, inUse: Destination, _ status: NASIndex.Status?) -> Bool {
        status == .notConnected && NAS.target(for: destination).key == NAS.target(for: inUse).key
    }

    /// The history by the day each import started, newest first.
    private var days: [(day: Date, jobs: [ImportRecord])] {
        let calendar = Calendar.current
        var days: [(day: Date, jobs: [ImportRecord])] = []
        for job in importer.history {
            let day = calendar.startOfDay(for: job.started)
            if days.last?.day == day { days[days.count - 1].jobs.append(job) } else { days.append((day, [job])) }
        }
        return days
    }

    private static func title(of day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        if calendar.isDate(day, equalTo: .now, toGranularity: .year) {
            return day.formatted(.dateTime.weekday(.wide).month(.wide).day())
        }
        return day.formatted(.dateTime.month(.wide).day().year())
    }
}

/// Apart from the history, so the progress it shows changing many times a second doesn't
/// redraw every finished import.
private struct InProgressSection: View {
    let importer: Importer
    let rescue: ImportRescue

    var body: some View {
        Section("In Progress") {
            Group {
                if let work = importer.cardAtWork {
                    VStack(alignment: .leading, spacing: Space.line * 2) {
                        JobRow(title: work.cardName, detail: work.doing, progress: importer.cardWorkProgress)
                        CardStateView(state: work.state)
                            .font(.detail)
                    }
                    .opensStatus(of: work.job, importer)
                }
                // Uploaded, with erasing its card the trouble.
                ForEach(Self.troubled(importer)) { job in
                    EraseTroubleRow(job: job, importer: importer, rescue: rescue)
                        .opensStatus(of: job.id, importer)
                        .contextMenu { menu(for: job) }
                }
                // In the order they're uploaded: oldest first.
                ForEach(importer.pendingJobs.reversed()) { job in
                    PendingRow(job: job, importer: importer, rescue: rescue)
                        .opensStatus(of: job.id, importer)
                        .contextMenu { menu(for: job) }
                }
            }
            // Given outright, as a sidebar's list fades its own while the app isn't in front.
            .foregroundStyle(Color.primary)
        }
    }

    @ViewBuilder
    private func menu(for job: ImportRecord) -> some View {
        RescueButtons(job: job, importer: importer, rescue: rescue)
        if job.erasesWhenUploaded { Button("Don't Erase Card") { importer.stopErasing(job) } }
    }

    /// Finished imports whose card erasing after the upload can't go ahead, but isn't being erased now.
    static func troubled(_ importer: Importer) -> [ImportRecord] {
        importer.history.filter { $0.erasesWhenUploaded && importer.trouble(with: $0.id)?.isErasing == true && importer.cardAtWork?.job != $0.id }
    }

    /// Finished imports whose card this section speaks of.
    static func erasing(_ importer: Importer) -> [ImportRecord] {
        importer.history.filter { job in importer.cardAtWork?.job == job.id || troubled(importer).contains { $0.id == job.id } }
    }

    static func isEmpty(_ importer: Importer) -> Bool {
        importer.cardAtWork == nil && importer.pendingJobs.isEmpty && troubled(importer).isEmpty
    }
}

private extension View {
    /// A tile under In Progress, which opens the status screen on its import wherever it's tapped
    /// but on its own buttons.
    func opensStatus(of job: ImportRecord.ID?, _ importer: Importer) -> some View {
        tile()
            #if os(iOS)
            .hoverEffect(.highlight)
            #endif
            .onTapGesture { importer.openStatus(of: job) }
            .help("Show how the import goes")
            .accessibilityAction(named: "Show How It Goes") { importer.openStatus(of: job) }
            .panelRow()
    }
}

/// A card waiting to be erased after its upload, and why it can't be yet.
private struct EraseTroubleRow: View {
    let job: ImportRecord
    let importer: Importer
    let rescue: ImportRescue

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: Space.line) {
                Text(job.cardName).font(.rowTitle)
                if let state = importer.cardState(of: job) {
                    CardStateView(state: state)
                        .font(.detail)
                }
            }
            .accessibilityElement(children: .combine)
            if let trouble = importer.troubleNote(for: job) {
                TroubleCard(note: trouble, job: job, importer: importer, rescue: rescue)
            }
        }
    }
}

/// An import still uploading: its bar, its card if it still needs it, and why it's stopped, if it has.
private struct PendingRow: View {
    let job: ImportRecord
    let importer: Importer
    let rescue: ImportRescue

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            JobRow(title: job.cardName, shots: job.shots, detail: importer.uploadDetail(of: job), progress: importer.uploadProgress(of: job), notes: notes)
                .accessibilityActions { RescueButtons(job: job, importer: importer, rescue: rescue) }
            if let state = importer.cardState(of: job) {
                CardStateView(state: state)
                    .font(.detail)
            }
            if let trouble = importer.troubleNote(for: job) {
                TroubleCard(note: trouble, job: job, importer: importer, rescue: rescue)
            }
        }
    }

    private var notes: [String] {
        [importer.exportNote(for: [job.id]), job.unreadNote, job.earlierNote, job.notErased?.explanation].compactMap(\.self)
    }
}

/// Why an import isn't uploading, calmly while it carries on by itself, and with the ways out once
/// it's left for the user.
private struct TroubleCard: View {
    let note: TroubleNote
    let job: ImportRecord
    let importer: Importer
    let rescue: ImportRescue

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(note.title).font(.subheadline.weight(.semibold))
                    if let detail = note.detail {
                        Text(detail).font(.detail).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } icon: {
                Image(systemName: note.hasGivenUp ? Symbol.trouble : Symbol.waiting)
                    .foregroundStyle(note.hasGivenUp ? AnyShapeStyle(.marigoldIcon) : AnyShapeStyle(.secondary))
                    .accessibilityHidden(true)
            }
            .accessibilityElement(children: .combine)
            HStack {
                if note.hasGivenUp {
                    // On the label itself, as a list row otherwise tints it like the button.
                    Button { importer.tryAgain(job.id) } label: { Text("Try Again").onAccentLabel() }
                        .buttonStyle(.borderedProminent)
                }
                Menu(note.hasGivenUp ? "Other Options" : "Options") {
                    RescueButtons(job: job, importer: importer, rescue: rescue)
                    if job.erasesWhenUploaded { Button("Don't Erase Card") { importer.stopErasing(job) } }
                }
                .menuStyle(.button)
                .buttonStyle(.bordered)
                .fixedSize()
            }
            .controlSize(.small)
        }
        .padding(Space.icon)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(note.hasGivenUp ? AnyShapeStyle(.marigoldBadge.opacity(0.6)) : AnyShapeStyle(.primary.opacity(0.05)), in: .rect(cornerRadius: Radius.inner))
    }
}

struct JobRow: View {
    let title: String
    var shots: Int?
    let detail: String
    let progress: Double
    /// What else there is to say, such as what's to become of the card.
    var notes: [String] = []

    /// It's listed only while there's more to come.
    private var percent: Int { min(99, progress.wholePercent) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.line * 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.rowTitle)
                Spacer(minLength: Space.icon)
                Text("\(percent)%").foregroundStyle(.secondary).monospacedDigit().fixedSize()
            }
            ProgressView(value: progress)
            Text([detail, shots.map { "\($0) \($0 == 1 ? "shot" : "shots")" }].compactMap(\.self).joined(separator: " · "))
                .font(.detail).foregroundStyle(.secondary).monospacedDigit()
            ForEach(notes, id: \.self) { note in
                Text(note).font(.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement()
        .accessibilityLabel([title, shots.map { "\($0) \($0 == 1 ? "shot" : "shots")" }].compactMap(\.self).joined(separator: ", "))
        .accessibilityValue((["\(percent)%", detail] + notes).joined(separator: ", "))
        .accessibilityAddTraits(.updatesFrequently)
    }
}

private struct HistoryRow: View {
    let job: ImportRecord
    let summary: ImportSummary
    /// While its card waits to be erased.
    let cardState: CardState?
    /// Why the card hasn't been erased yet, if something stops it.
    let erasing: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.icon) {
            Image(systemName: summary.needsAttention ? Symbol.trouble : Symbol.done)
                .foregroundStyle(summary.needsAttention ? .marigoldIcon : .fernIcon)
                .accessibilityLabel(summary.needsAttention ? "Needs attention" : "Done")
            VStack(alignment: .leading, spacing: Space.line) {
                HStack(alignment: .firstTextBaseline) {
                    Text(job.cardName).font(.rowTitle).foregroundStyle(.primary).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(job.started.formatted(date: .omitted, time: .shortened))
                        .font(.detail)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                Text(summary.headline).font(.subheadline).foregroundStyle(.primary)
                if let details = summary.details {
                    Text(details).font(.detail).foregroundStyle(summary.detailsAreUrgent ? .marigold : .secondary)
                        .lineLimit(3)
                }
                if let note = job.earlierNote {
                    Text(job.folders.isEmpty ? note : "\(note), the rest to \((job.destination ?? NAS.destination).phrase)").font(.detail).foregroundStyle(.secondary)
                }
                if let cardState {
                    CardStateView(state: cardState).font(.detail)
                }
                if let erasing {
                    Text(erasing).font(.detail).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Each shot erasing left on a card, with why.
private struct KeptShotsView: View {
    let job: ImportRecord
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let unread = job.unread {
                    Section("Couldn't Be Copied") {
                        ForEach(unread, id: \.self) { Text($0) }
                    }
                }
                if let report = job.eraseReport {
                    if !report.failed.isEmpty {
                        Section("Couldn't Be Deleted") {
                            ForEach(report.failed, id: \.self) { Text($0) }
                        }
                    }
                    if !report.kept.isEmpty {
                        Section("Kept, as Not Confirmed") {
                            ForEach(report.kept, id: \.self) { kept in
                                LabeledContent(kept.shot, value: kept.reason.explanation)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Still on \(job.cardName)")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(width: 520, height: 420)
        #endif
    }
}

private extension KeepReason {
    var explanation: String {
        switch self {
        case .noCopy: "No other copy"
        case .notUploaded: "Not uploaded"
        case .copyMissing: "Copy not found or not readable"
        case .copyDiffers: "Copy is different"
        case .copyOnlineOnly: "Copy is online only"
        case .changedOnCard: "Changed since it was copied"
        case .unreadableOnCard: "Couldn't be read"
        case .unknown: "Kept, as a newer Takeup recorded"
        }
    }
}

/// What a failed import had copied, with the ways to get it out.
private struct KeptCopiesRow: View {
    let kept: KeptCopies
    let importer: Importer
    let rescue: ImportRescue

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(kept.cardName).font(.rowTitle)
                Text("\(kept.files) \(kept.files == 1 ? "file" : "files") copied · \(kept.bytes.formatted(.byteCount(style: .file))) · \(kept.date.formatted(date: .abbreviated, time: .shortened))")
                    .font(.detail).foregroundStyle(.secondary)
                Text("An import didn't finish with these copies. Import the card again to use them, or export them if it can't be read any more.")
                    .font(.detail).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let note = importer.exportNote(for: kept) {
                    Text(note).font(.detail).foregroundStyle(.secondary)
                }
                Group {
                    Button("Export Copies…") { rescue.chooseFolder(for: kept) }
                        .disabled(importer.export != nil)
                    Button("Remove…", role: .destructive) { rescue.removal = .kept(kept) }
                        .disabled(!importer.canRemove(kept))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(.top, 4)
            }
        } icon: {
            Image(systemName: Symbol.trouble).foregroundStyle(.marigoldIcon)
                .accessibilityHidden(true)
        }
    }
}

extension ImportRecord {
    nonisolated var unreadNote: String? {
        guard let unread, !unread.isEmpty else { return nil }
        let one = unread.count == 1
        return "\(unread.count) \(one ? "file is" : "files are") still only on the card, as \(one ? "it" : "they") couldn't be read"
    }
}

private struct UnreadableRow: View {
    let imports: Set<ImportRecord.ID>
    let importer: Importer
    let rescue: ImportRescue

    private var one: Bool { imports.count == 1 }

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(imports.count) \(one ? "import" : "imports") can't be read").font(.rowTitle)
                Text("Takeup can't open its record of \(one ? "this import" : "these imports"), so it can't finish uploading \(one ? "it" : "them"). Any shots copied to this \(Device.name) are kept. If you've used a newer Takeup, update this one.")
                    .font(.detail).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let note = importer.exportNote(for: imports) {
                    Text(note).font(.detail).foregroundStyle(.secondary)
                }
                if !folders.isEmpty {
                    Group {
                        Button("Export Copies…") { rescue.chooseFolder(for: imports) }
                            .disabled(importer.export != nil)
                        #if os(macOS)
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(folders) }
                        #endif
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .padding(.top, 4)
                }
                Button("Remove…", role: .destructive) { rescue.removal = .unreadable(imports) }
                    .disabled(importer.export != nil)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        } icon: {
            Image(systemName: Symbol.trouble).foregroundStyle(.marigoldIcon)
                .accessibilityHidden(true)
        }
    }

    private var folders: [URL] {
        imports.map { ImportRecord.staging.appending(path: $0.uuidString, directoryHint: .isDirectory) }.filter(\.fileExists)
    }
}

/// How strongly a tile stands out from the panel.
enum TileEmphasis {
    case normal, hovered, open
}

extension View {
    /// A rounded tile lighter than the paper it's on, so each row stands apart.
    func tile(_ emphasis: TileEmphasis = .normal) -> some View {
        let tint = switch emphasis {
        case .normal: 0.0
        case .hovered: 0.05
        case .open: 0.12
        }
        // The Mac's sidebar lists cut each text to one line otherwise.
        return lineLimit(nil)
            .padding(Space.tile)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(tint), in: .rect(cornerRadius: Radius.tile))
            .background(.surface, in: .rect(cornerRadius: Radius.tile))
            .modifier(IncreasedContrastBorder(isStrong: emphasis == .open))
            .contentShape(.rect(cornerRadius: Radius.tile))
    }

    /// Lets a tile's own background show, with a little room between tiles.
    func panelRow() -> some View {
        #if os(iOS)
        listRowInsets(EdgeInsets(top: 3, leading: Device.isPhone ? 16 : 10, bottom: 3, trailing: Device.isPhone ? 16 : 10))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        #else
        listRowInsets(EdgeInsets(top: 3, leading: 0, bottom: 3, trailing: 0))
        #endif
    }
}

/// The tiles' faint fills are hard to tell from the panel, and from each other, with Increase Contrast.
private struct IncreasedContrastBorder: ViewModifier {
    let isStrong: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.overlay {
            if contrast == .increased {
                RoundedRectangle(cornerRadius: Radius.tile).strokeBorder(.primary.opacity(isStrong ? 1 : 0.5), lineWidth: isStrong ? 2 : 1)
            }
        }
    }
}

/// A finished import's tile, stronger while pointed at or pressed, and strongest while open.
private struct TileButtonStyle: ButtonStyle {
    let isOpen: Bool

    func makeBody(configuration: Configuration) -> some View {
        TileButton(label: configuration.label, isPressed: configuration.isPressed, isOpen: isOpen)
    }

    private struct TileButton: View {
        let label: Configuration.Label
        let isPressed: Bool
        let isOpen: Bool
        @State private var isHovered = false

        var body: some View {
            label
                .tile(isOpen ? .open : isPressed || isHovered ? .hovered : .normal)
                .onHover { isHovered = $0 }
                .animation(.easeOut(duration: 0.12), value: isPressed || isHovered)
        }
    }
}
