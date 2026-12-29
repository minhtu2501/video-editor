import AVFoundation
import Foundation

public enum SaveProblem: Error, Equatable, Sendable {
    /// The disk cannot name a file without risking the one already there. Most USB sticks are like this.
    case unsafeFolder
    case noSpace
    case failed
}

/// Saves a finished video so that it either appears complete or not at all. It never replaces any file:
/// when the name is taken, the video becomes "My Video 2" and so on.
public enum MovieSaver {
    public struct Destination: Sendable {
        public var folder: URL
        /// Without the extension.
        public var name: String

        public init(folder: URL, name: String) {
            self.folder = folder
            self.name = name
        }

        /// What the user typed, as a name a file can have. Nil if nothing is left of it.
        public static func cleanName(_ typed: String) -> String? {
            // Looks at every code of its own: "/" followed by an accent is one letter to Swift, but still ends a folder's name.
            // Finder shows a "/" where the file system has a ":", and neither can be part of a name.
            var name = String(String.UnicodeScalarView(typed.unicodeScalars.map { code in
                if code == "/" || code == ":" { return "-" }
                return [.control, .lineSeparator, .paragraphSeparator].contains(code.properties.generalCategory) ? " " : code
            }))
            name = name.replacing(/[ ]{2,}/, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            // The app adds this itself.
            while name.lowercased().hasSuffix(".mp4") { name = String(name.dropLast(4)).trimmingCharacters(in: .whitespaces) }
            // Files whose names begin with a dot are not shown. An accent that sat on it, or a code nobody sees, goes with it.
            name = String(String.UnicodeScalarView(name.unicodeScalars.drop {
                $0 == "." || $0.properties.isWhitespace || [.nonspacingMark, .enclosingMark, .spacingMark, .format].contains($0.properties.generalCategory)
            }))
            // 255 bytes are possible. This leaves room for a number and the ending.
            while name.utf8.count > 200 { name.removeLast() }
            name = name.trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : name
        }

        var url: URL { folder.appending(path: name + ".mp4") }

        /// The one a video saved now would get, to be shown beforehand. Saving itself does not rely on it.
        public var firstFree: Self {
            var info = stat()
            return candidates.first { lstat($0.url.path, &info) != 0 } ?? self
        }

        /// "My Video", "My Video 2", "My Video 3"…
        var candidates: some Sequence<Self> {
            (1...).lazy.map { $0 == 1 ? self : Self(folder: folder, name: "\(name) \($0)") }
        }
    }

    public static func save(_ clips: [Clip], to destination: Destination,
                            progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> SavedVideo {
        try await save(clips, to: destination, progress: progress) { _ in }
    }

    /// Moments near the end of a save. The tests stop a save exactly there. `publishing` comes before every name it tries.
    enum Stage { case finishing, publishing, published }

    static func save(_ clips: [Clip], to destination: Destination,
                     patience: Double = MovieWriter.patience, assembling: ([Clip]) async throws -> Assembly = { try await Assembly($0) },
                     progress: @escaping @Sendable (Double) -> Void,
                     reaching: (Stage) -> Void) async throws -> SavedVideo {
        // On the same disk as the result, so that publishing is a single rename. A folder of its own,
        // because AVFoundation adds scratch files next to the one it writes.
        let workFolder = destination.folder.appending(path: ".unfinished-\(UUID())")
        defer { try? FileManager.default.removeItem(at: workFolder) }
        do {
            try Task.checkCancellation()
            let folder = try destination.folder.resourceValues(forKeys: [.volumeSupportsExclusiveRenamingKey])
            guard folder.volumeSupportsExclusiveRenaming == true else { throw SaveProblem.unsafeFolder }
            try FileManager.default.createDirectory(at: workFolder, withIntermediateDirectories: false)
            var unfinished = workFolder.appending(path: "video.mp4")
            func write() async throws {
                try await MovieWriter.write(try await assembling(clips), to: unfinished, patience: patience, progress: progress) {
                    reaching(.finishing)
                }
            }
            do {
                try await write()
            } catch is MovieWriter.Stuck {
                // It rarely happens, and hardly twice. The first file may still be open.
                unfinished = workFolder.appending(path: "video again.mp4")
                try await write()
            }
            let video = try publish(unfinished, to: destination) { reaching(.publishing) }
            reaching(.published)
            return video
        } catch {
            throw problem(for: error)
        }
    }

    /// Gives the finished file the first free name, in one step that fails if the name is taken.
    /// Until that step stopping leaves nothing behind. Once the file has its name it is saved, and stays.
    private static func publish(_ finished: URL, to destination: Destination, trying: () -> Void) throws -> SavedVideo {
        // Before it has a name that others know.
        guard let video = SavedVideo(finished: finished) else { throw SaveProblem.failed }
        for candidate in destination.candidates {
            trying()
            try Task.checkCancellation()
            if renamex_np(finished.path, candidate.url.path, UInt32(RENAME_EXCL)) == 0 { return video.named(candidate.url) }
            switch errno {
            case EEXIST: continue
            case ENOTSUP: throw SaveProblem.unsafeFolder
            default: throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        throw SaveProblem.failed
    }

    private static func problem(for error: any Error) -> any Error {
        if error is SaveProblem || error is ClipProblem || error is CancellationError { return error }
        var next: NSError? = error as NSError
        while let current = next {
            if current.domain == NSPOSIXErrorDomain, [ENOSPC, EDQUOT].contains(Int32(current.code)) { return SaveProblem.noSpace }
            if current.domain == AVFoundationErrorDomain, current.code == AVError.diskFull.rawValue { return SaveProblem.noSpace }
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return SaveProblem.failed
    }
}
