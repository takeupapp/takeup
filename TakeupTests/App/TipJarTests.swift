// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(iOS)
import StoreKit
import StoreKitTest
import Testing
@testable import Takeup

private nonisolated let isBrokenSimulator: Bool = {
    let version = ProcessInfo.processInfo.operatingSystemVersion
    return version.majorVersion == 26 && version.minorVersion == 5
}()

/// Against `StoreKit/TipJar.storekit`, never the App Store.
/// The iOS 26.5 simulator's StoreKit testing sells nothing: https://developer.apple.com/forums/thread/836842
@Suite(.serialized, .timeLimit(.minutes(1)), .disabled(if: isBrokenSimulator, "StoreKit testing doesn't work in the iOS 26.5 simulator")) @MainActor
final class TipJarTests {
    private let session: SKTestSession
    private let jar = TipJar()

    init() throws {
        session = try SKTestSession(configurationFileNamed: "TipJar")
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
    }

    deinit { session.clearTransactions() }

    private func unfinished() async -> Int {
        var count = 0
        for await _ in StoreKit.Transaction.unfinished { count += 1 }
        return count
    }

    @Test func threeConsumablesAreOffered() async throws {
        let products = try await Product.products(for: TipJar.productIDs)
        #expect(products.count == 3)
        #expect(products.allSatisfy { $0.type == .consumable })
        #expect(products.sorted { $0.price < $1.price }.map(\.id) == TipJar.productIDs)
    }

    /// Bought by the test session, as the App Store's own sheet can't be answered here.
    @Test func aTipIsFinishedAndThankedFor() async throws {
        let transaction = try await session.buyProduct(identifier: TipJar.productIDs[0])
        await jar.purchased(.success(.success(.verified(transaction))))
        #expect(jar.outcome == .thanks)
        #expect(await unfinished() == 0)
    }

    @Test func aTipThatArrivesLaterIsFinishedAndThankedFor() async throws {
        await jar.purchased(.success(.pending))
        #expect(jar.outcome == .pending)
        jar.start()
        defer { jar.stop() }
        // Once it's listening, as it has been since launch in the app.
        try await Task.sleep(for: .milliseconds(500))
        _ = try await session.buyProduct(identifier: TipJar.productIDs[1])
        try await until("the tip is thanked for", timeout: .seconds(10)) { jar.outcome == .thanks }
        #expect(await unfinished() == 0)
    }

    @Test func aFailedTipSaysSo() async {
        await jar.purchased(.failure(StoreKitError.networkError(URLError(.notConnectedToInternet))))
        #expect(jar.outcome == .failed)
    }

    @Test func cancellingSaysNothing() async {
        await jar.purchased(.success(.userCancelled))
        #expect(jar.outcome == nil)
    }
}
#endif
