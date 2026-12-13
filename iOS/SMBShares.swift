// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AMSMB2
import Foundation

/// The shares on an SMB server, for choosing one before any is set up.
nonisolated enum SMBShares {
    /// Signs in to `host` (optionally `host:port`) as `user` and lists the shares a person would
    /// choose from. Throws `SMBNAS.SignInFailed` when the server refuses the user name or password.
    ///
    /// Off the main actor because letting go of a manager whose server has stalled waits out the
    /// timeout again.
    @concurrent
    static func list(host: String, user: String, password: String) async throws -> [NASShare] {
        guard await NAS.isReachable(host), let manager = SMB2Manager(address: host, user: user, password: password) else { throw UploadProblem.NotConnected() }
        manager.timeout = 20
        let listed: [(name: String, comment: String)]
        do {
            listed = try await ActivityLog.timed("nas", "Listing the shares on \(host)", expected: .seconds(10)) {
                try await manager.listShares()
            }
        } catch let error as POSIXError where signInRefused.contains(error.code) {
            ActivityLog.problem("nas", "Couldn't sign in to \(host) as \(user) to list its shares: \(error)")
            throw SMBNAS.SignInFailed(underlying: error)
        } catch let error as POSIXError where error.code == .ETIMEDOUT {
            ActivityLog.problem("nas", "\(host) stopped answering while listing its shares")
            throw UploadProblem.NotConnected()
        } catch {
            ActivityLog.problem("nas", "Couldn't list the shares on \(host) as \(user): \(error)")
            throw error
        }
        let shares = NASShare.choosable(listed.map { NASShare(name: $0.name, comment: $0.comment) })
        ActivityLog.note("nas", "Found \(shares.count) shares on \(host)")
        return shares
    }

    /// How a refused sign-in arrives. libsmb2 closes the connection before reporting it, and
    /// AMSMB2 then gives only `smb2_service`'s -1, which reads as `EPERM`. The others are what
    /// libsmb2's `nterror_to_errno` makes of a refusal. A server that isn't there could look the
    /// same, which is why it's checked for an answer first.
    static let signInRefused: Set<POSIXErrorCode> = [.EPERM, .ECONNREFUSED, .EACCES]
}

nonisolated extension SMB2Manager {
    /// For the server at `address`, as given in Settings.
    convenience init?(address: String, user: String, password: String) {
        guard var url = SMBMount.Server.url(address: address) else { return nil }
        // AMSMB2 hands libsmb2 the URL's host, which has lost the brackets libsmb2 needs to tell an IPv6
        // address from its port. Encoded, they're part of the host.
        if let host = url.host(percentEncoded: false), host.contains(":") {
            let encoded = "[\(host)]".addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? host
            guard let bracketed = URL(string: "smb://\(encoded)\(url.port.map { ":\($0)" } ?? "")") else { return nil }
            url = bracketed
        }
        self.init(url: url, credential: URLCredential(user: user, password: password, persistence: .forSession))
    }
}
