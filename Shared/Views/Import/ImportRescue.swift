// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI
import UniformTypeIdentifiers

/// What's being asked about getting an unfinished import's copies somewhere else than it was headed.
@Observable
final class ImportRescue {
    struct Redirect {
        let job: ImportRecord
        let destination: Destination
    }

    /// Imports to give up on.
    enum Removal {
        /// `losesRejects`: its Rejected bin is opened from it.
        case unfinished(ImportRecord, losesRejects: Bool)
        /// From the history, when it's what its rejects are recovered from.
        case finished(ImportRecord)
        case unreadable(Set<ImportRecord.ID>)
        case kept(KeptCopies)
    }

    enum Exporting {
        case imports(Set<ImportRecord.ID>)
        case kept(KeptCopies)
    }

    struct Outcome {
        let title: String
        let message: String
    }

    var redirect: Redirect?
    var removal: Removal?
    var outcome: Outcome?
    /// What a folder is being chosen for.
    private(set) var exporting = Exporting.imports([])
    var isChoosingFolder = false

    func chooseFolder(for imports: Set<ImportRecord.ID>) {
        exporting = .imports(imports)
        isChoosingFolder = true
    }

    func chooseFolder(for kept: KeptCopies) {
        exporting = .kept(kept)
        isChoosingFolder = true
    }

    func confirm(_ redirect: Redirect, with importer: Importer) async {
        do {
            try await importer.redirect(redirect.job.id, to: redirect.destination)
        } catch {
            outcome = Outcome(title: "Couldn't send the import", message: "\(error.localizedDescription) Nothing was changed.")
        }
    }

    /// Asks first only if there are rejects to lose.
    func removeFromHistory(_ job: ImportRecord, with importer: Importer) {
        if RejectedBin.holdsRejects(of: job) { removal = .finished(job) } else { importer.forget(job) }
    }

    func confirm(_ removal: Removal, with importer: Importer) {
        switch removal {
        case .unfinished(let job, _): importer.remove(job.id)
        case .finished(let job): importer.forget(job)
        case .unreadable(let imports): importer.removeUnreadable(imports)
        case .kept(let kept): Task { await importer.remove(kept) }
        }
    }

    func export(to folder: URL, with importer: Importer) async {
        do {
            let exported = switch exporting {
            case .imports(let imports): try await importer.export(imports, to: folder)
            case .kept(let kept): try await importer.export(kept, to: folder)
            }
            outcome = Outcome(exported)
        } catch is CancellationError {
        } catch {
            outcome = Outcome(title: "Couldn't export the copies", message: error.localizedDescription)
        }
    }
}

extension ImportRescue.Outcome {
    init(_ exported: Importer.Exported) {
        func files(_ count: Int) -> String { "\(count) \(count == 1 ? "file" : "files")" }
        let left = exported.total - exported.copied
        if left == 0 {
            self.init(title: "Copies exported", message: "\(files(exported.copied)) \(exported.copied == 1 ? "is" : "are") in \(exported.folder), copied and checked. The copies on this \(Device.name) stay as they were.")
        } else {
            self.init(title: "\(exported.copied) of \(files(exported.total)) exported",
                      message: "\(exported.problem.map { "\($0.hasSuffix(".") ? $0 : $0 + ".") " } ?? "")Nothing on this \(Device.name) was changed. Export to the same folder again to copy the rest.")
        }
    }
}

extension ImportRescue.Redirect {
    var title: String { "Send to \(destination.phrase) instead?" }

    var message: String {
        let old = job.destination ?? destination
        let staged = job.entries.filter { $0.state == .staged }
        let sent = job.entries.count - staged.count
        let size = staged.reduce(0) { $0 + $1.size }.formatted(.byteCount(style: .file))
        var lines = ["\(staged.count) \(staged.count == 1 ? "file" : "files") (\(size)) from \(job.cardName) \(staged.count == 1 ? "goes" : "go") to \(destination.phrase(besides: old)) instead of \(old.phrase(besides: destination))."]
        if sent > 0 {
            lines.append("\(sent) \(sent == 1 ? "file that has" : "files that have") already been sent \(sent == 1 ? "stays" : "stay") where \(sent == 1 ? "it is" : "they are"). If you can't get to \(sent == 1 ? "it" : "them") there, export copies too.")
        }
        if job.erasesWhenUploaded { lines.append("The \(job.eraseStarted == true ? "rest of the " : "")card won't be erased after this import.") }
        return lines.joined(separator: "\n\n")
    }
}

extension ImportRescue.Removal {
    var title: String {
        switch self {
        case .unfinished(let job, _), .finished(let job): "Remove the import from \(job.cardName)?"
        case .unreadable(let imports): imports.count == 1 ? "Remove this import?" : "Remove these imports?"
        case .kept(let kept): "Remove the copies from \(kept.cardName)?"
        }
    }

    var message: String {
        let export = "Export copies first if you still need them."
        switch self {
        case .unfinished(let job, let losesRejects):
            let count = job.stagedCount
            let files = "\(count) \(count == 1 ? "file hasn't" : "files haven't") reached \((job.destination ?? NAS.destination).phrase)"
            var lines = [job.readsCard != nil
                ? "\(files). They're still on \(job.cardName), as they were uploaded straight from it, and stay there."
                : "\(files). Removing the import deletes this \(Device.name)'s copies. \(export)"]
            if job.mayHaveErased {
                lines.append("The card has been erased, so these may be the only copies.")
            } else if job.erasesWhenUploaded {
                lines.append("The card won't be erased.")
            }
            if losesRejects { lines.append("You won't be able to recover its rejects either, and these may be the only copies.") }
            return lines.joined(separator: "\n\n")
        case .finished:
            return "You won't be able to recover its rejects, and these may be the only copies."
        case .unreadable:
            return "This deletes any copies of the shots on this \(Device.name), and they may be the only ones. \(export)"
        case .kept(let kept):
            return "This deletes \(kept.files) \(kept.files == 1 ? "file" : "files") (\(kept.bytes.formatted(.byteCount(style: .file)))) from this \(Device.name). If the card can't be read any more, \(kept.files == 1 ? "it may be the only copy" : "they may be the only copies"). \(export)"
        }
    }
}

/// The ways out for an import with files still to send, for its row and its context menu.
struct RescueButtons: View {
    let job: ImportRecord
    let importer: Importer
    let rescue: ImportRescue

    var body: some View {
        if let destination = importer.alternative(for: job) {
            Button("Send to \(destination.displayName) Instead…") { rescue.redirect = .init(job: job, destination: destination) }
        }
        if job.hasStaged, job.readsCard == nil {
            Button("Export Copies…") { rescue.chooseFolder(for: [job.id]) }
                .disabled(importer.export != nil)
        }
        if importer.canRemove(job) {
            Button("Remove…", role: .destructive) { rescue.removal = .unfinished(job, losesRejects: RejectedBin.holdsRejects(of: job)) }
        }
    }
}

extension View {
    func importRescue(_ rescue: ImportRescue, importer: Importer) -> some View {
        modifier(ImportRescueFlow(rescue: rescue, importer: importer))
    }
}

private struct ImportRescueFlow: ViewModifier {
    @Bindable var rescue: ImportRescue
    let importer: Importer

    func body(content: Content) -> some View {
        content
            .alert(rescue.redirect?.title ?? "", isPresented: Binding(isSet: Bindable(rescue).redirect), presenting: rescue.redirect) { redirect in
                Button("Cancel", role: .cancel) {}
                Button("Send") { Task { await rescue.confirm(redirect, with: importer) } }
                    .keyboardShortcut(.defaultAction)
            } message: { redirect in
                Text(redirect.message)
            }
            .alert(rescue.removal?.title ?? "", isPresented: Binding(isSet: Bindable(rescue).removal), presenting: rescue.removal) { removal in
                Button("Cancel", role: .cancel) {}
                Button("Remove", role: .destructive) { rescue.confirm(removal, with: importer) }
            } message: { removal in
                Text(removal.message)
            }
            .alert(rescue.outcome?.title ?? "", isPresented: Binding(isSet: Bindable(rescue).outcome), presenting: rescue.outcome) { _ in
                Button("OK") {}
            } message: { outcome in
                Text(outcome.message)
            }
            #if os(macOS)
            .onChange(of: rescue.isChoosingFolder) { _, choosing in
                guard choosing else { return }
                Task {
                    let folder = await NSOpenPanel.chooseFolder("Choose the folder to copy into", prompt: "Export")
                    rescue.isChoosingFolder = false
                    if let folder { await rescue.export(to: folder, with: importer) }
                }
            }
            #else
            .fileImporter(isPresented: $rescue.isChoosingFolder, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let folder): Task { await rescue.export(to: folder, with: importer) }
                case .failure(let error): rescue.outcome = .init(title: "Couldn't export the copies", message: error.localizedDescription)
                }
            }
            #endif
    }
}
