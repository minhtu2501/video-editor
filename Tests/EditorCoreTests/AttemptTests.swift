import Foundation
import os
import Testing
@testable import EditorCore

/// None of these makes or reads a video.
@Suite(.timeLimit(.minutes(5))) struct AttemptTests {
    struct Broken: Error {}

    @Test func theEndOfTheWorkIsTheEndOfTheAttempt() async throws {
        try await Attempt.run { _ in }
        await #expect(throws: Broken.self) { try await Attempt.run { _ in throw Broken() } }
    }

    @Test func workWithoutAnySignOfLifeIsLeftBehind() async throws {
        let late = Late()
        await #expect(throws: Attempt.Stuck.self) {
            try await Attempt.run(patience: 1) { attempt in
                await late.wait()
                attempt.tell { Issue.record("told something after it was left behind") }
                late.saw(isLeftBehind: attempt.isLeftBehind, isCancelled: Task.isCancelled)
            }
        }
        #expect(await late.goOn() == [true, true])
    }

    @Test func aStopDoesNotWaitForTheWork() async throws {
        let late = Late()
        let attempt = Task { try await Attempt.run { _ in await late.wait() } }
        try await waitUntil { late.isWaiting }
        attempt.cancel()
        let stopped = ContinuousClock.now
        await #expect(throws: CancellationError.self) { try await attempt.value }
        #expect(.now - stopped < .seconds(8))
        late.letGo()
    }

    @Test func aStopBeforeTheBeginningStartsNothing() async {
        let attempt = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await Attempt.run { _ in Issue.record("started all the same") }
        }
        await #expect(throws: CancellationError.self) { try await attempt.value }
    }

    /// Whoever stops holds on to the waiting task inside Swift for as long as it takes to say so, and then asks for the lock of the
    /// attempt. So if the attempt woke that task while it still had its lock, each would wait for the other for good. That froze the
    /// window until 1.6.1. Here the work ends while Swift has hold of the task, and nobody asks for the lock but a thread that may wait.
    @Test func theWaitingTaskIsWokenWithTheLockFree() async throws {
        let found = OSAllocatedUnfairLock<Attempt?>(initialState: nil), isFree = OSAllocatedUnfairLock<Bool?>(initialState: nil), isStopped = DispatchSemaphore(value: 0)
        let waiting = Task {
            try await withTaskCancellationHandler {
                try await Attempt.run { attempt in
                    found.withLock { $0 = attempt }
                    try await MovieWriter.aside { _ = isStopped.wait(timeout: .now() + 10) }
                }
            } onCancel: {
                // The attempt has heard of the stop before this one, because its handler is further in.
                isStopped.signal()
                Thread.sleep(forTimeInterval: 1) // the work ends
                let isAnswered = DispatchSemaphore(value: 0), attempt = found.withLock { $0 }
                Thread.detachNewThread {
                    _ = attempt?.isLeftBehind
                    isAnswered.signal()
                }
                isFree.withLock { $0 = isAnswered.wait(timeout: .now() + 3) == .success }
            }
        }
        try await waitUntil { found.withLock { $0 != nil } }
        try await MovieWriter.aside { waiting.cancel() }
        try await waiting.value
        #expect(isFree.withLock { $0 } == true)
    }

    /// Slow is not stuck.
    @Test func signsOfLifeKeepItGoing() async throws {
        try await Attempt.run(patience: 3) { attempt in
            for _ in 0..<50 {
                try await Task.sleep(for: .milliseconds(100))
                attempt.isAlive()
            }
        }
    }

    @Test func oneSideCannotHideThatTheOtherIsStuck() async {
        await #expect(throws: Attempt.Stuck.self) {
            try await Attempt.run(patience: 2) { attempt in
                attempt.isAlive(.pictures)
                while true { // the sound goes on
                    try await Task.sleep(for: .milliseconds(50))
                    attempt.isAlive(.sound)
                    attempt.isAlive()
                }
            }
        }
    }

    @Test func aSideThatIsDoneIsNotMissed() async throws {
        try await Attempt.run(patience: 2) { attempt in
            attempt.isAlive(.pictures)
            attempt.isOver(.pictures)
            for _ in 0..<40 {
                try await Task.sleep(for: .milliseconds(100))
                attempt.isAlive()
            }
        }
    }

    /// Finishing a long video on a slow disk.
    @Test func aFileThatGrowsIsASignOfLifeAndOneThatDoesNotIsNone() async throws {
        let folder = try TemporaryFolder(), file = folder.url.appending(path: "video.mp4")
        try await Attempt.run(patience: 3) { attempt in
            attempt.watchGrowth(in: folder.url)
            for size in 1...50 {
                try Data(count: size * 1000).write(to: file)
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        await #expect(throws: Attempt.Stuck.self) {
            try await Attempt.run(patience: 3) { attempt in
                attempt.watchGrowth(in: folder.url)
                try await Task.sleep(for: .seconds(100))
            }
        }
    }

    @Test func aFileThatShrinksOrGoesAwayIsNoSignOfLife() async throws {
        let folder = try TemporaryFolder(), file = folder.url.appending(path: "video.mp4")
        await #expect(throws: Attempt.Stuck.self) {
            try await Attempt.run(patience: 3) { attempt in
                attempt.watchGrowth(in: folder.url)
                for size in (1...1000).reversed() {
                    try Data(count: size * 1000).write(to: file)
                    try await Task.sleep(for: .milliseconds(100))
                    if size % 10 == 0 {
                        try FileManager.default.removeItem(at: file)
                        try await Task.sleep(for: .milliseconds(600)) // long enough to be noticed
                    }
                }
            }
        }
    }

    @Test func workThatComesBackLateIsToldThatNobodyWantsIt() async throws {
        let attempt = Attempt()
        try attempt.checkIsWanted()
        let late = Late(), stopped = Task {
            try await Attempt.run { attempt in
                await late.wait()
                #expect(throws: CancellationError.self) { try attempt.checkIsWanted() }
                late.saw(isLeftBehind: attempt.isLeftBehind, isCancelled: Task.isCancelled)
            }
        }
        try await waitUntil { late.isWaiting }
        stopped.cancel()
        await #expect(throws: CancellationError.self) { try await stopped.value }
        #expect(await late.goOn() == [true, true])
    }

    /// Work that waits until it is let go, whatever happens around it. After a minute it goes on by itself, so that a test that
    /// went wrong comes to an end.
    private final class Late: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: CheckedContinuation<Void, Never>?
        private var seen: CheckedContinuation<[Bool], Never>?
        var isWaiting: Bool { lock.withLock { waiting != nil } }

        func wait() async {
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { self.letGo() }
            await withCheckedContinuation { continuation in lock.withLock { waiting = continuation } }
        }

        func letGo() { lock.withLock { waiting?.resume(); waiting = nil } }

        func saw(isLeftBehind: Bool, isCancelled: Bool) { lock.withLock { seen?.resume(returning: [isLeftBehind, isCancelled]); seen = nil } }

        /// What the work sees when it does go on.
        func goOn() async -> [Bool] {
            try? await Task.sleep(for: .milliseconds(300)) // the word that nobody wants it any more travels by itself
            return await withCheckedContinuation { continuation in
                lock.withLock { seen = continuation }
                DispatchQueue.global().asyncAfter(deadline: .now() + 60) { self.lock.withLock { self.seen?.resume(returning: []); self.seen = nil } }
                letGo()
            }
        }
    }
}
