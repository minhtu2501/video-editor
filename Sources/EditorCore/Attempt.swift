import Foundation
import os

/// One try at work that is handed over to macOS and may never come back: reading, writing and finishing a video can all stop
/// for good, without an error, and nobody waiting inside such a call can be woken.
///
/// So the work runs by itself, and whoever wants it waits for what comes first: its end, a long time without any sign of
/// life, or a moment after a stop. In the last two cases the work is left behind. It must then be expected to go on late,
/// so it may only touch what belongs to this one try.
final class Attempt: @unchecked Sendable {
    /// Nothing has moved on for a long time, and never will.
    struct Stuck: Error {}

    /// Who gives signs of life. Pictures and sound do so apart from each other, so that one cannot hide that the other is stuck.
    enum Part { case whole, pictures, sound }

    /// In seconds. Reading up to the first picture of a part can take a while: a long way from the last whole picture, a
    /// slow disk.
    static let patience = 60.0

    /// Can be entered twice, because whoever is told something may answer by stopping. The caller is only woken once it is free: a
    /// stop has hold of the caller inside Swift when it asks for this lock, and waking the caller has to wait for that.
    private let lock = NSRecursiveLock()
    private var caller: CheckedContinuation<Void, any Error>?
    private var work: Task<Void, Never>?
    private var watch: (any DispatchSourceTimer)?
    private var wasStopped = false
    private var wasLeftBehind = false
    private var signs: [Part: Int] = [.whole: 0]
    private var growing: URL?
    private var isMeasuring = false
    private var size: [String: Int] = [:]

    var isLeftBehind: Bool { lock.withLock { wasLeftBehind } }

    /// After `longest` it is over, however many signs of life there are.
    static func run(patience: Double = patience, longest: Double = .infinity, _ work: @escaping @Sendable (Attempt) async throws -> Void) async throws {
        let attempt = Attempt()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { attempt.start(work, patience: patience, longest: longest, for: $0) }
        } onCancel: {
            attempt.stop()
        }
    }

    /// The same for work that brings something back.
    static func result<Result: Sendable>(patience: Double = patience, longest: Double = .infinity,
                                         _ work: @escaping @Sendable (Attempt) async throws -> Result) async throws -> Result {
        let found = OSAllocatedUnfairLock<Result?>(initialState: nil)
        try await run(patience: patience, longest: longest) { attempt in
            let result = try await work(attempt)
            found.withLock { $0 = result }
        }
        guard let result = found.withLock({ $0 }) else { throw Stuck() }
        return result
    }

    private func start(_ work: @escaping @Sendable (Attempt) async throws -> Void, patience: Double, longest: Double,
                       for caller: CheckedContinuation<Void, any Error>) {
        let isWanted = lock.withLock {
            guard !wasStopped else { return false }
            self.caller = caller
            self.work = Task {
                do {
                    try await work(self)
                    self.end(nil)
                } catch {
                    self.end(error)
                }
            }
            watch(patience: patience, longest: longest)
            return true
        }
        if !isWanted { caller.resume(throwing: CancellationError()) }
    }

    /// Looks twice a second. While the Mac sleeps nobody looks, so that time does not count.
    private func watch(patience: Double, longest: Double) {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "EditorCore.Attempt"))
        var seen: [Part: Int] = [:], quiet: [Part: Double] = [:], sinceStop = 0.0, sinceStart = 0.0
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let (signs, wasStopped) = lock.withLock { (self.signs, self.wasStopped) }
            if wasStopped {
                sinceStop += 0.5
                if sinceStop >= min(patience, 2) { end(CancellationError(), leaving: true) }
                return
            }
            sinceStart += 0.5
            if sinceStart >= longest { return end(Stuck(), leaving: true) }
            quiet = signs.reduce(into: [:]) { $0[$1.key] = seen[$1.key] == $1.value ? quiet[$1.key, default: 0] + 0.5 : 0 }
            seen = signs
            if quiet.values.contains(where: { $0 >= patience }) { return end(Stuck(), leaving: true) }
            measure()
        }
        timer.resume()
        watch = timer
    }

    private func end(_ error: (any Error)?, leaving: Bool = false) {
        let (caller, left): (CheckedContinuation<Void, any Error>?, Task<Void, Never>?) = lock.withLock {
            guard let caller else { return (nil, nil) }
            self.caller = nil
            wasLeftBehind = leaving
            watch?.cancel()
            watch = nil
            defer { work = nil }
            return (caller, leaving ? work : nil)
        }
        caller?.resume(with: error.map { .failure($0) } ?? .success(()))
        // Should it ever go on, it shall end soon.
        if let left { Self.cancel(left) }
    }

    private func stop() {
        let work = lock.withLock {
            wasStopped = true
            return self.work
        }
        if let work { Self.cancel(work) }
    }

    /// Whoever stops is the user, and must not wait for what macOS does in answer to it.
    private static func cancel(_ work: Task<Void, Never>) { DispatchQueue.global(qos: .userInitiated).async { work.cancel() } }

    // MARK: For the work

    func isAlive(_ part: Part = .whole) { lock.withLock { signs[part, default: 0] += 1 } }

    /// From now on nobody expects anything of this part any more.
    func isOver(_ part: Part) { lock.withLock { signs[part] = nil } }

    /// For work that comes back late, before it starts something big that nobody wants any more.
    func checkIsWanted() throws { if lock.withLock({ wasStopped || wasLeftBehind }) { throw CancellationError() } }

    /// Says nothing once the caller has gone on without this try, or the user has stopped it.
    func tell(_ message: () -> Void) { lock.withLock { if caller != nil, !wasStopped { message() } } }

    /// Putting the finished file together says nothing about how far it is, and for a long video on a slow disk it takes
    /// more than a minute. But the files in this folder keep growing.
    func watchGrowth(in folder: URL) { lock.withLock { growing = folder } }

    /// On a thread of its own, because a disk may not answer either.
    private func measure() {
        guard let folder = lock.withLock({ () -> URL? in
            guard let growing, !isMeasuring else { return nil }
            isMeasuring = true
            return growing
        }) else { return }
        DispatchQueue.global(qos: .utility).async {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            var size: [String: Int] = [:]
            for name in names {
                var info = stat()
                if lstat(folder.appending(path: name).path, &info) == 0 { size[name] = Int(info.st_size) }
            }
            self.lock.withLock {
                self.isMeasuring = false
                // A file that shrinks or is gone, or a disk that does not answer, says nothing about the work going on.
                for (name, bytes) in size where bytes > self.size.updateValue(bytes, forKey: name) ?? 0 {
                    self.signs[.whole, default: 0] += 1
                }
            }
        }
    }
}
