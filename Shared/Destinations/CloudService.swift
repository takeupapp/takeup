// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A service whose own app keeps a folder in step with its servers. Takeup only sees the folder:
/// whether a file in it has been uploaded can't be told for most services, so a copy there counts
/// as one on this device.
nonisolated struct CloudService: Codable, Equatable, Sendable {
    /// e.g. "Dropbox"; nil for a synced folder whose service can't be told.
    let name: String?

    static let iCloud = CloudService(name: "iCloud Drive")

    /// Who does the uploading, e.g. "the Dropbox app".
    var uploader: String {
        switch name {
        case nil: "the app that syncs it"
        case Self.iCloud.name: "iCloud"
        case let name?: "the \(name) app"
        }
    }

    /// The service keeping the folder at `path`, and the path inside the service's own folder. A
    /// folder that only shares a service's name is taken for the service's, as the mistake is
    /// then in counting a copy as less safe than it is.
    static func find(in path: String, home: String, isUbiquitous: Bool) -> (service: CloudService, inside: String)? {
        let parts = path.split(separator: "/").map(String.init)
        func inside(_ index: Int) -> String { parts.dropFirst(index + 1).joined(separator: "/") }

        if let index = parts.firstIndex(of: "CloudStorage"), index > 0, parts[index - 1] == "Library", index + 1 < parts.count {
            // e.g. `GoogleDrive-anna@example.com`, `OneDrive-Personal`, `Dropbox`.
            let provider = String(parts[index + 1].prefix { $0 != "-" })
            let names = ["GoogleDrive": "Google Drive", "ProtonDrive": "Proton Drive", "pCloudDrive": "pCloud Drive"]
            return (CloudService(name: names[provider] ?? provider), inside(index + 1))
        }
        if let index = parts.firstIndex(of: "Mobile Documents") {
            let drive = index + 1 < parts.count && parts[index + 1] == "com~apple~CloudDocs"
            return (.iCloud, inside(drive ? index + 1 : index))
        }
        for (index, part) in parts.enumerated() {
            for name in ["Dropbox", "OneDrive"] where part == name || part.hasPrefix("\(name) (") || part.hasPrefix("\(name) - ") {
                return (CloudService(name: name), inside(index))
            }
            if part == "Google Drive" || part == "GoogleDrive" { return (CloudService(name: "Google Drive"), inside(index)) }
        }
        let homeParts = home.split(separator: "/").map(String.init)
        if parts.starts(with: homeParts), parts.count > homeParts.count {
            let names = ["Box": "Box", "Box Sync": "Box", "MEGA": "MEGA", "Nextcloud": "Nextcloud", "pCloud Drive": "pCloud Drive", "Proton Drive": "Proton Drive", "Creative Cloud Files": "Creative Cloud"]
            if let name = names[parts[homeParts.count]] { return (CloudService(name: name), inside(homeParts.count)) }
        }
        guard isUbiquitous else { return nil }
        // iCloud keeps Desktop and Documents where they are.
        if parts.starts(with: homeParts), parts.count > homeParts.count, ["Desktop", "Documents"].contains(parts[homeParts.count]) {
            return (.iCloud, parts.dropFirst(homeParts.count).joined(separator: "/"))
        }
        return (CloudService(name: nil), parts.last ?? "")
    }
}
