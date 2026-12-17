// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

/// What's said of a card, and that it's said only of the card it's about.
@MainActor
struct CardStateTests {
    let card = URL(filePath: "/Volumes/Untitled", directoryHint: .isDirectory)

    func importer() -> Importer { Importer(retryDelay: .milliseconds(5), eraseSetting: { .never }) { _, _ in } }

    func receipt(_ safety: CardSafety, volume: String? = "A") -> CardReceipt {
        CardReceipt(importID: UUID(), card: card, volume: volume, cardName: "Untitled", shots: 3, rejectsSetAside: 0, unread: [],
                    destination: NAS.destination, readsCard: false, safety: safety)
    }

    @Test func eachStateLooksOneOfTwoWaysOrStaysQuiet() {
        let keep: [CardSafety] = [.reading, .choosing, .erasing, .neededUntilUploaded, .neededUntilErased]
        for safety in keep {
            let state = CardState(safety, cardName: "SANDCARD")
            #expect(state.tone == .keep)
            #expect(state.title == "Keep SANDCARD in")
            #expect(state.symbol == "hand.raised.fill")
        }
        #expect(CardState(.reading, cardName: "SANDCARD").sentence == "Keep SANDCARD in while it's read")
        #expect(CardState(.neededUntilUploaded, cardName: "SANDCARD").sentence == "Keep SANDCARD in until it's uploaded")
        #expect(CardState(.neededUntilErased, cardName: "SANDCARD").sentence == "Keep SANDCARD in until it's erased")
        #expect(CardState(.erasing, cardName: "SANDCARD").sentence == "Keep SANDCARD in while it's erased")

        let ejected = CardState(.safeToRemove(isEjected: true), cardName: "SANDCARD")
        #expect(ejected.tone == .safe)
        #expect(ejected.sentence == "SANDCARD is ejected. You can take it out.")
        #expect(ejected.spoken == ejected.sentence)
        let left = CardState(.safeToRemove(isEjected: false), cardName: "SANDCARD")
        #expect(left.tone == .safe)
        #expect(left.symbol == "checkmark.circle.fill")
        #if os(macOS)
        #expect(left.spoken == "Safe to eject SANDCARD.")
        #else
        #expect(left.spoken == "Safe to remove SANDCARD.")
        #endif

        let quiet = CardState(.notImported, cardName: "SANDCARD")
        #expect(quiet.tone == .quiet)
        #expect(quiet.title == "SANDCARD not imported yet")
    }

    /// "Untitled" is a common name, and another card of that name mounts where the last one was.
    @Test func anotherCardOfTheSameNameIsNotSaidToBeSafe() {
        let importer = importer()
        importer.doneCard = Importer.DoneCard(card: card, name: "Untitled", isEjected: false, volume: "A")
        importer.cardReceipt = receipt(.safeToRemove(isEjected: false))
        // The same card opened again is still done with.
        importer.cardOpened(card, volume: "A")
        #expect(importer.safety(of: card) == .safeToRemove(isEjected: false))
        #expect(importer.cardReceipt != nil)

        importer.cardOpened(card, volume: "B")
        #expect(importer.doneCard == nil)
        #expect(importer.cardReceipt == nil)
        #expect(importer.safety(of: card) == .notImported)
    }

    /// The iPad may not see a volume ID, and then can't tell the card from another put in its place.
    @Test func aCardWithoutAnIDIsForgottenOnceClosed() {
        let importer = importer()
        importer.doneCard = Importer.DoneCard(card: card, name: "Untitled", isEjected: false, volume: nil)
        importer.cardReceipt = receipt(.safeToRemove(isEjected: false), volume: nil)
        // Opened again without being let go of, as after an import, it's the same card.
        importer.cardOpened(card, volume: nil)
        #expect(importer.safety(of: card) == .safeToRemove(isEjected: false))
        #expect(importer.cardReceipt != nil)

        importer.cardClosed(card)
        #expect(importer.safety(of: card) == .notImported)
        #expect(importer.cardReceipt == nil)
        importer.cardOpened(card, volume: nil)
        #expect(importer.doneCard == nil)
        #expect(importer.safety(of: card) == .notImported)
    }

    @Test func aCardWithoutAnIDIsForgottenWhenAnotherIsPickedInItsPlace() {
        let importer = importer()
        importer.doneCard = Importer.DoneCard(card: card, name: "Untitled", isEjected: false, volume: nil)
        importer.cardReceipt = receipt(.safeToRemove(isEjected: false), volume: nil)
        importer.cardLetGo(card)
        #expect(importer.safety(of: card) == .notImported)
        #expect(importer.cardReceipt == nil)
    }

    /// Pulled out while its receipt is up, which stays to be read until a card is opened there.
    @Test func aReceiptWithoutAnIDIsNotShownOverTheNextCardPutIn() {
        let importer = importer()
        importer.doneCard = Importer.DoneCard(card: card, name: "Untitled", isEjected: false, volume: nil)
        importer.cardReceipt = receipt(.safeToRemove(isEjected: false), volume: nil)
        importer.cardRemoved(card)
        #expect(importer.cardReceipt != nil)
        importer.cardOpened(card, volume: nil)
        #expect(importer.cardReceipt == nil)
        #expect(importer.safety(of: card) == .notImported)
    }

    @Test func aCardThatLeftTheReaderIsNotSaidToBeSafeButItsReceiptStaysReadable() {
        let importer = importer()
        importer.doneCard = Importer.DoneCard(card: card, name: "Untitled", isEjected: true, volume: "A")
        importer.cardReceipt = receipt(.safeToRemove(isEjected: true))
        importer.volumeUnmounted(card)
        // Whatever is mounted there next hasn't been imported, as far as can be told without opening it.
        #expect(importer.safety(of: card) == .notImported)
        #expect(importer.cardReceipt?.safety == .safeToRemove(isEjected: true))
        #expect(importer.cardReceipt?.title == "Untitled is ejected")
        // The Mac's empty window still says it was ejected.
        #expect(importer.doneCard?.isEjected == true)
    }

    @Test func aReceiptOnceSafeStaysSo() {
        let importer = importer()
        importer.cardReceipt = receipt(.neededUntilErased)
        importer.refreshCardReceipt()
        // Nothing relies on it any more: whatever called the erase off left it as it was.
        #expect(importer.cardReceipt?.safety == .safeToRemove(isEjected: false))
        importer.step = .copying
        importer.choice = Importer.CardChoice(card: card, volume: "A", shots: [], filesToConfirm: [], destination: NAS.destination)
        importer.refreshCardReceipt()
        #expect(importer.cardReceipt?.safety == .safeToRemove(isEjected: false))
    }

    /// Erasing after the upload saves what it did, which lets go of the card, and only then ejects it.
    @Test func aReceiptSeesTheCardEjectedAfterItsEraseIsSaved() {
        let importer = importer()
        importer.cardReceipt = receipt(.neededUntilErased)
        importer.refreshCardReceipt()
        #expect(importer.cardReceipt?.safety == .safeToRemove(isEjected: false))
        importer.doneCard = Importer.DoneCard(card: card, name: "Untitled", isEjected: true, volume: "A")
        #expect(importer.cardReceipt?.safety == .safeToRemove(isEjected: true))
        #expect(importer.cardReceipt?.title == "Untitled is ejected")
    }

    /// Receipts are only for looking at: a Mac with its window closed still quits once uploads are done.
    @Test func receiptsDontKeepTheAppFromQuitting() {
        let importer = importer()
        importer.cardReceipt = receipt(.safeToRemove(isEjected: true))
        let arrived = ImportRecord(id: UUID(), started: .now, cardName: "Untitled", shots: 3, rejectedShots: 0, entries: [])
        importer.noteArrived(arrived)
        #expect(importer.uploadReceipt != nil)
        #expect(!importer.isBusy)
        #expect(importer.canQuitUnasked)
        #expect(!importer.hasUnsentWork)
    }

    @Test func unreadFilesAreAWarningOnTheReceipt() {
        let one = CardReceipt(importID: UUID(), card: card, volume: nil, cardName: "Untitled", shots: 3, rejectsSetAside: 0, unread: ["DSC_0001.JPG"],
                              destination: NAS.destination, readsCard: false, safety: .safeToRemove(isEjected: false))
        #expect(one.unreadWarning == "1 file couldn't be read, so it's still on the card and wasn't imported.")
        let three = CardReceipt(importID: UUID(), card: card, volume: nil, cardName: "Untitled", shots: 3, rejectsSetAside: 0, unread: ["A", "B", "C"],
                                destination: NAS.destination, readsCard: false, safety: .safeToRemove(isEjected: false))
        #expect(three.unreadWarning == "3 files couldn't be read, so they're still on the card and weren't imported.")
    }

    /// A receipt still up when the upload ends says so, rather than that it carries on.
    @Test func theReceiptFollowsTheUpload() {
        var receipt = receipt(.safeToRemove(isEjected: false))
        #expect(receipt.detail.contains("carries on in Imports"))
        receipt.arrival = UploadReceipt.Arrival(importID: receipt.importID, cardName: receipt.cardName, shots: 3, destination: NAS.destination, claim: .checked)
        #expect(receipt.detail.hasPrefix("3 shots are copied to this \(Device.name) and checked. Every shot is \(NAS.destination.located)."))
        #expect(!receipt.detail.contains("carries on"))
    }
}
