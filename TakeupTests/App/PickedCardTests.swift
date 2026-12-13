// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(iOS)
import Foundation
import Testing
@testable import Takeup

/// Shares the remembered card with `CardAccessTests`, which is why each test puts it back.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct PickedCardTests {
    private func card() throws -> URL {
        let folder = URL.testFolder.appending(path: "\(Sandbox.cardPrefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder.appending(path: "DCIM"), withIntermediateDirectories: true)
        return folder
    }

    @Test func aPickedCardIsHeldAndRemembered() async throws {
        let access = CardAccess()
        defer { access.close() }
        let card = try card()
        try await access.use(card)
        #expect(access.card == card)
        #expect(access.remembersCard)
    }

    /// The card before it is let go of first, so saying nothing would leave no card and no reason.
    @Test func aCardThatCantBeOpenedIsSaidToBeUnreadable() async throws {
        let access = CardAccess()
        defer { access.close() }
        try await access.use(try card())
        let gone = URL.testFolder.appending(path: "\(Sandbox.cardPrefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        await #expect(throws: CardAccess.Refusal.self) { try await access.use(gone) }
        #expect(access.card == nil)
    }
}
#endif
