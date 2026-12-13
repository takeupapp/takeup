// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import NetFS
import Synchronization

/// Mounts a share with a password from another of the user's devices, showing nothing, so that
/// macOS needn't ask for it.
nonisolated enum QuietMount {
    enum Outcome: Equatable {
        case mounted, refused
        case failed(Int32)
    }

    /// Passwords the server refused. Uploads keep trying to connect, and some NASes block an address
    /// after a few wrong ones.
    private static let refused = Mutex<Set<[String]>>([])

    @concurrent
    static func mount(_ shareURL: String, user: String, password: String) async -> Outcome {
        guard let url = URL(string: shareURL) else { return .failed(EINVAL) }
        let attempt = [url.host() ?? "", user, password]
        guard !refused.withLock({ $0.contains(attempt) }) else { return .refused }
        let options = NSMutableDictionary(dictionary: [kNAUIOptionKey: kNAUIOptionNoUI])
        let status = NetFSMountURLSync(url as CFURL, nil, user as CFString, password as CFString, options, nil, nil)
        switch status {
        case 0, EEXIST: return .mounted
        case EAUTH, EACCES, EPERM:
            _ = refused.withLock { $0.insert(attempt) }
            return .refused
        default: return .failed(status)
        }
    }
}
