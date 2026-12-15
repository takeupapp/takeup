// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import StoreKit
import SwiftUI

/// Tips through In-App Purchase, the only way the App Store takes them. Each is a consumable that
/// unlocks nothing, so there's nothing to deliver or restore.
@Observable
final class TipJar {
    static let shared = TipJar()

    /// Smallest first.
    static let productIDs = ["small", "medium", "large"].map { "com.keeganjones.Takeup.tip.\($0)" }

    enum Outcome: Equatable {
        case thanks
        /// Waiting on Ask to Buy or the bank.
        case pending
        case failed

        var message: String {
            switch self {
            case .thanks: "Thank you! Your tip helps keep Takeup going."
            case .pending: "Your tip is waiting for approval. Thank you!"
            case .failed: "The tip didn't go through. Try again later."
            }
        }
    }

    private(set) var tips: [Product] = []
    private(set) var outcome: Outcome?
    @ObservationIgnored private var updates: Task<Void, Never>?

    /// Finishes tips that complete outside a purchase here: approved later, or interrupted as the
    /// app quit. Listening from launch is what StoreKit asks.
    func start() {
        guard updates == nil else { return }
        updates = Task { [weak self] in
            for await update in Transaction.updates {
                await self?.receive(update)
            }
        }
    }

    func stop() {
        updates?.cancel()
        updates = nil
    }

    /// For asking for a tip only where there are tips to show.
    func load() async {
        guard tips.isEmpty else { return }
        do {
            tips = try await Product.products(for: Self.productIDs).sorted { $0.price < $1.price }
        } catch {
            ActivityLog.note("tips", "Couldn't load the tips: \(localized: error)")
        }
    }

    func loaded(_ state: Product.CollectionTaskState) {
        switch state {
        case .success(let products, let unavailable):
            tips = products.sorted { $0.price < $1.price }
            if !unavailable.isEmpty { ActivityLog.note("tips", "The App Store doesn't offer \(unavailable.joined(separator: ", "))") }
        case .failure(let error): ActivityLog.note("tips", "Couldn't load the tips: \(localized: error)")
        case .loading: break
        @unknown default: break
        }
    }

    func purchased(_ result: Result<Product.PurchaseResult, any Error>) async {
        switch result {
        case .success(.success(let transaction)): await receive(transaction)
        case .success(.pending): outcome = .pending
        case .success(.userCancelled), .failure(StoreKitError.userCancelled): outcome = nil
        case .success: break
        case .failure(let error):
            ActivityLog.problem("tips", "A tip failed: \(error)")
            outcome = .failed
        }
    }

    private func receive(_ result: VerificationResult<StoreKit.Transaction>) async {
        guard case .verified(let transaction) = result else {
            ActivityLog.problem("tips", "The App Store's record of a tip couldn't be verified")
            outcome = .failed
            return
        }
        await transaction.finish()
        // A refund arrives the same way.
        if transaction.revocationDate == nil {
            outcome = .thanks
            SupportAsk.shared.tipped()
        }
    }
}

/// The tips on offer. Nothing shows until they've loaded (see `loadsTips()`), nor if they can't be,
/// as when offline.
struct TipJarSection: View {
    let jar = TipJar.shared

    var body: some View {
        if !jar.tips.isEmpty {
            Section {
                // Above the tips, as below them it can be out of sight.
                if let outcome = jar.outcome { Text(outcome.message) }
                ForEach(jar.tips) { tip in
                    ProductView(tip) {
                        Image(systemName: "cup.and.saucer")
                            .foregroundStyle(Color.accentColor)
                            .accessibilityHidden(true)
                    }
                    .productViewStyle(.compact)
                }
            } header: {
                Text("Leave a Tip")
            } footer: {
                Text("Takeup is free and made by one person. If it saves you time, you can leave a tip. Tips unlock nothing: you already have all of Takeup.")
            }
            .onInAppPurchaseCompletion { _, result in await jar.purchased(result) }
        }
    }
}

/// The tips by themselves, as opened from the ask under a finished import.
struct TipJarSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            BrandForm { TipJarSection() }
                .loadsTips()
                .navigationTitle("Support Takeup")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

extension View {
    /// Loads the tips for a `TipJarSection` inside, which has nothing to load them itself while it's empty.
    func loadsTips() -> some View {
        storeProductsTask(for: TipJar.productIDs) { TipJar.shared.loaded($0) }
    }
}
