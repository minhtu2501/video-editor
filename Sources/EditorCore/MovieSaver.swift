import AVFoundation
import Foundation
import os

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

    public struct Progress: Equatable, Sendable {
        /// How much of the pictures is written. Nil once they all are: what is left to do then, nobody can measure.
        public var fraction: Double? = 0
        /// Nothing had moved on for a long time, so the video is written once more from the beginning.
        public var hasStartedAgain = false

        public init(fraction: Double? = 0, hasStartedAgain: Bool = false) {
            self.fraction = fraction
            self.hasStartedAgain = hasStartedAgain
        }
    }

    /// `progress` hears everything in the right order, and nothing any more from a try that was given up. It must return at
    /// once and never wait for anything: a stop cannot come through in the meantime.
    public static func save(_ plan: EditPlan, to destination: Destination,
                            progress: @escaping @Sendable (Progress) -> Void = { _ in }) async throws -> SavedVideo {
        try await save(plan, to: destination, progress: progress) { _ in }
    }

    /// Moments of a save. The tests stop or hold up a save exactly there. `publishing` comes before every name it tries.
    enum Stage: Equatable { case preparing, writing(MovieWriter.Stage), publishing, published, cleaningUp }

    static func save(_ plan: EditPlan, to destination: Destination, patience: Double = Attempt.patience,
                     progress: @escaping @Sendable (Progress) -> Void,
                     reaching: @escaping @Sendable (Stage) -> Void) async throws -> SavedVideo {
        var workFolders: [URL] = []
        func cleanUp() async {
            let folders = workFolders
            workFolders = []
            await remove(folders) { reaching(.cleaningUp) }
        }

        /// Everything that has to do with the disk is part of the try, because a disk may not answer either.
        func write(again: Bool) async throws -> SavedVideo {
            // On the same disk as the result, so that publishing is a single rename. A folder of its own, because
            // AVFoundation adds scratch files next to the one it writes, and because a try that was given up may go on late.
            let workFolder = destination.folder.appending(path: ".unfinished-\(UUID())")
            workFolders.append(workFolder)
            let file = workFolder.appending(path: "video.mp4")
            let finished = OSAllocatedUnfairLock<SavedVideo?>(initialState: nil)
            try await Attempt.run(patience: patience) { attempt in
                // Then it may have put something there after everything was cleaned up.
                defer { if attempt.isLeftBehind { try? FileManager.default.removeItem(at: workFolder) } }
                try await MovieWriter.aside {
                    let folder = try destination.folder.resourceValues(forKeys: [.volumeSupportsExclusiveRenamingKey])
                    guard folder.volumeSupportsExclusiveRenaming == true else { throw SaveProblem.unsafeFolder }
                    reaching(.preparing)
                    try FileManager.default.createDirectory(at: workFolder, withIntermediateDirectories: false)
                }
                let assembly = try await Assembly(plan) { attempt.isAlive() }
                attempt.isAlive()
                try await MovieWriter.write(assembly, to: file, for: attempt, progress: {
                    progress(Progress(fraction: $0, hasStartedAgain: again))
                }, reaching: { reaching(.writing($0)) })
                // Before it has a name that others know.
                let video = try await MovieWriter.aside { SavedVideo(finished: file) }
                finished.withLock { $0 = video }
            }
            guard let video = finished.withLock({ $0 }) else { throw SaveProblem.failed }
            return video
        }

        do {
            try Task.checkCancellation()
            let finished: SavedVideo
            do {
                finished = try await write(again: false)
            } catch is Attempt.Stuck {
                // It rarely happens, and hardly twice.
                await cleanUp()
                try Task.checkCancellation()
                progress(Progress(hasStartedAgain: true))
                finished = try await write(again: true)
            }
            let video = try publish(finished, to: destination) { reaching(.publishing) }
            reaching(.published)
            await cleanUp()
            return video
        } catch {
            await cleanUp()
            // Whatever else went wrong at the same moment, the user wanted it to stop.
            throw Task.isCancelled ? CancellationError() : problem(for: error)
        }
    }

    /// Waits about two seconds at most. After that the disk may take its time, but nobody waits for it.
    private static func remove(_ folders: [URL], reaching: @escaping @Sendable () -> Void) async {
        guard !folders.isEmpty else { return }
        // A task of its own, because after a stop there is just as much to tidy up.
        await Task {
            try? await Attempt.run(patience: 2) { _ in
                try await MovieWriter.aside {
                    reaching()
                    for folder in folders { try? FileManager.default.removeItem(at: folder) }
                }
            }
        }.value
    }

    /// Gives the finished file the first free name, in one step that fails if the name is taken.
    /// Until that step stopping leaves nothing behind. Once the file has its name it is saved, and stays.
    ///
    /// The one step of a save that is always waited for, even after a stop. Whoever left it behind could not say whether the
    /// video is saved or not, and might save it twice.
    private static func publish(_ finished: SavedVideo, to destination: Destination, trying: () -> Void) throws -> SavedVideo {
        for candidate in destination.candidates {
            trying()
            try Task.checkCancellation()
            if renamex_np(finished.url.path, candidate.url.path, UInt32(RENAME_EXCL)) == 0 { return finished.named(candidate.url) }
            switch errno {
            case EEXIST: continue
            case ENOTSUP: throw SaveProblem.unsafeFolder
            default: throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        throw SaveProblem.failed
    }

    private static func problem(for error: any Error) -> any Error {
        if error is SaveProblem || error is ClipProblem || error is SongProblem || error is CancellationError { return error }
        var next: NSError? = error as NSError
        while let current = next {
            if current.domain == NSPOSIXErrorDomain, [ENOSPC, EDQUOT].contains(Int32(current.code)) { return SaveProblem.noSpace }
            if current.domain == AVFoundationErrorDomain, current.code == AVError.diskFull.rawValue { return SaveProblem.noSpace }
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return SaveProblem.failed
    }
}
