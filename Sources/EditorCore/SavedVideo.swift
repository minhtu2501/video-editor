import CoreGraphics
import CoreMedia
import Foundation

/// A video this app has just made, and what tells it from anything else that has its name later.
///
/// `FileStamp` would not do here: it is made to know a photo or video again after it was copied or moved, and of a long one it
/// only reads some of the contents. This is about one file. What it holds is not looked at.
public struct SavedVideo: Equatable, Sendable {
    public let url: URL
    private let file: Identity

    /// No other file on the disk has the same number, and one on another disk was not made in the same instant. Size and date
    /// change with the contents. A tag in Finder, or having been watched, changes none of this.
    private struct Identity: Equatable {
        let number: ino_t, made: [Int], size: off_t, modified: [Int]

        /// Nil unless it is an ordinary file that is all on this Mac. Never opens it, which could mean waiting for a download.
        init?(of url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, !url.isOnlyOnline else { return nil }
            number = info.st_ino
            made = [info.st_birthtimespec.tv_sec, info.st_birthtimespec.tv_nsec]
            size = info.st_size
            modified = [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
        }
    }

    /// Nil when there is no such file.
    init?(finished: URL) {
        guard let file = Identity(of: finished) else { return nil }
        self.init(url: finished, file: file)
    }

    private init(url: URL, file: Identity) {
        self.url = url
        self.file = file
    }

    /// The same file under its final name.
    func named(_ url: URL) -> Self { Self(url: url, file: file) }

    /// Whether this very file is still in its place, as it was saved.
    public var isThere: Bool { Identity(of: url) == file }

    /// One of its pictures. Never one of another video.
    public func poster() async throws -> CGImage {
        guard isThere else { throw ClipProblem.missing }
        // The very first ones may be dark still.
        let clip = Clip(media: .video(url), duration: .zero, pictureStarts: []), later = CMTime(value: 1, timescale: 1)
        let picture: CGImage
        do { picture = try await clip.thumbnail(at: later) } catch { picture = try await clip.thumbnail() }
        guard isThere else { throw ClipProblem.missing }
        return picture
    }
}
