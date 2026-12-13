import Foundation

/// A folder standing in for a card, with a file of that many zeroes at each path.
func makeCard(_ files: [String: Int], named name: String = "card") throws -> URL {
    let card = URL.testFolder.appending(path: "\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
    for (path, size) in files {
        let url = card.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: size).write(to: url)
    }
    return card
}
