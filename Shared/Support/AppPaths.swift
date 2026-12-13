// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

nonisolated enum AppPaths {
    static var support: URL { folder.value }

    private static let folder = PerPlace<URL> {
        let url = Sandbox.root?.appending(path: "Application Support", directoryHint: .isDirectory)
            ?? URL.applicationSupportDirectory.appending(path: "Takeup", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        #if os(iOS)
        // Staged imports and the Rejected bin run to many gigabytes, which don't belong in an
        // iCloud backup of the iPad.
        var excluded = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excluded.setResourceValues(values)
        #endif
        return url
    }
}
