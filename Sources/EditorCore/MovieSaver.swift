import AVFoundation
import Foundation

public enum SaveProblem: Error, Equatable, Sendable {
    /// The chosen name belongs to one of the user's own videos.
    case wouldReplaceOriginal
    case noSpace
    case failed
}

/// Saves a finished video so that it either appears complete or not at all.
public enum MovieSaver {
    public struct Destination: Sendable {
        public var folder: URL
        /// Without the extension.
        public var name: String
        /// True only when the user agreed to replace the file that already has this name.
        public var replacing: Bool

        public init(folder: URL, name: String, replacing: Bool = false) {
            self.folder = folder
            self.name = name
            self.replacing = replacing
        }
    }

    /// - Parameter originals: files that must never be replaced, besides the ones in `clips`.
    public static func save(_ clips: [Clip], to destination: Destination, protecting originals: [URL] = [],
                            progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        try await save(clips, to: destination, protecting: originals, progress: progress) { _ in }
    }

    /// Moments near the end of a save. The tests stop a save exactly there.
    enum Stage { case finishing, publishing, published }

    static func save(_ clips: [Clip], to destination: Destination, protecting originals: [URL] = [],
                     progress: @escaping @Sendable (Double) -> Void,
                     reaching: @Sendable (Stage) async -> Void) async throws -> URL {
        let originals = originals + clips.map(\.url)
        if destination.replacing { try protect(originals, from: destination.url) }
        // On the same disk as the result, so that publishing is a single rename. A folder of its own,
        // because AVFoundation adds scratch files next to the one it writes.
        let workFolder = destination.folder.appending(path: ".unfinished-\(UUID())")
        defer { try? FileManager.default.removeItem(at: workFolder) }
        do {
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: workFolder, withIntermediateDirectories: false)
            let unfinished = workFolder.appending(path: "video.mp4")
            try await MovieWriter.write(try await Assembly(clips), to: unfinished, progress: progress) {
                await reaching(.finishing)
            }
            await reaching(.publishing)
            // Until here stopping leaves nothing behind. Once the file has its name it is saved, and stays.
            try Task.checkCancellation()
            let url = try publish(unfinished, to: destination, protecting: originals)
            await reaching(.published)
            return url
        } catch {
            throw problem(for: error)
        }
    }

    /// Gives the finished file its real name. Never replaces anything unless the user agreed to it.
    static func publish(_ finished: URL, to destination: Destination, protecting originals: [URL]) throws -> URL {
        if destination.replacing {
            try protect(originals, from: destination.url)
            guard rename(finished.path, destination.url.path) == 0 else { throw posixError() }
            return destination.url
        }
        for number in 1... {
            var candidate = destination
            if number > 1 { candidate.name += " \(number)" }
            if try moveWithoutReplacing(finished, to: candidate.url) { return candidate.url }
        }
        throw SaveProblem.failed
    }

    private static func moveWithoutReplacing(_ source: URL, to target: URL) throws -> Bool {
        if renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 { return true }
        if errno == EEXIST { return false }
        guard errno == ENOTSUP else { throw posixError() }
        // Some USB sticks cannot do that in one step: claim the name first, then move onto our own empty file.
        let claim = open(target.path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
        if claim < 0 {
            if errno == EEXIST { return false }
            throw posixError()
        }
        close(claim)
        guard rename(source.path, target.path) == 0 else {
            let error = posixError()
            unlink(target.path)
            throw error
        }
        return true
    }

    /// Compares files by identity, so links and other spellings of the same path are caught too.
    private static func protect(_ originals: [URL], from target: URL) throws {
        guard let identity = identity(of: target) else { return }
        if originals.contains(where: { self.identity(of: $0) == identity }) { throw SaveProblem.wouldReplaceOriginal }
    }

    private static func identity(of url: URL) -> [UInt64]? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return [UInt64(bitPattern: Int64(info.st_dev)), info.st_ino]
    }

    private static func posixError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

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

extension MovieSaver.Destination {
    var url: URL { folder.appending(path: name + ".mp4") }
}
