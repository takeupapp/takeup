// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// What becomes of a camera card inserted while Takeup is running. A card never takes the place of
/// one being imported: it waits until the import is done with, and then opens.
@Observable
final class CardArrivals {
    struct State: Equatable {
        var isWindowOpen: Bool
        /// An import, its summary or a recovery is on screen; see `AppModel.isImporting`.
        var isImporting: Bool
        /// See `CardWaiting`.
        var waitsForCards: Bool
    }

    enum Response: Equatable {
        /// Opened now, with the window brought up. A window that was closed opens it as it appears.
        case open
        /// Opened once the import is done with. The window comes up if it was closed.
        case wait
        /// Nothing: Takeup isn't waiting for cards, and its window is closed.
        case ignore
    }

    /// A card that came while importing, or while the window was closed, to open once the window
    /// is up and nothing is being imported.
    private(set) var waiting: URL?

    static func response(to state: State) -> Response {
        guard state.isWindowOpen || state.waitsForCards else { return .ignore }
        return state.isImporting ? .wait : .open
    }

    func arrived(_ card: URL, _ state: State) -> Response {
        let response = Self.response(to: state)
        switch response {
        case .open where state.isWindowOpen: waiting = nil
        case .open, .wait: waiting = card
        case .ignore: break
        }
        return response
    }

    /// The card that waited, if it's still in, once nothing is being imported.
    func takeWaiting(isImporting: Bool, cards: [URL]) -> URL? {
        guard !isImporting, let card = waiting else { return nil }
        waiting = nil
        return cards.first { $0.isSameCard(as: card) }
    }
}

extension AppModel {
    /// Something about importing is on screen, which a card inserted mustn't be opened over.
    var isImporting: Bool { plan != nil || isStartingImport || importer.isBusy || !recovering.isEmpty }
}
