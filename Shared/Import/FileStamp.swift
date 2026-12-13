import Foundation

/// What tells a file from another put in its place, or from itself once changed, without reading it.
nonisolated struct FileStamp: Hashable, Sendable {
    private let device: dev_t
    private let inode: ino_t
    let size: off_t
    private let modified: [Int]
    private let created: [Int]

    /// Nil if there's no file at `url`.
    init?(of url: URL) {
        var info = stat()
        guard lstat(url.path(percentEncoded: false), &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        modified = [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
        created = [info.st_birthtimespec.tv_sec, info.st_birthtimespec.tv_nsec]
    }
}
