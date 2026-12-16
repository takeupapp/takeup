// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(iOS)
import StoreKit
#endif
import SwiftUI

extension View {
    /// The sheets, alerts and follow-ups around importing a card and recovering rejects, as both
    /// apps' windows show them.
    func importFlow(_ model: AppModel) -> some View {
        modifier(ImportFlow(model: model))
    }
}

private struct ImportFlow: ViewModifier {
    @Bindable var model: AppModel
    @AppStorage(ImportsPanel.isShownKey) private var showsImports = false

    private var session: CardSession { model.session }
    private var importer: Importer { model.importer }

    func body(content: Content) -> some View {
        content
            .sheet(item: $model.plan) { plan in
                ImportPlanView(plan: plan) { model.confirm(plan) }
                    .fittedSheet()
            }
            // Once the card is dealt with, its receipt stays until it's dismissed or another card is opened.
            .sheet(isPresented: Binding(get: { importer.isBusy || importer.cardReceipt != nil }, set: { if !$0 { importer.dismissCardReceipt() } })) {
                ImportProgressView(importer: importer)
                    .fittedSheet()
            }
            .alert("This \(Device.name) is low on space", isPresented: $model.showingLowSpace) {
                Button("OK") {}
            } message: {
                Text("Takeup stopped copying the card to this \(Device.name) while you sort, to keep \(CopyAhead.freeSpaceFloor.formatted(.byteCount(style: .file))) free. You can still sort and import. Without room to copy the card first, shots are uploaded straight from it, so it has to stay in until they're all uploaded, and can't be erased before then.")
            }
            .onChange(of: CopyAhead.shared.state) { _, state in
                if state == .outOfRoom { model.showingLowSpace = true }
            }
            .alert(
                "Upload \(model.recovering.count) rejected \(model.recovering.count == 1 ? "shot" : "shots") to \(model.library.destination.phrase)?",
                isPresented: Binding(get: { !model.recovering.isEmpty }, set: { if !$0 { model.recovering = [] } })
            ) {
                Button("Cancel", role: .cancel) {}
                Button("Upload") { model.recover(model.recovering) }
                    .keyboardShortcut(.defaultAction)
            } message: {
                let one = model.recovering.count == 1
                let destination = model.library.destination
                let folder = destination.importFolder.isEmpty ? destination.phrase : "the “\(destination.importFolder)” folder"
                Text("\(one ? "It goes" : "They go") into \(folder) like any import, and \(one ? "leaves" : "leave") the Rejected bin once \(one ? "it's" : "they're") \(destination.located).")
            }
            .alert("Couldn't recover the shots", isPresented: Binding(isSet: $model.recoveryError)) {
                Button("OK") {}
            } message: {
                Text(model.recoveryError ?? "")
            }
            .onChange(of: session.card) { _, card in
                importer.cardAvailable()
                if let card { importer.cardOpened(card, volume: session.visit.volume) }
            }
            .onChange(of: model.canOfferCardChoice) { _, can in
                if can { model.offerCardChoice() }
            }
            .onChange(of: importer.step) { old, step in
                // A card that's dealt with once it's copied goes straight past choosing.
                if step == .choosing || old == .copying && (step == .idle || step == .cleaning) { showsImports = true }
                model.keepErasing(from: old, to: step)
                if step == .idle, old != .idle { Task { await model.reopenCardAfterImport() } }
            }
            .onChange(of: importer.erasedCard) { _, erased in
                guard let erased, let card = session.card, card.isSameCard(as: erased.card), card.fileExists else { return }
                Task { await session.open(card) }
            }
            .onChange(of: importer.history.count) {
                Task { await model.refreshLibrary() }
            }
            // At once too, as a recovery can finish with the Mac's window closed.
            .onChange(of: model.isPastOutOfDate, initial: true) { _, isOutOfDate in
                if isOutOfDate { model.updatePast() }
            }
            #if os(iOS)
            .modifier(RatingAsk(model: model))
            #endif
    }
}

#if os(iOS)
/// Asks for a rating once `SupportAsk` wants one, with Takeup in front and no import being planned or copied.
private struct RatingAsk: ViewModifier {
    let model: AppModel

    @Environment(\.requestReview) private var requestReview
    @Environment(\.scenePhase) private var scenePhase

    private var isDue: Bool {
        SupportAsk.shared.state.wantsRating && scenePhase == .active && model.plan == nil && !model.importer.isBusy && model.importer.cardReceipt == nil
    }

    func body(content: Content) -> some View {
        content.task(id: isDue) {
            guard isDue else { return }
            // A moment after the import's row appears, rather than on top of it.
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            SupportAsk.shared.ratingAsked()
            requestReview()
        }
    }
}
#endif

extension AppModel {
    /// Whether the past import shown has been removed, or its recovered shots aren't where they were
    /// when it was opened. Other imports come and go without disturbing what's picked out in it.
    var isPastOutOfDate: Bool {
        guard let past = session.past, session.loading == nil else { return false }
        guard let job = importer.history.first(where: { $0.id == past.job }) else { return true }
        return PastImport.progress(of: importer.recoveries(of: job)) != past.recoveries
    }

    func updatePast() {
        guard isPastOutOfDate, let past = session.past else { return }
        if let job = importer.history.first(where: { $0.id == past.job }) {
            openPast(job)
        } else {
            Task { await session.closePast() }
        }
    }

    /// Not while another import is being confirmed, as the question would take its place.
    var canOfferCardChoice: Bool {
        session.card != nil && session.loading == nil && !session.isCheckingNAS
            && plan == nil && !isStartingImport && !importer.isRemovingTestFiles
    }

    /// An import interrupted before the card was decided on asks again once its card is open.
    func offerCardChoice() {
        guard canOfferCardChoice, let card = session.card else { return }
        importer.offerCardChoice(for: card, shots: session.items.map(\.files), nasCopies: session.nasCopies)
    }

    /// The iPad's background task ends while the user is asked about the card, if nothing is left to
    /// upload, so erasing it, now or once uploaded, needs another. Import's go-ahead skips the asking.
    func keepErasing(from old: Importer.Step, to step: Importer.Step) {
        guard step == .cleaning || ((old == .choosing || old == .copying) && step == .idle && importer.waitsToErase) else { return }
        keepRunning("\(importer.pendingJobs.isEmpty ? "Erasing" : "Importing") \(importer.cardName)")
    }

    /// Shows what an import left of a card that's still there, as when erasing it failed or it
    /// couldn't be ejected. Opening it also asks about it again if erasing was interrupted.
    func reopenCardAfterImport() async {
        // Nothing is erased from a card waiting for its upload yet; it's opened again once something is.
        // One whose choice couldn't be saved would be asked about, and fail, for as long as it can't be.
        guard let card = session.card, card.fileExists,
              !importer.erasesWhenUploaded(card), !importer.couldNotSaveChoice
        else { return }
        await session.open(card)
        // Opening it can be over before the window sees that it began.
        offerCardChoice()
    }
}

private extension View {
    /// The iPad's sheets otherwise take a fixed size whatever their content; the Mac's fit it already.
    /// The iPhone's are the standard full-height sheet.
    @ViewBuilder
    func fittedSheet() -> some View {
        #if os(iOS)
        if Device.isPhone {
            self
        } else {
            presentationSizing(.fitted)
        }
        #else
        self
        #endif
    }
}
