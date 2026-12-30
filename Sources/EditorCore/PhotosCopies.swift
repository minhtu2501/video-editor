import AVFoundation
import os
import UniformTypeIdentifiers

/// Something that was picked in the Photos app, and is not here yet. macOS lets any thread ask for it.
public struct PhotosItem: @unchecked Sendable {
    let provider: NSItemProvider

    public init(_ provider: NSItemProvider) { self.provider = provider }

    /// As the camera called it.
    public var name: String? { provider.suggestedName.flatMap(MovieSaver.Destination.cleanName) }

    /// What to ask for. A Live Photo offers its picture and more, and counts as a photo. Otherwise what comes first is what the
    /// Photos app itself has.
    var kind: String? {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        return (types.first { $0.conforms(to: .image) } ?? types.first { $0.conforms(to: .movie) })?.identifier
    }
}

/// The app's own copies of what the user picked in the Photos app.
///
/// macOS only lends each of them for a moment, as a file that is gone right after it was handed over. So it is copied, and from
/// then on it is a file like any other. Nobody but the app knows about the copies, so it is also the app that has to delete them.
///
/// Each open copy of the app has a folder of its own in here, and holds it as long as it is open. A folder that nobody holds was
/// left by one that was closed. What unfinished work needs of it stays, and the rest goes.
public final class PhotosCopies: @unchecked Sendable {
    public let folder: URL
    /// All copies together may take so many bytes. Hundreds of photos and about an hour of the largest videos of a phone.
    private let most: Int64
    /// So much of the disk always stays free. macOS needs it, and so does the video that is saved in the end.
    private let spare: Int64
    /// How many seconds nothing may move on, and how long one of them may take altogether.
    private let patience: Double, longest: Double
    private let free: @Sendable (URL) -> Int64
    private let lock = NSLock()
    /// The folders that this one uses, most often only its own.
    private var held: [String: Int32] = [:]
    private var own: URL?

    public init(folder: URL, most: Int64 = 30_000_000_000, spare: Int64 = 2_000_000_000, patience: Double = 120, longest: Double = 3600,
                free: @escaping @Sendable (URL) -> Int64 = PhotosCopies.free) {
        (self.folder, self.most, self.spare, self.patience, self.longest, self.free) = (folder.standardizedFileURL, most, spare, patience, longest, free)
    }

    deinit { for hold in held.values { Self.release(hold) } }

    /// The one of this app.
    public static let standard = PhotosCopies(folder: .applicationSupportDirectory
        .appending(path: Bundle.main.bundleIdentifier ?? "com.minhtu2501.video-editor").appending(path: "From Photos"))

    /// What macOS could make free counts as free.
    public static func free(at place: URL) -> Int64 {
        var place = place
        while !FileManager.default.fileExists(atPath: place.path), place.path != "/" { place.deleteLastPathComponent() }
        let values = try? place.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return max(values?.volumeAvailableCapacityForImportantUsage ?? 0, Int64(values?.volumeAvailableCapacity ?? 0))
    }

    /// Whether this file is one of the copies, so that nobody looks for it in Finder.
    public func holds(_ url: URL) -> Bool { url.standardizedFileURL.path.hasPrefix(folder.path + "/") }

    // MARK: Getting one

    /// Asks for it and copies it. If it is only stored online, macOS fetches it first, which can take long, never end or fail.
    /// `tell` hears how far that is, from 0 to 1. Whoever stops this gets an answer within two seconds, and what comes late is
    /// thrown away.
    public func fetch(_ item: PhotosItem, tell: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        guard let kind = item.kind else { throw ClipProblem.unsupported }
        guard free(folder) >= spare else { throw ClipProblem.noRoom }
        do {
            return try await Attempt.result(patience: patience) { [longest] attempt in
                let progress = OSAllocatedUnfairLock<Progress?>(initialState: nil)
                let watch = Task {
                    var seen = -1.0
                    let end = ContinuousClock.now + .seconds(longest)
                    // Once it takes too long, nothing counts as a sign of life any more.
                    while !Task.isCancelled, .now < end {
                        let now = progress.withLock { $0?.fractionCompleted } ?? 0
                        if now != seen, now.isFinite {
                            seen = now
                            attempt.isAlive()
                            attempt.tell { tell(min(max(now, 0), 1)) }
                        }
                        try? await Task.sleep(for: .milliseconds(200))
                    }
                }
                defer { watch.cancel() }
                return try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { done in
                        let started = item.provider.loadFileRepresentation(forTypeIdentifier: kind) { file, error in
                            // The file is gone as soon as this is over.
                            done.resume(with: Result {
                                guard let file else { throw error ?? ClipProblem.notHandedOver }
                                return try self.copy(file, called: item.name, for: attempt)
                            })
                        }
                        progress.withLock { $0 = started }
                        if Task.isCancelled { started.cancel() }
                    }
                } onCancel: {
                    progress.withLock { $0 }?.cancel()
                }
            }
        } catch {
            // Whoever is told to stop calls that an error of its own.
            throw Task.isCancelled ? CancellationError() : Self.problem(error)
        }
    }

    private static func problem(_ error: any Error) -> any Error {
        if error is ClipProblem || error is CancellationError { return error }
        if error is Attempt.Stuck { return ClipProblem.noAnswer }
        if error.saysDiskIsFull { return ClipProblem.noRoom }
        for error in error.causes where error.domain == NSURLErrorDomain {
            if [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed].contains(URLError.Code(rawValue: error.code)) { return ClipProblem.offline }
        }
        return ClipProblem.notHandedOver
    }

    /// On the same disk this takes no time and no room.
    private func copy(_ file: URL, called name: String?, for attempt: Attempt) throws -> URL {
        try attempt.checkIsWanted()
        let files = FileManager.default, size = Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        guard size > 0 else { throw ClipProblem.notHandedOver }
        guard used() + size <= most else { throw ClipProblem.tooMuch }
        // The file that was lent is there already, so there is room for it if there is any left. If not, the copy could be a second one.
        guard free(folder) >= spare else { throw ClipProblem.noRoom }
        let place = try ownFolder().appending(path: UUID().uuidString)
        do {
            try files.createDirectory(at: place, withIntermediateDirectories: false)
            // A folder for each, so that they keep the names by which people know them.
            let words = name ?? MovieSaver.Destination.cleanName(file.deletingPathExtension().lastPathComponent) ?? "x"
            let result = place.appending(path: words + "." + file.pathExtension)
            try files.copyItem(at: file, to: result)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: result.path)
            try attempt.checkIsWanted()
            return result
        } catch {
            try? files.removeItem(at: place)
            throw error
        }
    }

    // MARK: Keeping and deleting them

    /// How much all of them take, those of other open copies of the app included.
    public func used() -> Int64 {
        guard let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        return all.reduce(0) { $0 + Int64((try? ($1 as? URL)?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// Deletes one that turned out to be of no use.
    public func delete(_ copy: URL) {
        guard holds(copy) else { return }
        try? FileManager.default.removeItem(at: copy.deletingLastPathComponent())
    }

    /// What must stay. Each copy is called by the name of its folder, which is a part of its place in unfinished work, too.
    public struct Needed: Sendable {
        /// What this app has in use, or would need again.
        var here: Set<String> = []
        /// The unfinished work that is kept, whatever else it says, and whoever keeps it.
        var work = ""

        public init(here: Set<URL> = [], work: String = "") {
            self.here = Set(here.map { $0.deletingLastPathComponent().lastPathComponent })
            self.work = work
        }
        fileprivate func contains(_ name: String) -> Bool { here.contains(name) || work.contains(name) }
    }

    /// Deletes all but those that are `needed`, as far as they are not in the folder of another open copy of the app. That is asked
    /// for each folder once it is certain that its app is closed, because an app writes its work before it closes. Nil if it cannot
    /// be found out. Then nothing goes.
    public func tidy(_ needed: () -> Needed?) {
        let files = FileManager.default
        func inside(_ place: URL) -> [URL] {
            // Only what has a name that this app would give it is its own to delete.
            ((try? files.contentsOfDirectory(at: place, includingPropertiesForKeys: nil)) ?? []).filter { UUID(uuidString: $0.lastPathComponent) != nil }
        }
        lock.withLock {
            for place in inside(folder) {
                let name = place.lastPathComponent
                guard let hold = held[name] ?? Self.hold(place) else { continue }
                let needed = needed()
                if let needed { for copy in inside(place) where !needed.contains(copy.lastPathComponent) { try? files.removeItem(at: copy) } }
                let left = inside(place)
                if name == own?.lastPathComponent || needed == nil && held[name] != nil || left.contains(where: { needed?.here.contains($0.lastPathComponent) == true }) {
                    held[name] = hold // its work goes on here
                } else {
                    // Whoever opens that work again looks after it.
                    if left.isEmpty { try? files.removeItem(at: place) }
                    held[name] = nil
                    Self.release(hold)
                }
            }
        }
    }

    private func ownFolder() throws -> URL {
        try lock.withLock {
            if let own, FileManager.default.fileExists(atPath: own.path) { return own }
            // Another copy of the app may take it for one that was left, in the moment before it is held.
            for _ in 0..<5 {
                let new = folder.appending(path: UUID().uuidString)
                try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                if let hold = Self.hold(new) {
                    held[new.lastPathComponent] = hold
                    own = new
                    return new
                }
            }
            throw ClipProblem.notHandedOver
        }
    }

    private static func hold(_ folder: URL) -> Int32? {
        let hold = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_EXLOCK | O_NONBLOCK)
        return hold < 0 ? nil : hold
    }

    private static func release(_ hold: Int32) {
        flock(hold, LOCK_UN)
        close(hold)
    }
}

extension Error {
    /// This error, what caused it, and so on.
    var causes: [NSError] {
        var result: [NSError] = [], next: NSError? = self as NSError
        while let current = next, result.count < 10 {
            result.append(current)
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return result
    }

    var saysDiskIsFull: Bool {
        causes.contains {
            $0.domain == NSPOSIXErrorDomain && [ENOSPC, EDQUOT].contains(Int32($0.code)) || $0.domain == AVFoundationErrorDomain && $0.code == AVError.diskFull.rawValue
                || $0.domain == NSCocoaErrorDomain && $0.code == CocoaError.fileWriteOutOfSpace.rawValue
        }
    }
}
