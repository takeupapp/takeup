// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// What a request for help says of the app and the device it runs on, and nothing of whose they are.
nonisolated enum SupportInfo {
    static let address = "support@takeupapp.com"

    /// One line to paste into a report, e.g. "Takeup 0.1.1 (218 · 2dce3ed), iPad16,3, iPadOS 26.2.0".
    static var line: String {
        "Takeup \(AppVersion.description), \(Device.model), \(Device.system) \(Device.systemVersion)"
    }

    static var details: [String] {
        [
            "Version: \(AppVersion.version)",
            "Build: \(AppVersion.build)",
            "Commit: \(AppVersion.commit.map { AppVersion.isModified ? "\($0), modified" : $0 } ?? "unknown")",
            "Device: \(Device.model)",
            "\(Device.system): \(Device.systemVersion)",
        ]
    }

    /// Opens a new message to support with the details below room to write in.
    static var emailURL: URL {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = address
        components.queryItems = [
            URLQueryItem(name: "subject", value: "Takeup \(AppVersion.version) (\(AppVersion.build))"),
            // RFC 6068 has a line end as CRLF.
            URLQueryItem(name: "body", value: (["", "", "", "--"] + details).joined(separator: "\r\n")),
        ]
        return components.url ?? URL(string: "mailto:\(address)")!
    }
}
