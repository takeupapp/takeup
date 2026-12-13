// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(macOS)
import Foundation
import Testing
@testable import Takeup

struct VolumeRenamesTests {
    private let untitled = URL(filePath: "/Cards/UNTITLED", directoryHint: .isDirectory)
    private let fuji = URL(filePath: "/Cards/FUJI", directoryHint: .isDirectory)

    private func renamed() -> VolumeRenames {
        var renames = VolumeRenames()
        renames.renamed(from: untitled, to: fuji)
        return renames
    }

    private let startup = URL(filePath: "/", directoryHint: .isDirectory)

    /// With only `volumes` mounted.
    private func whereabouts(of source: URL, _ renames: VolumeRenames, _ volumes: [URL] = []) -> VolumeRenames.Whereabouts {
        renames.whereabouts(of: source, mounted: [startup] + volumes)
    }

    @Test func aRenamedCardIsFollowed() {
        let renames = renamed()
        #expect(whereabouts(of: untitled, renames) == .renaming)
        #expect(whereabouts(of: untitled, renames, [fuji]) == .renamed(fuji))
        // However it's written.
        #expect(whereabouts(of: URL(filePath: "/Cards/UNTITLED", directoryHint: .notDirectory), renames, [fuji]) == .renamed(fuji))
        // As is a folder of it.
        let folder = whereabouts(of: untitled.appending(path: "DCIM/100_FUJI", directoryHint: .isDirectory), renames, [fuji])
        #expect(folder == .renamed(fuji.appending(path: "DCIM/100_FUJI", directoryHint: .isDirectory)))
    }

    @Test(arguments: [true, false])
    func anotherCardOfTheOldNameIsNotTakenForTheRenamedOne(renamedIsStillIn: Bool) {
        var renames = renamed()
        if !renamedIsStillIn { renames.unmounted(fuji) }
        renames.mounted(untitled)
        #expect(whereabouts(of: untitled, renames, renamedIsStillIn ? [fuji] : []) == .ejected)
    }

    @Test func aCardRenamedBackIsEjectedLikeAnyOther() {
        var renames = renamed()
        renames.renamed(from: fuji, to: untitled)
        #expect(whereabouts(of: fuji, renames, [untitled]) == .renamed(untitled))
        #expect(whereabouts(of: untitled, renames, [untitled]) == .there)
        #expect(whereabouts(of: untitled, renames) == .ejected)
    }

    @Test func aCardPulledAsItIsRenamedIsEjected() {
        var renames = renamed()
        renames.unmounted(fuji)
        #expect(whereabouts(of: untitled, renames) == .ejected)
    }

    /// An external drive isn't a camera card, so it's never among `cards`.
    @Test func aFolderOnADriveGoesWithItsDriveAlone() {
        let drive = URL(filePath: "/Cards/T7", directoryHint: .isDirectory)
        let folder = drive.appending(path: "Photos", directoryHint: .isDirectory)
        let renames = VolumeRenames()
        #expect(renames.whereabouts(of: folder, mounted: [startup, drive, fuji]) == .there)
        #expect(renames.whereabouts(of: folder, mounted: [startup, drive]) == .there)
        #expect(renames.whereabouts(of: folder, mounted: [startup, fuji]) == .ejected)
        #expect(renames.whereabouts(of: folder, mounted: [startup, URL(filePath: "/Cards/T7 1", directoryHint: .isDirectory)]) == .ejected)
    }

    @Test func aFolderOnARenamedDriveIsFollowed() {
        let old = URL(filePath: "/Cards/T7", directoryHint: .isDirectory), new = URL(filePath: "/Cards/Backup", directoryHint: .isDirectory)
        var renames = VolumeRenames()
        renames.renamed(from: old, to: new)
        let folder = old.appending(path: "Photos", directoryHint: .isDirectory)
        #expect(whereabouts(of: folder, renames) == .renaming)
        #expect(whereabouts(of: folder, renames, [new]) == .renamed(new.appending(path: "Photos", directoryHint: .isDirectory)))
    }
}

struct VolumeTests {
    /// One whose server has gone would hold up the window as a card is inserted.
    @Test func networkSharesAreNotLookedAtForCards() {
        func volume(_ path: String, isLocal: Bool = true, isHidden: Bool = false) -> Volume {
            Volume(url: URL(filePath: path, directoryHint: .isDirectory), isLocal: isLocal, isHidden: isHidden)
        }
        let volumes = [volume("/"), volume("/Cards/Share", isLocal: false), volume("/Cards/FUJI"), volume("/Cards/Hidden", isHidden: true), volume("/Cards/T7")]
        var asked: [String] = []
        let cards = VolumeWatcher.cameraCards(among: volumes) {
            asked.append($0.lastPathComponent)
            return $0.lastPathComponent != "T7"
        }
        #expect(asked == ["FUJI", "T7"])
        #expect(cards == [volumes[2].url])
    }

    @Test func aCardIsLocal() async throws {
        let card = try await TestDrive("ExFAT", name: "SANDCARD9")
        _ = try card.folder("DCIM/100_FUJI")
        let volume = try #require(Volume.current().first { $0.url.pathComponents.contains(card.image.deletingLastPathComponent().lastPathComponent) })
        #expect(volume.isLocal)
        #expect(CardScanner.isCameraCard(volume.url))
        try await card.unplug()
        #expect(!Volume.current().contains { $0.url == volume.url })
    }
}
#endif
