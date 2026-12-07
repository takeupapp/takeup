import Foundation

/// Shots the user has marked to add to Photos, remembered across sessions as rejects are, so a
/// card closed and opened again before it's imported keeps them.
@Observable
final class PhotosPicks {
    private(set) var keys: Set<String> = []
    private let fileURL: URL

    init(fileURL: URL = AppPaths.support.appending(path: "photos-picks.json")) {
        self.fileURL = fileURL
        keys = JSONFile.read(Set<String>.self, from: fileURL) ?? []
    }

    func contains(_ item: MediaItem) -> Bool { keys.contains(item.memoryKey) }

    func set(_ items: some Sequence<MediaItem>, picked: Bool) {
        var keys = keys
        for item in items {
            if picked { keys.insert(item.memoryKey) } else { keys.remove(item.memoryKey) }
        }
        self.keys = keys
        do {
            try JSONFile.write(keys, to: fileURL)
        } catch {
            ActivityLog.problem("card", "Couldn't save which shots go to Photos: \(error)")
        }
    }
}
