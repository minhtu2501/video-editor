import CryptoKit
import Foundation

/// What a file was like when it was opened, to tell later whether it still holds the same photo or video.
/// Only the contents decide that. They stay the same when the file is moved, copied or put back from somewhere else.
public struct FileStamp: Codable, Hashable, Sendable {
    private let contents: Data
    private let trace: Trace

    /// What the disk says about a file. As long as all of it is the same, nobody has touched the file. The size and the
    /// date are not enough: another file can have the same ones, and any app can set the date.
    private struct Trace: Codable, Equatable {
        let device: Int32
        let number: UInt64
        let size: Int64
        /// In nanoseconds since 1970.
        let modified: Int64
        /// The last time anything about the file changed, its name and dates included. No app can set this one.
        let touched: Int64

        init(_ info: stat) {
            device = info.st_dev
            number = info.st_ino
            size = info.st_size
            modified = Self.nanoseconds(info.st_mtimespec)
            touched = Self.nanoseconds(info.st_ctimespec)
        }

        /// Only ever compared. A date before 1678 or after 2262, which a file can have by mistake, has no such number but must
        /// not stop the app.
        private static func nanoseconds(_ time: timespec) -> Int64 { Int64(time.tv_sec) &* 1_000_000_000 &+ Int64(time.tv_nsec) }
    }

    init(of url: URL) throws(ClipProblem) {
        let file = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw ClipProblem(opening: errno) }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw .unreadable }
        trace = Trace(info)
        let size = info.st_size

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
        return stat(url.path, &info) == 0 && Trace(info) == trace
    }

    /// Whether the file still holds the same. Only opens it if it was touched.
    func isStillTrue(of url: URL) throws(ClipProblem) -> Bool {
        if isUntouched(at: url) { return true }
        return try FileStamp(of: url) == self
    }

    public static func == (one: Self, other: Self) -> Bool { one.contents == other.contents }
    public func hash(into hasher: inout Hasher) { hasher.combine(contents) }
}
