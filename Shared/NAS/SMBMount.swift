// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// An SMB share mounted on this Mac.
nonisolated struct SMBMount: Equatable, Sendable {
    /// e.g. `/Volumes/Media`, or `/Volumes/Media-1` when another `Media` was mounted first.
    let mountPoint: URL
    /// What it was mounted from, e.g. `smb://Anna@annasnas.local/Media`.
    let remote: URL

    /// Where `share` of the server reached at any of `addresses` is mounted, whichever of them it was
    /// mounted through; one mounted as `user` if there are several. Nil when no mount is certainly it:
    /// a share of the same name on another server holds other files.
    static func mountPoint(of share: String, at addresses: [String], user: String, among mounts: [SMBMount]) -> URL? {
        let servers = addresses.compactMap(Server.init(address:))
        let matching = mounts.filter { mount in
            guard let server = Server(mount.remote) else { return false }
            return servers.contains(server) && mount.isShare(named: share)
        }
        let own = matching.first { $0.remote.user(percentEncoded: false)?.caseInsensitiveCompare(user) == .orderedSame }
        return (own ?? matching.first)?.mountPoint
    }

    /// Whether it was mounted from the server at `address`.
    func isFrom(_ address: String) -> Bool {
        guard let server = Server(remote) else { return false }
        return server == Server(address: address)
    }

    /// The share's name, as the server spells it.
    var share: String { remote.path(percentEncoded: false).trimmingCharacters(in: CharacterSet(charactersIn: "/")) }

    /// Whether it's the whole of a share of that name, on any server. SMB ignores the case of names.
    func isShare(named share: String) -> Bool {
        func clean(_ path: String) -> String { path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased() }
        return !clean(share).isEmpty && clean(remote.path(percentEncoded: false)) == clean(share)
    }

    struct Server: Equatable {
        let host: String
        let port: Int

        /// `address` as it's written in a URL, where IPv6 goes in brackets.
        static func inURL(_ address: String) -> String {
            let isBareIPv6 = address.count { $0 == ":" } > 1 && !address.hasPrefix("[")
            return isBareIPv6 ? "[\(address)]" : address
        }

        /// The server at `address`: a host or `host:port`, where IPv6 may go without brackets. Nil for
        /// anything else, such as an address half typed.
        static func url(address: String) -> URL? {
            guard let url = URL(string: "smb://\(inURL(address))"), let host = url.host(), !host.isEmpty,
                  url.user() == nil, url.path().isEmpty, url.query() == nil, url.fragment() == nil
            else { return nil }
            return url
        }

        init?(address: String) {
            guard let url = Self.url(address: address) else { return nil }
            self.init(url)
        }

        init?(_ url: URL) {
            guard url.scheme?.lowercased() == "smb", var host = url.host(percentEncoded: false)?.lowercased() else { return nil }
            if host.hasSuffix(".") { host.removeLast() }
            // Finder's sidebar mounts by Bonjour service, whose name is the server's `.local` name,
            // except that only the service's can have spaces.
            let service = "._smb._tcp.local"
            if host.hasSuffix(service) { host = host.dropLast(service.count).replacingOccurrences(of: " ", with: "-") + ".local" }
            guard !host.isEmpty else { return nil }
            self.host = host
            port = url.port ?? 445
        }
    }
}
