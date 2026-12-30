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
    private let free: @Sendable (URL, _ isCertain: Bool) -> Int64
    /// The tests turn this off, as on a disk that cannot do it.
    private let sharesRoom: Bool
    private let lock = NSLock()
    /// See `elsewhere`. The tests let it take as long as a disk that does not answer.
    private let disk = DispatchQueue(label: "EditorCore.PhotosCopies", qos: .userInitiated)
    private let beforeDisk: @Sendable () -> Void
    /// What is in a folder. The tests let it fail, as a disk may at any time.
    private let list: @Sendable (URL) throws -> [URL]
    /// The names of the copies that this one has made or is making.
    private let names = OSAllocatedUnfairLock(initialState: Set<String>())
    /// The folders that this one uses, most often only its own.
    private var held: [String: Int32] = [:]
    private var own: URL?

    public init(folder: URL, most: Int64 = 30_000_000_000, spare: Int64 = 2_000_000_000, patience: Double = 120, longest: Double = 3600,
                sharesRoom: Bool = true, free: @escaping @Sendable (URL, Bool) -> Int64 = PhotosCopies.free, beforeDisk: @escaping @Sendable () -> Void = {},
                list: @escaping @Sendable (URL) throws -> [URL] = { try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }) {
        (self.folder, self.most, self.spare, self.patience, self.longest) = (folder.standardizedFileURL, most, spare, patience, longest)
        (self.sharesRoom, self.beforeDisk, self.free, self.list) = (sharesRoom, beforeDisk, free, list)
    }

    deinit { for hold in held.values { Self.release(hold) } }

    /// The one of this app.
    public static let standard = PhotosCopies(folder: .applicationSupportDirectory
        .appending(path: Bundle.main.bundleIdentifier ?? "com.minhtu2501.video-editor").appending(path: "From Photos"))

    /// What macOS could make free counts as free, unless it must be certain.
    public static func free(at place: URL, isCertain: Bool) -> Int64 {
        var place = place
        while !FileManager.default.fileExists(atPath: place.path), place.path != "/" { place.deleteLastPathComponent() }
        let values = try? place.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        let now = Int64(values?.volumeAvailableCapacity ?? 0)
        return isCertain ? now : max(now, values?.volumeAvailableCapacityForImportantUsage ?? 0)
    }

    /// Whether this file is one of the copies, so that nobody looks for it in Finder.
    public func holds(_ url: URL) -> Bool { url.standardizedFileURL.path.hasPrefix(folder.path + "/") }

    // MARK: Looking and tidying up without waiting for good

    /// Lets this be done away from whoever asks, one after the other, because the disk may not answer. It is done in any case. But
    /// after so many seconds, or a stop, nobody waits for it any longer, and the answer is nil.
    @discardableResult
    public func elsewhere<Found: Sendable>(patience: Double = 10, _ work: @escaping @Sendable () -> Found) async -> Found? {
        let found = OSAllocatedUnfairLock<Found?>(initialState: nil), answer = Answer<Void>()
        begin { found.withLock { $0 = work() } } then: { _ = answer.give(.success(())) }
        do {
            try await Attempt.run(patience: patience) { _ in
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { answer.wait(for: $0) }
                } onCancel: { _ = answer.give(.failure(CancellationError())) }
            }
        } catch { return nil }
        return found.withLock { $0 }
    }

    /// The same for whoever has no other moment, as when the app is closed.
    public func atLast(patience: Double = 5, _ work: @escaping @Sendable () -> Void) {
        let isDone = DispatchSemaphore(value: 0)
        begin(work) { isDone.signal() }
        _ = isDone.wait(timeout: .now() + patience)
    }

    /// Two steps, so that nothing holds on to what the first one used once the second one says that it is over.
    private func begin(_ work: @escaping @Sendable () -> Void, then: @escaping @Sendable () -> Void) {
        disk.async { [beforeDisk] in
            beforeDisk()
            work()
        }
        disk.async(execute: then)
    }

    // MARK: Getting one

    /// Asks for it and copies it. If it is only stored online, macOS fetches it first, which can take long, never end or fail.
    /// `tell` hears how far that is, from 0 to 1. Whoever stops this gets an answer within two seconds, and what comes late is
    /// thrown away. Everything that the disk or macOS might never answer happens inside of the attempt.
    public func fetch(_ item: PhotosItem, tell: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        guard let kind = item.kind else { throw ClipProblem.unsupported }
        do {
            return try await Attempt.result(patience: patience, longest: longest) { [self] attempt in
                guard free(folder, false) >= spare else { throw ClipProblem.noRoom }
                let progress = OSAllocatedUnfairLock<Progress?>(initialState: nil)
                let watch = Task {
                    var seen = -1.0
                    while !Task.isCancelled {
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
                let answer = Answer<URL>()
                let copy = try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { caller in
                        answer.wait(for: caller)
                        let started = item.provider.loadFileRepresentation(forTypeIdentifier: kind) { file, error in
                            // The file is gone as soon as this is over.
                            let result = Result { () throws -> URL in
                                guard let file else { throw error ?? ClipProblem.notHandedOver }
                                return try self.copy(file, called: item.name, for: attempt)
                            }
                            if !answer.give(result), case .success(let copy) = result { self.delete(copy) }
                        }
                        progress.withLock { $0 = started }
                        if Task.isCancelled { started.cancel() }
                    }
                } onCancel: {
                    progress.withLock { $0 }?.cancel()
                    // The other side may never say anything.
                    _ = answer.give(.failure(CancellationError()))
                }
                do { try attempt.checkIsWanted() } catch {
                    delete(copy)
                    throw error
                }
                return copy
            }
        } catch {
            // Whoever is told to stop calls that an error of its own.
            throw Task.isCancelled ? CancellationError() : Self.problem(error)
        }
    }

    /// Only the first one counts: what was handed over, or the stop.
    private final class Answer<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var caller: CheckedContinuation<Value, any Error>?
        private var first: Result<Value, any Error>?

        func wait(for caller: CheckedContinuation<Value, any Error>) {
            let first = lock.withLock {
                if self.first == nil { self.caller = caller }
                return self.first
            }
            if let first { caller.resume(with: first) }
        }

        /// Whether it was the first.
        func give(_ result: Result<Value, any Error>) -> Bool {
            let caller: CheckedContinuation<Value, any Error>?? = lock.withLock {
                guard first == nil else { return nil }
                first = result
                defer { self.caller = nil }
                return .some(self.caller)
            }
            guard let caller else { return false }
            caller?.resume(with: result)
            return true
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

    /// From the look at how much there is until the copy is complete, no other open copy of the app adds anything. On the same disk
    /// a copy takes no time and no room. If that cannot be done, it is an ordinary one, and there must be room for all of it.
    func copy(_ file: URL, called name: String?, for attempt: Attempt) throws -> URL {
        try attempt.checkIsWanted()
        let files = FileManager.default, size = Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        guard size > 0 else { throw ClipProblem.notHandedOver }
        guard size <= most else { throw ClipProblem.tooLarge }
        let turn = try waitForTurn(attempt)
        defer { Self.release(turn) }
        guard try used() + size <= most else { throw ClipProblem.tooMuch }
        guard free(folder, false) >= spare else { throw ClipProblem.noRoom }
        let own = UUID().uuidString, place = try ownFolder().appending(path: own)
        names.withLock { _ = $0.insert(own) }
        do {
            try files.createDirectory(at: place, withIntermediateDirectories: false)
            // A folder for each, so that they keep the names by which people know them.
            let words = name ?? MovieSaver.Destination.cleanName(file.deletingPathExtension().lastPathComponent) ?? "x"
            let result = place.appending(path: words + "." + file.pathExtension)
            if !sharesRoom || clonefile(file.path, result.path, 0) != 0 {
                guard free(folder, true) - size >= spare else { throw ClipProblem.noRoom }
                try files.copyItem(at: file, to: result)
            }
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: result.path)
            try attempt.checkIsWanted()
            return result
        } catch {
            try? files.removeItem(at: place)
            throw error
        }
    }

    /// One copy of the app at a time adds something. The others wait, as long as somebody waits for them.
    private func waitForTurn(_ attempt: Attempt) throws -> Int32 {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        while true {
            try attempt.checkIsWanted()
            if let turn = Self.hold(folder) { return turn }
            guard errno == EWOULDBLOCK else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            usleep(50_000)
        }
    }

    // MARK: Keeping and deleting them

    /// How much all of them take, those of other open copies of the app included. An error if that cannot be found out.
    public func used() throws -> Int64 {
        var problem: (any Error)?
        /// Another one may be deleting something at this moment.
        func isGone(_ error: any Error) -> Bool {
            error.causes.contains { $0.domain == NSCocoaErrorDomain && [CocoaError.fileReadNoSuchFile.rawValue, CocoaError.fileNoSuchFile.rawValue].contains($0.code) }
        }
        let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) { _, error in
            if !isGone(error) { problem = error }
            return problem == nil
        }
        guard let all else { throw ClipProblem.notHandedOver }
        var sum: Int64 = 0
        for case let file as URL in all {
            do { sum += Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) } catch { if !isGone(error) { throw error } }
        }
        if let problem { throw problem }
        return sum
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
        public func contains(_ name: String) -> Bool { here.contains(name) || work.contains(name) }
    }

    /// The names of all copies that are there, whoever has made them.
    public func all() -> Set<String> { Set(((try? inside(folder)) ?? []).flatMap { (try? inside($0)) ?? [] }.map(\.lastPathComponent)) }

    /// The names of the copies that this one has made up to now, for `tidy`.
    public var made: Set<String> { names.withLock { $0 } }

    /// Makes sure that no other copy of the app deletes any of these, before work of last time goes on: what is taken out of that work
    /// can still be brought back by Undo, but nobody else can see that. False as long as another one has them. Then only waiting helps.
    public func hold(_ those: Set<URL>) -> Bool {
        lock.withLock {
            for place in Set(those.filter(holds).map { $0.deletingLastPathComponent().deletingLastPathComponent() })
            where UUID(uuidString: place.lastPathComponent) != nil && held[place.lastPathComponent] == nil {
                if let hold = Self.hold(place) { held[place.lastPathComponent] = hold } else if errno != ENOENT { return false }
            }
            return true
        }
    }

    /// Only what has a name that this app would give it is its own to delete. An error is not the same as nothing.
    private func inside(_ place: URL) throws -> [URL] {
        try list(place).filter { UUID(uuidString: $0.lastPathComponent) != nil }
    }

    /// Deletes all but those that are `needed`, as far as they are not in the folder of another open copy of the app. That is asked
    /// for each folder once it is certain that its app is closed, because an app writes its work before it closes. Nil if it cannot
    /// be found out. Then nothing goes. Whoever does this `elsewhere` says what was `made` when it was asked for: anything newer may
    /// not have got into any work yet, and stays. A folder that cannot be looked into stays as it is, and so does the hold on it.
    public func tidy(made before: Set<String>? = nil, _ needed: () -> Needed?) {
        let files = FileManager.default, before = before ?? made
        func isNew(_ name: String) -> Bool { !before.contains(name) && made.contains(name) }
        lock.withLock {
            for place in (try? inside(folder)) ?? [] {
                let name = place.lastPathComponent
                guard let hold = held[name] ?? Self.hold(place) else { continue }
                do {
                    let needed = needed()
                    if let needed { for copy in try inside(place) where !needed.contains(copy.lastPathComponent) && !isNew(copy.lastPathComponent) { try? files.removeItem(at: copy) } }
                    let left = try inside(place)
                    if name == own?.lastPathComponent || needed == nil && held[name] != nil || left.contains(where: { needed?.here.contains($0.lastPathComponent) == true }) {
                        held[name] = hold // its work goes on here
                    } else {
                        // Whoever opens that work again looks after it. This only takes a folder with nothing at all in it.
                        if left.isEmpty, Self.isStill(hold, at: place) { rmdir(place.path) }
                        held[name] = nil
                        Self.release(hold)
                    }
                } catch {
                    if held[name] == nil { Self.release(hold) }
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

    /// Whether the folder that is held is the one that is there.
    private static func isStill(_ hold: Int32, at place: URL) -> Bool {
        var one = stat(), other = stat()
        return fstat(hold, &one) == 0 && lstat(place.path, &other) == 0 && one.st_dev == other.st_dev && one.st_ino == other.st_ino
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
