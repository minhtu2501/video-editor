import CoreMedia
import Foundation
import Testing
@testable import EditorCore

struct MovieSaverTests {
    let folder = try! TemporaryFolder()

    private func clip(frames: Int = 10) async throws -> Clip { try await Fixture(frames: frames, sound: .init()).clip(in: folder) }
    private func destination(_ name: String = "My Video", replacing: Bool = false) throws -> MovieSaver.Destination {
        let url = folder.url.appending(path: "Movies")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return .init(folder: url, name: name, replacing: replacing)
    }
    private var saved: [String] {
        get throws { try FileManager.default.contentsOfDirectory(atPath: folder.url.appending(path: "Movies").path).sorted() }
    }

    @Test func savingTwiceMakesTwoFilesAndNothingElse() async throws {
        let clip = try await clip()
        let first = try await MovieSaver.save([clip], to: destination())
        let before = try Data(contentsOf: first)
        let second = try await MovieSaver.save([clip], to: destination())
        #expect(first.lastPathComponent == "My Video.mp4")
        #expect(second.lastPathComponent == "My Video 2.mp4")
        #expect(try saved == ["My Video 2.mp4", "My Video.mp4"])
        #expect(try Data(contentsOf: first) == before)
        #expect(try await DecodedVideo(second).markers.count == 10)
    }

    @Test func aFileThatAppearsWhileSavingIsNotReplaced() throws {
        let destination = try destination()
        let taken = destination.folder.appending(path: "My Video.mp4")
        let finished = folder.url.appending(path: "finished.mp4")
        try Data("someone else's".utf8).write(to: taken)
        try Data("ours".utf8).write(to: finished)
        let published = try MovieSaver.publish(finished, to: destination, protecting: [])
        #expect(try String(contentsOf: taken, encoding: .utf8) == "someone else's")
        #expect(try String(contentsOf: published, encoding: .utf8) == "ours")
        #expect(published.lastPathComponent == "My Video 2.mp4")
    }

    @Test func confirmedReplacementReplaces() async throws {
        let destination = try destination(replacing: true)
        let existing = destination.folder.appending(path: "My Video.mp4")
        try Data("old".utf8).write(to: existing)
        let url = try await MovieSaver.save([try await clip()], to: destination)
        #expect(url == existing)
        #expect(try saved == ["My Video.mp4"])
        #expect(try await DecodedVideo(url).markers.count == 10)
    }

    enum Alias: CaseIterable { case samePath, otherLetterCase, symbolicLink, hardLink }

    @Test(arguments: Alias.allCases)
    func anOriginalIsNeverReplacedUnderAnyName(alias: Alias) async throws {
        var destination = try destination(replacing: true)
        let target = destination.folder.appending(path: "My Video.mp4")
        let made = try await clip()
        var original = made.url
        switch alias {
        case .samePath, .otherLetterCase:
            original = target
            try FileManager.default.moveItem(at: made.url, to: target)
            if alias == .otherLetterCase { destination.name = "MY video" }
        case .symbolicLink:
            try FileManager.default.createSymbolicLink(at: target, withDestinationURL: original)
        case .hardLink:
            try FileManager.default.linkItem(at: original, to: target)
        }
        let clip = Clip(media: .video(original), duration: made.duration, frameDuration: made.frameDuration)
        let before = try Data(contentsOf: original)
        #expect(await failure(of: clip, to: destination) as? SaveProblem == .wouldReplaceOriginal)
        #expect(try Data(contentsOf: original) == before)
        #expect(try saved == ["My Video.mp4"])
    }

    private func failure(of clip: Clip, to destination: MovieSaver.Destination, protecting: [URL] = []) async -> (any Error)? {
        do { _ = try await MovieSaver.save([clip], to: destination, protecting: protecting) } catch { return error }
        return nil
    }

    @Test func anOriginalNoLongerInThePlanIsStillProtected() async throws {
        let used = try await clip(), removed = try await clip()
        let destination = try destination(replacing: true)
        try FileManager.default.linkItem(at: removed.url, to: destination.folder.appending(path: "My Video.mp4"))
        #expect(await failure(of: used, to: destination, protecting: [removed.url]) as? SaveProblem == .wouldReplaceOriginal)
    }

    @Test func aFailedSaveLeavesNothingBehindAndWorksWhenTriedAgain() async throws {
        let clip = try await clip(), destination = try destination()
        let hidden = folder.url.appending(path: "elsewhere.mov")
        try FileManager.default.moveItem(at: clip.url, to: hidden)
        #expect(await failure(of: clip, to: destination) as? ClipProblem == .missing)
        #expect(try saved == [])
        try FileManager.default.moveItem(at: hidden, to: clip.url)
        _ = try await MovieSaver.save([clip], to: destination)
        #expect(try saved == ["My Video.mp4"])
    }

    @Test func aFolderThatCannotBeWrittenFailsCleanly() async throws {
        let clip = try await clip(), destination = try destination()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: destination.folder.path)
        #expect(await failure(of: clip, to: destination) as? SaveProblem == .failed)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.folder.path)
        #expect(try saved == [])
    }

    @Test func aDamagedOriginalFailsPartWayAndLeavesNothingBehind() async throws {
        let clip = try await clip(frames: 300), destination = try destination()
        // Wipe the middle of the pictures but keep the file's index, so trouble starts after saving has begun.
        let handle = try FileHandle(forUpdating: clip.url)
        let size = try handle.seekToEnd()
        try handle.seek(toOffset: size / 4)
        try handle.write(contentsOf: Data(count: Int(size / 4)))
        try handle.close()
        #expect(await failure(of: clip, to: destination) as? SaveProblem == .failed)
        #expect(try saved == [])
    }

    @Test func stoppingASaveLeavesNothingBehind() async throws {
        let clip = try await clip(frames: 300), destination = try destination()
        let (steps, continuation) = AsyncStream.makeStream(of: Double.self)
        let task = Task { try await MovieSaver.save([clip, clip, clip], to: destination) { continuation.yield($0) } }
        for await step in steps where step > 0 { break }
        #expect(try saved.count == 1) // the unfinished work, hidden from the user
        #expect(try saved[0].hasPrefix("."))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try saved == [])
    }

    @Test(arguments: [MovieSaver.Stage.finishing, .publishing])
    func stoppingLateStillLeavesNothingBehind(stage: MovieSaver.Stage) async throws {
        let clip = try await clip(), destination = try destination()
        let task = Task {
            try await MovieSaver.save([clip], to: destination, progress: { _ in }) { reached in
                if reached == stage { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try saved == [])
    }

    @Test func stoppingWhileTheFileIsBeingFinishedLeavesNothingBehind() async throws {
        let clip = try await clip(frames: 60), destination = try destination()
        let (stages, continuation) = AsyncStream.makeStream(of: MovieSaver.Stage.self)
        let task = Task {
            try await MovieSaver.save([clip], to: destination, progress: { _ in }) { continuation.yield($0) }
        }
        for await stage in stages where stage == .finishing { break }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try saved == [])
    }

    @Test func stoppingAfterTheFileHasItsNameStillReportsIt() async throws {
        let clip = try await clip(), destination = try destination()
        let task = Task {
            try await MovieSaver.save([clip], to: destination, progress: { _ in }) { reached in
                if reached == .published { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        #expect(try await task.value.lastPathComponent == "My Video.mp4")
        #expect(try saved == ["My Video.mp4"])
    }

    @Test func aSaveStoppedBeforeItStartsDoesNothing() async throws {
        let clip = try await clip(), destination = try destination()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await MovieSaver.save([clip], to: destination, progress: { _ in }) { _ in
                Issue.record("work went on after it was stopped")
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try saved == [])
    }

    @Test func progressRisesToTheEnd() async throws {
        let (steps, continuation) = AsyncStream.makeStream(of: Double.self)
        _ = try await MovieSaver.save([try await clip()], to: destination()) { continuation.yield($0) }
        continuation.finish()
        let all = await steps.reduce(into: []) { $0.append($1) }
        #expect(all == all.sorted())
        #expect(all.last == 1)
    }
}
