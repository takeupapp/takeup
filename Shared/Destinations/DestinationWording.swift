// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// What the UI calls a destination, in the forms its sentences need.
nonisolated extension Destination {
    /// For a title or a label, e.g. "NAS", "Synology", "Samsung T7", "Dropbox" or "Imports".
    var displayName: String {
        guard name.isEmpty else { return name }
        return switch kind {
        case .smb: "NAS"
        case .folder: folder?.name ?? "Folder"
        case .photos: "Photos"
        }
    }

    /// In a sentence, e.g. "the NAS", "Synology", "Dropbox" or "the “Imports” folder".
    var phrase: String {
        guard name.isEmpty else { return name }
        return switch kind {
        case .smb: "the NAS"
        case .folder: folder?.phrase ?? "the folder"
        case .photos: "Photos"
        }
    }

    /// `phrase` as a sentence begins. A name is left as it's written, as with iCloud Drive.
    var sentenceStart: String { phrase.hasPrefix("the ") ? phrase.capitalizedFirst : phrase }

    /// e.g. "on the NAS", "on Samsung T7" or "in Dropbox".
    var located: String { "\(preposition) \(phrase)" }

    /// The same for a title or a label, e.g. "on NAS" or "in Imports".
    var locatedShort: String { "\(preposition) \(displayName)" }

    private var preposition: String {
        switch kind {
        case .smb: "on"
        case .folder: folder?.named == .drive ? "on" : "in"
        case .photos: "in"
        }
    }

    /// "Uploading to the NAS", "Copying to Dropbox" or "Adding to Photos": into a folder is all Takeup
    /// puts a file, and a cloud service's upload is still to come.
    var sending: String { "\(sendingVerb) to \(phrase)" }
    var sendingVerb: String {
        switch kind {
        case .smb: "Uploading"
        case .folder: "Copying"
        case .photos: "Adding"
        }
    }
    var sent: String {
        switch kind {
        case .smb: "Uploaded to \(phrase)"
        case .folder: "Copied to \(phrase)"
        case .photos: "Added to \(phrase)"
        }
    }

    /// The cloud service whose app does the uploading from here on.
    var cloudService: CloudService? { kind == .folder ? folder?.service : nil }

    /// Copies there are on this device, or only known to be; see `NASStore.copiesStayHere`. Whether
    /// iCloud Photos has sent on what was added to Photos can't be told.
    var copiesStayHere: Bool { kind == .photos || kind == .folder && folder?.copiesStayHere == true }

    /// How a synced folder gets anywhere else, e.g. " (through the Dropbox app)"; empty for others.
    var throughNote: String { cloudService.map { " (through \($0.uploader))" } ?? "" }

    /// One line naming where imports go, e.g. "DiskStation › Photos/Imports", "Samsung T7/Photos" or
    /// "Dropbox/Camera (through the Dropbox app)".
    var summary: String {
        guard isConfigured else { return "Not set up" }
        let place = place
        if place.isEmpty { return displayName + throughNote }
        if kind == .folder, place == displayName || place.hasPrefix("\(displayName)/") { return place + throughNote }
        return "\(displayName) › \(place)\(throughNote)"
    }

    /// `phrase`, with where it is when `other` goes by the same name, e.g. "the NAS at 192.168.1.20".
    func phrase(besides other: Destination) -> String {
        guard other.phrase == phrase else { return phrase }
        switch kind {
        case .smb:
            let address = smb.server
            return address.isEmpty ? phrase : "\(phrase) at \(address)"
        case .folder:
            return place.isEmpty || place == phrase ? phrase : "\(phrase) (\(place))"
        case .photos:
            return phrase
        }
    }

    // MARK: When uploading stops

    var waitingMessage: String {
        if kind == .photos { return "Waiting for Photos. Adding carries on once it's ready." }
        guard kind == .folder else { return "Waiting for \(phrase). Uploading carries on once it's reachable." }
        return switch folder?.storage {
        case .drive: "Waiting for \(phrase). Plug it in and uploading carries on. If it's plugged in already, choose its folder again in Settings, then send the import there from Imports."
        case .network: "Waiting for \(phrase). Connect to it again and uploading carries on."
        default: "Waiting for \(phrase), which can't be found. Put it back and uploading carries on, or choose a folder in Settings and send the import there from Imports."
        }
    }

    var damagedMessage: String {
        if kind == .photos { return "Some shots keep failing to be added to Photos." }
        return kind == .smb
            ? "Files keep arriving damaged \(located). Check its disks and the network cable, then try again."
            : "Files keep arriving damaged \(located). Check the drive and its cable, then try again."
    }

    /// Of a destination that's reached, and then lost partway through each file.
    var droppingMessage: String {
        switch kind {
        case .smb: "The connection to \(phrase) keeps dropping partway through sending. Check its network connection and this \(Device.name)'s Wi-Fi, then try again."
        case .folder: "\(sentenceStart) keeps going away partway through copying. Check its connection, then try again."
        case .photos: "Photos keeps stopping partway through adding shots. Try again later."
        }
    }

    var fullMessage: String {
        switch folder?.storage {
        case _ where kind == .photos, .device? where kind == .folder, .cloud? where kind == .folder:
            "There's no room left for \(phrase). Free up space on this \(Device.name), then try again."
        default:
            "\(sentenceStart) is full. Free up space on it, then try again."
        }
    }

    var notAllowedMessage: String {
        switch kind {
        case .smb: "Takeup isn't allowed to write to \(importFolder.isEmpty ? phrase : "the \(importFolder) folder \(located)"). Check the share's permissions."
        case .folder: "Takeup can't write to \(phrase). Check that it isn't locked or read-only, and that you're allowed to change it."
        case .photos: PhotosLibrary.NotAllowed().localizedDescription
        }
    }
}

nonisolated extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}

nonisolated extension Destination {
    var symbol: String {
        if kind == .photos { return "photo.on.rectangle" }
        return switch folder?.storage {
        case .cloud? where kind == .folder: "cloud"
        case .drive? where kind == .folder: "externaldrive"
        case _ where kind == .folder: "folder"
        default: "externaldrive.connected.to.line.below"
        }
    }
}

nonisolated extension FolderPlace {
    /// In a sentence, e.g. "Samsung T7", "Dropbox" or "the “Imports” folder".
    var phrase: String { named == .folder ? "the “\(name)” folder" : name }

    /// What's true of copies there that isn't of a NAS's, said wherever the folder is chosen.
    var note: String? {
        switch storage {
        case .cloud:
            "Takeup copies into the folder \(service?.uploader ?? "its app") keeps on this \(Device.name), and checks that copy. Sending it on is up to \(service?.uploader ?? "that app"), and Takeup can't tell when that's done."
        #if os(iOS)
        case .device:
            "Takeup's copies stay on this \(Device.name). If another app syncs this folder, Takeup can't tell when its copies have been sent."
        #else
        case .device:
            "This folder is on the Mac itself, so shots erased from a card would only be on this Mac."
        #endif
        case .drive:
            "Takeup uploads whenever this drive is plugged in, and waits for it when it isn't."
        case .network: nil
        }
    }
}

nonisolated extension EraseMode {
    /// A few sentences on what the choice does at `destination`.
    func explanation(at destination: Destination) -> String {
        switch self {
        case .never:
            let seen = destination.cloudService != nil ? "once you've seen your shots \(destination.located) on another device"
                : destination.copiesStayHere ? "once your shots are somewhere besides this \(Device.name) too"
                : "once you've seen your shots \(destination.located)"
            return "Every shot stays on the card. Erase it in the camera \(seen)."
        case .afterUpload where destination.kind == .photos:
            // Takeup can't read Photos back, so what's checked is its own copy of each shot.
            return "Shots are erased from the card once they're added to Photos, and the copies Takeup made on this \(Device.name) are checked against the card. Leave the card in until then; a card removed sooner isn't erased. \(destination.onlyHereNote)"
        case .afterUpload:
            let begins = "Shots are erased from the card once they're \(destination.copiesStayHere ? "copied" : "uploaded") and checked \(destination.located). Leave the card in until then; a card removed sooner isn't erased."
            return destination.copiesStayHere ? "\(begins) \(destination.onlyHereNote)" : begins
        case .now:
            let begins = "The card is erased as soon as everything is copied to this \(Device.name) and checked."
            guard destination.copiesStayHere else {
                return "\(begins) Until the upload finishes, the only copy is on this \(Device.name)."
            }
            return "\(begins) \(destination.onlyHereNote)"
        }
    }
}

nonisolated extension Destination {
    /// What's true of Photos as the destination, said wherever it's chosen.
    static var photosNote: String {
        "Each shot is added as one photo or video. Takeup only knows the shots it added."
    }

    /// What erasing a card would leave, when the destination's copies are on this device.
    var onlyHereNote: String {
        if kind == .photos {
            return "The only copy is then in Photos on this \(Device.name) until iCloud Photos has sent it, if it's on, and Takeup can't tell when that is."
        }
        if let service = cloudService {
            return "The only copy is then on this \(Device.name) until \(service.uploader) has sent it, and Takeup can't tell when that is."
        }
        return "The only copy is then on this \(Device.name)."
    }
}

nonisolated extension ImportRecord {
    /// Every destination files of it went to, or are going.
    var places: [Destination] {
        entries.compactMap { destination(of: $0) }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// e.g. "on the NAS", or "on Samsung T7 or on the NAS" when part of it was sent elsewhere.
    var located: String {
        let places = places
        guard places.count > 1 else { return (places.first ?? destination ?? NAS.destination).located }
        return places.map(\.located).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.formatted(.list(type: .or))
    }

    /// What had gone elsewhere before the rest was sent to `destination`, e.g. "3 files went to Samsung T7".
    var earlierNote: String? {
        let counts = Dictionary(grouping: entries.compactMap(\.sentTo)) { $0 }.mapValues(\.count).sorted { $0.key < $1.key }
        let parts = counts.compactMap { index, count -> String? in
            guard let earlier = earlierDestinations, earlier.indices.contains(index) else { return nil }
            return "\(count) \(count == 1 ? "file" : "files") went to \(destination.map(earlier[index].phrase(besides:)) ?? earlier[index].phrase)"
        }
        return parts.isEmpty ? nil : parts.formatted(.list(type: .and))
    }
}

extension Importer {
    /// Where the next import to be uploaded is headed, while its destination is connected to.
    var nextDestination: Destination { pendingJobs.last { $0.hasStaged }?.destination ?? NAS.destination }
}
