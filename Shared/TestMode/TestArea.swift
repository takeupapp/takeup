// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if TEST_MODE
import Foundation

nonisolated extension Destination {
    static let hiddenTestFolder = ".takeup-test"

    /// The folder Test Mode keeps to, in the import folder. On a test share too: that can turn out to be another
    /// way to the real one, and other devices may be using it.
    var testFolder: String { usesTestShare || testsVisibly ? Self.visibleTestFolder : Self.hiddenTestFolder }
    var isTestFolderVisible: Bool { testFolder == Self.visibleTestFolder }
    var usesTestShare: Bool { kind == .smb && smb.usesTestShare }

    /// e.g. "the test share “Media Test”" or "the hidden folder “.takeup-test” in Photos/Camera".
    var testPlace: String {
        if usesTestShare { return "the folder “\(testFolder)” on the test share “\(smb.trimmed.testShare)”" }
        return "the \(testsVisibly ? "" : "hidden ")folder “\(testFolder)” \(place.isEmpty ? located : "in \(place)")"
    }
}

/// The part of a destination that's Test Mode's, and how the app's paths map onto it. Everything else there
/// is out of its reach.
nonisolated struct TestArea: Equatable, Sendable {
    /// The top, as the app has it, e.g. `Camera`.
    let importFolder: String
    /// What that is in Test Mode, e.g. `Camera/.takeup-test/Mac-3F2A1C`: each device's own, so that none
    /// comes across another's files.
    let root: String
    /// The topmost folder that only Takeup uses, e.g. `Camera/.takeup-test`.
    let own: String
    /// This device's name among the test files.
    let device: String

    init(_ destination: Destination, device: String) {
        self.device = device
        importFolder = destination.importFolder
        own = NASPath.join(destination.importFolder, destination.testFolder)
        root = NASPath.join(own, device)
    }

    struct Outside: LocalizedError {
        let path: String
        var errorDescription: String? { "\(path) is outside Test Mode's folder" }
    }

    func path(for path: String) throws -> String {
        if path == importFolder { return root }
        let inside = importFolder.isEmpty ? path : path.hasPrefix("\(importFolder)/") ? String(path.dropFirst(importFolder.count + 1)) : ""
        guard Self.isPlain(inside) else { throw Outside(path: path) }
        return NASPath.join(root, inside)
    }

    /// Whether `path` leads down from where it starts and nowhere else.
    static func isPlain(_ path: String) -> Bool {
        // By its bytes: a slash with an accent after it is one `Character`, and isn't equal to a slash. To SMB, a
        // backslash is one too.
        !path.utf8.contains(0) && !path.utf8.contains(UInt8(ascii: "\\"))
            && path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && !$0.elementsEqual(".".utf8) && !$0.elementsEqual("..".utf8) }
    }

    /// Whether `path` is in Test Mode's part, as one read from a file may not be.
    func holds(_ path: String) -> Bool {
        Self.isPlain(path) && (path == own || path.utf8.starts(with: "\(own)/".utf8))
    }

    /// The folders from the top of Test Mode's part down to `folder`, outermost first.
    func folders(to folder: String) -> [String] {
        folder.dropFirst(own.count).split(separator: "/").reduce(into: [own]) { $0.append(NASPath.join($0.last ?? "", String($1))) }
    }
}
#endif
