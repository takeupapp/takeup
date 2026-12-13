// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(macOS)
import AppKit
import ServiceManagement
import Testing
@testable import Takeup

/// Opening at login to wait for cards, without registering a real login item.
struct CardWaitingTests {
    private final class FakeLoginItem: LoginItemService {
        var status: SMAppService.Status = .notRegistered
        /// What registering leaves, as when the user has turned Takeup off in System Settings.
        var registers: SMAppService.Status = .enabled
        var failure: Error?

        func register() throws {
            status = registers
            if let failure { throw failure }
        }

        func unregister() throws {
            if let failure { throw failure }
            status = .notRegistered
        }
    }

    private struct Refused: LocalizedError {
        var errorDescription: String? { "Refused" }
    }

    @Test func turningItOnAndOffRegistersTheLoginItem() {
        let item = FakeLoginItem()
        let waiting = CardWaiting(service: item)
        #expect(!waiting.isOn)
        waiting.set(true)
        #expect(item.status == .enabled)
        #expect(waiting.isOn)
        waiting.set(false)
        #expect(item.status == .notRegistered)
        #expect(!waiting.isOn)
        #expect(waiting.problem == nil)
    }

    @Test func turnedOffInSystemSettingsItIsOffAndSaysWhere() {
        let item = FakeLoginItem()
        item.registers = .requiresApproval
        item.failure = Refused()
        let waiting = CardWaiting(service: item)
        waiting.set(true)
        #expect(!waiting.isOn)
        #expect(waiting.needsApproval)
        // System Settings is the only way, which the section explains.
        #expect(waiting.problem == nil)
    }

    @Test func aFailureLeavesItAsItWasAndSaysWhy() {
        let item = FakeLoginItem()
        item.registers = .notRegistered
        item.failure = Refused()
        let waiting = CardWaiting(service: item)
        waiting.set(true)
        #expect(!waiting.isOn)
        #expect(waiting.problem == "Refused")
        item.failure = nil
        item.registers = .enabled
        waiting.set(true)
        #expect(waiting.isOn)
        #expect(waiting.problem == nil)
    }

    @Test func alreadyAsAskedIsNoProblem() {
        let item = FakeLoginItem()
        item.status = .enabled
        item.failure = Refused()
        let waiting = CardWaiting(service: item)
        waiting.set(true)
        #expect(waiting.isOn)
        #expect(waiting.problem == nil)
    }

    @Test func aChangeInSystemSettingsIsSeen() {
        let item = FakeLoginItem()
        item.status = .enabled
        let waiting = CardWaiting(service: item)
        item.status = .requiresApproval
        waiting.refresh()
        #expect(!waiting.isOn)
        #expect(waiting.needsApproval)
    }

    @Test func onlyALoginLaunchWithNoCardInStartsWindowless() {
        #expect(CardWaiting.startsWindowless(isOn: true, launchedAtLogin: true, hasCard: false))
        #expect(!CardWaiting.startsWindowless(isOn: true, launchedAtLogin: true, hasCard: true))
        #expect(!CardWaiting.startsWindowless(isOn: true, launchedAtLogin: false, hasCard: false))
        #expect(!CardWaiting.startsWindowless(isOn: false, launchedAtLogin: true, hasCard: false))
    }

    private func openEvent(atLogin: Bool) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor.appleEvent(withEventClass: kCoreEventClass, eventID: kAEOpenApplication, targetDescriptor: nil,
                                                      returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        if atLogin { event.setParam(NSAppleEventDescriptor(enumCode: keyAELaunchedAsLogInItem), forKeyword: keyAEPropData) }
        return event
    }

    @Test func aLoginLaunchIsToldByItsOpenEvent() {
        #expect(CardWaiting.launchedAtLogin(by: openEvent(atLogin: true)))
        #expect(!CardWaiting.launchedAtLogin(by: openEvent(atLogin: false)))
        #expect(!CardWaiting.launchedAtLogin(by: nil))
        let reopen = NSAppleEventDescriptor.appleEvent(withEventClass: kCoreEventClass, eventID: kAEReopenApplication, targetDescriptor: nil,
                                                       returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        reopen.setParam(NSAppleEventDescriptor(enumCode: keyAELaunchedAsLogInItem), forKeyword: keyAEPropData)
        #expect(!CardWaiting.launchedAtLogin(by: reopen))
    }
}

/// A card inserted while Takeup is running, in each state it can be in.
struct CardArrivalsTests {
    private let card = URL(filePath: "/Volumes/EOS_DIGITAL", directoryHint: .isDirectory)
    private let other = URL(filePath: "/Volumes/NIKON", directoryHint: .isDirectory)

    private func state(window: Bool = true, importing: Bool = false, waits: Bool = false) -> CardArrivals.State {
        CardArrivals.State(isWindowOpen: window, isImporting: importing, waitsForCards: waits)
    }

    @Test func aCardOpensWhenNothingIsBeingImported() {
        #expect(CardArrivals.response(to: state()) == .open)
        #expect(CardArrivals.response(to: state(waits: true)) == .open)
        // The window comes up for it.
        #expect(CardArrivals.response(to: state(window: false, waits: true)) == .open)
    }

    @Test func aCardWaitsForAnImport() {
        #expect(CardArrivals.response(to: state(importing: true)) == .wait)
        #expect(CardArrivals.response(to: state(window: false, importing: true, waits: true)) == .wait)
    }

    /// Takeup is only running to finish uploads, and wasn't asked to open for cards.
    @Test func withTheWindowClosedACardIsLeftAloneUnlessTakeupWaitsForCards() {
        #expect(CardArrivals.response(to: state(window: false)) == .ignore)
        #expect(CardArrivals.response(to: state(window: false, importing: true)) == .ignore)
    }

    @Test func theCardThatWaitedOpensOnceTheImportIsDone() {
        let arrivals = CardArrivals()
        #expect(arrivals.arrived(card, state(importing: true)) == .wait)
        #expect(arrivals.takeWaiting(isImporting: true, cards: [card]) == nil)
        #expect(arrivals.takeWaiting(isImporting: false, cards: [other, card]) == card)
        // Only once.
        #expect(arrivals.takeWaiting(isImporting: false, cards: [card]) == nil)
    }

    @Test func theLatestCardIsTheOneThatWaits() {
        let arrivals = CardArrivals()
        _ = arrivals.arrived(card, state(importing: true))
        _ = arrivals.arrived(other, state(importing: true))
        #expect(arrivals.takeWaiting(isImporting: false, cards: [card, other]) == other)
    }

    @Test func aCardPulledOutWhileWaitingIsForgotten() {
        let arrivals = CardArrivals()
        _ = arrivals.arrived(card, state(importing: true))
        #expect(arrivals.takeWaiting(isImporting: false, cards: [other]) == nil)
        #expect(arrivals.waiting == nil)
    }

    /// It opens as the window comes up for it, even if another card was open when the window closed.
    @Test func withTheWindowClosedACardOpensOnceTheWindowIsUp() {
        let arrivals = CardArrivals()
        #expect(arrivals.arrived(card, state(window: false, waits: true)) == .open)
        #expect(arrivals.waiting == card)
        #expect(arrivals.takeWaiting(isImporting: false, cards: [other, card]) == card)
    }

    @Test func aCardOpenedSinceNoLongerWaits() {
        let arrivals = CardArrivals()
        _ = arrivals.arrived(card, state(importing: true))
        #expect(arrivals.arrived(other, state()) == .open)
        #expect(arrivals.takeWaiting(isImporting: false, cards: [card, other]) == nil)
    }
}
#endif
