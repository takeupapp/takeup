// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Which build this is, as `Tools/stamp-build.sh` stamped it. The Mac, iPhone and iPad apps of one commit
/// have the same build number.
nonisolated enum AppVersion {
    static let version = info("CFBundleShortVersionString") ?? "?"
    static let build = info("CFBundleVersion") ?? "?"
    /// Nil in a build from a copy of the source without its git history.
    static let commit = info("TakeupCommit")
    /// Built with changes not yet committed, so it may differ from another build of its number.
    static let isModified = Bundle.main.object(forInfoDictionaryKey: "TakeupModified") as? Bool ?? false

    /// "0.1.1 (218 · 2dce3ed)", or "0.1.1 (218 · 2dce3ed, modified)".
    static var description: String {
        guard let commit else { return "\(version) (\(build))" }
        return "\(version) (\(build) · \(commit)\(isModified ? ", modified" : ""))"
    }

    private static func info(_ key: String) -> String? {
        Bundle.main.object(forInfoDictionaryKey: key) as? String
    }
}
