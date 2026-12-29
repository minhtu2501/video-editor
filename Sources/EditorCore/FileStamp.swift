import CryptoKit
import Foundation

/// What a file was like when it was opened, to tell later whether it still holds the same photo or video.
public struct FileStamp: Codable, Hashable, Sendable {
    private let size: Int64
    /// In nanoseconds since 1970.
    private let modified: Int64
    /// Stays the same when the file is moved, copied or put back from somewhere else.
    let contents: Data

    init(of url: URL) throws(ClipProblem) {
        let file = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw ClipProblem(opening: errno) }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw .unreadable }
        size = info.st_size
        modified = Self.modified(info)

        // Reading a long video in full would take too long. Its table of pictures is at one of the ends, and any other
        // video, or the same one after a change, has a different one.
        let end: Int64 = 4_000_000, sample: Int64 = 64_000
        var parts: [(at: Int64, count: Int64)] = [(0, size)]
        if size > 3 * end {
            parts = [(0, end), (size - end, end)]
            for number in 1...16 { parts.append((size / 17 * Int64(number), sample)) }
        }
        var hash = SHA256()
        hash.update(data: Data("\(size)".utf8))
        for part in parts {
            var bytes = [UInt8](repeating: 0, count: Int(part.count)), have = 0
            while have < bytes.count {
                let count = bytes.withUnsafeMutableBytes { pread(file, $0.baseAddress! + have, $0.count - have, part.at + Int64(have)) }
                guard count > 0 else { throw count == 0 ? .unreadable : ClipProblem(opening: errno) }
                have += count
            }
            hash.update(data: bytes)
        }
        contents = Data(hash.finalize())
    }

    /// A quick look, without opening the file.
    func isUntouched(at url: URL) -> Bool {
        var info = stat()
        return stat(url.path, &info) == 0 && info.st_size == size && Self.modified(info) == modified
    }

    private static func modified(_ info: stat) -> Int64 {
        Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
    }
}
