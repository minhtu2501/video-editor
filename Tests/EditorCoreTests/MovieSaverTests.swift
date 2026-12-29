@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import EditorCore

@Suite(.serialized) struct MovieSaverTests {
    let folder = try! TemporaryFolder()

    private func clip(frames: Int = 10) async throws -> Clip { try await Fixture(frames: frames, sound: .init()).clip(in: folder) }
    private func destination(_ name: String = "My Video") throws -> MovieSaver.Destination {
        let url = folder.url.appending(path: "Movies")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return .init(folder: url, name: name)
    }
    private var saved: [String] {
        get throws { try FileManager.default.contentsOfDirectory(atPath: folder.url.appending(path: "Movies").path).sorted() }
    }

    @Test func savingTwiceMakesTwoFilesAndNothingElse() async throws {
        let clip = try await clip()
        let first = try await MovieSaver.save([clip], to: destination()).url
        let before = try Data(contentsOf: first)
        let second = try await MovieSaver.save([clip], to: destination()).url
        #expect(first.lastPathComponent == "My Video.mp4")
        #expect(second.lastPathComponent == "My Video 2.mp4")
        #expect(try saved == ["My Video 2.mp4", "My Video.mp4"])
        #expect(try Data(contentsOf: first) == before)
        #expect(try await DecodedVideo(second).markers.count == 10)
    }

    /// What the user reads before saving is what the video is called afterwards.
    @Test func theNameShownBeforehandIsTheNameItGets() async throws {
        let clip = try await clip()
        for expected in ["My Video", "My Video 2", "My Video 4"] {
            if expected == "My Video 4" { // a link that leads nowhere has the name all the same
                try FileManager.default.createSymbolicLink(at: folder.url.appending(path: "Movies/My Video 3.mp4"),
                                                           withDestinationURL: URL(filePath: "/nowhere"))
            }
            let shown = try destination().firstFree
            #expect(shown.name == expected)
            #expect(try await MovieSaver.save([clip], to: shown).url == shown.url)
        }
    }

    @Test func aFileThatAppearsWhileSavingIsNotReplaced() async throws {
        let clip = try await clip(), destination = try destination()
        let taken = destination.folder.appending(path: "My Video.mp4")
        let published = try await MovieSaver.save([clip], to: destination, progress: { _ in }) { stage in
            if stage == .publishing { try? Data("someone else's".utf8).write(to: taken) }
        }
        #expect(try String(contentsOf: taken, encoding: .utf8) == "someone else's")
        #expect(published.url.lastPathComponent == "My Video 2.mp4")
        #expect(try await DecodedVideo(published.url).markers.count == 10)
        #expect(try saved == ["My Video 2.mp4", "My Video.mp4"])
    }

    @Test func aFileThatAppearsBeforeTryingAgainIsNotReplaced() async throws {
        let clip = try await clip(), destination = try destination()
        let hidden = folder.url.appending(path: "elsewhere.mov"), taken = destination.folder.appending(path: "My Video.mp4")
        try FileManager.default.moveItem(at: clip.url, to: hidden)
        #expect(await failure(of: clip, to: destination) as? ClipProblem == .missing)
        try FileManager.default.moveItem(at: hidden, to: clip.url)
        try Data("someone else's".utf8).write(to: taken)
        #expect(try await MovieSaver.save([clip], to: destination).url.lastPathComponent == "My Video 2.mp4")
        #expect(try String(contentsOf: taken, encoding: .utf8) == "someone else's")
    }

    enum Alias: CaseIterable { case samePath, otherLetterCase, symbolicLink, hardLink }

    @Test(arguments: Alias.allCases)
    func anOriginalIsNeverReplacedUnderAnyName(alias: Alias) async throws {
        var destination = try destination()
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
        let clip = Clip(media: .video(original), duration: made.duration, pictureStarts: made.pictureStarts)
        let before = try Data(contentsOf: original)
        let url = try await MovieSaver.save([clip], to: destination).url
        #expect(url.lastPathComponent == destination.name + " 2.mp4")
        #expect(try Data(contentsOf: original) == before)
        #expect(try saved == [destination.name + " 2.mp4", "My Video.mp4"].sorted())
    }

    /// A long video, of which `FileStamp` only reads some places. The other file differs in one of the places in between, or in
    /// nothing at all.
    @Test(arguments: [false, true]) func anotherFileIsNeverTakenForTheSavedVideo(isExactCopy: Bool) async throws {
        let url = try destination().folder.appending(path: "My Video.mp4"), other = folder.url.appending(path: "other.mp4")
        var data = try Data(contentsOf: try await Fixture(frames: 30, fileType: .mp4).write(in: folder))
        let end = data.count
        data += withUnsafeBytes(of: UInt32(13_000_000).bigEndian) { Data($0) } + Data("free".utf8) + Data(count: 13_000_000 - 8) // unused room
        try data.write(to: url)
        let video = try #require(SavedVideo(finished: url)), stamp = try FileStamp(of: url)
        #expect(video.isThere)
        if !isExactCopy { data[end + 4_500_000] = 1 }
        try data.write(to: other)
        let date = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]!
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: other.path)
        #expect(rename(other.path, url.path) == 0)
        #expect(try stamp == FileStamp(of: url)) // which is why that one is not asked
        #expect(!video.isThere)
        await #expect(throws: ClipProblem.missing) { _ = try await video.poster() }
        #expect(try await DecodedVideo(url).markers.count == 30)
    }

    enum End: CaseIterable { case secondTry, givingUp, stopping }

    /// With much else going on, macOS sometimes stops handing over pictures, without an error, and never goes on.
    @Test(arguments: End.allCases) func aSaveThatGetsStuckComesToAnEnd(end: End) async throws {
        let clip = try await clip(), destination = try destination(), tries = Counter()
        let taken = destination.folder.appending(path: "My Video.mp4")
        try Data("someone else's".utf8).write(to: taken)
        let save = Task {
            try await MovieSaver.save([clip], to: destination, patience: end == .stopping ? 1000 : 1.5, assembling: { clips in
                var assembly = try await Assembly(clips)
                if tries.next() == 1 || end != .secondTry { assembly.videoComposition = FallsSilent.instead(of: assembly.videoComposition) }
                return assembly
            }, progress: { _ in }) { _ in }
        }
        switch end {
        case .secondTry:
            #expect(try await DecodedVideo(save.value.url).markers == (0..<10).map { Marker(clip: 1, frame: $0) })
        case .givingUp:
            await #expect(throws: SaveProblem.failed) { try await save.value }
        case .stopping:
            while !FallsSilent.isSilent { try await Task.sleep(for: .milliseconds(10)) }
            save.cancel()
            let stopped = ContinuousClock.now
            await #expect(throws: CancellationError.self) { try await save.value }
            #expect(.now - stopped < .seconds(10))
        }
        #expect(tries.next() == (end == .stopping ? 2 : 3))
        let there = end == .secondTry ? ["My Video 2.mp4", "My Video.mp4"] : ["My Video.mp4"]
        #expect(try saved == there)
        // What comes too late changes nothing.
        let late = FallsSilent.goOn()
        #expect(late > 0)
        try await Task.sleep(for: .seconds(1))
        #expect(try saved == there)
        #expect(try String(contentsOf: taken, encoding: .utf8) == "someone else's")
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func next() -> Int { lock.withLock { count += 1; return count } }
    }

    /// Draws three pictures and then never answers again, until it is told to go on.
    private final class FallsSilent: NSObject, AVVideoCompositing, @unchecked Sendable {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var held: [(owner: FallsSilent, request: AVAsynchronousVideoCompositionRequest)] = []
        static var isSilent: Bool { lock.withLock { !held.isEmpty } }

        static func instead(of composition: AVVideoComposition) -> AVVideoComposition {
            let changed = composition.mutableCopy() as! AVMutableVideoComposition
            changed.customVideoCompositorClass = Self.self
            return changed
        }

        /// How many had been waiting.
        static func goOn() -> Int {
            let held = lock.withLock {
                defer { self.held = [] }
                self.held.forEach { $0.owner.answers = .max }
                return self.held
            }
            held.forEach { $0.owner.composer.startRequest($0.request) }
            return held.count
        }

        private let composer = Composer()
        private var answers = 3
        var sourcePixelBufferAttributes: [String: any Sendable]? { composer.sourcePixelBufferAttributes }
        var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] { composer.requiredPixelBufferAttributesForRenderContext }
        func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}
        func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
            let isAnswered = Self.lock.withLock {
                guard answers > 0 else { Self.held.append((self, request)); return false }
                answers -= 1
                return true
            }
            if isAnswered { composer.startRequest(request) }
        }
    }

    /// Most USB sticks: they have no way to name a file without risking the one already there.
    @Test func aDiskThatCannotNameFilesSafelyIsRefusedBeforeAnyWork() async throws {
        let clip = try await clip()
        let image = folder.url.appending(path: "stick.dmg").path, stick = folder.url.appending(path: "stick")
        try run("/usr/bin/hdiutil", "create", "-quiet", "-size", "40m", "-fs", "ExFAT", "-volname", "STICK", image)
        try run("/usr/bin/hdiutil", "attach", "-quiet", "-nobrowse", "-mountpoint", stick.path, image)
        defer { try? run("/usr/bin/hdiutil", "detach", "-quiet", "-force", stick.path) }
        let taken = stick.appending(path: "My Video.mp4")
        try Data("already here".utf8).write(to: taken)
        for name in ["My Video", "Another"] {
            await #expect(throws: SaveProblem.unsafeFolder) {
                try await MovieSaver.save([clip], to: .init(folder: stick, name: name), progress: { _ in }) { _ in
                    Issue.record("the whole video was made before refusing")
                }
            }
        }
        #expect(try String(contentsOf: taken, encoding: .utf8) == "already here")
        let names = try FileManager.default.contentsOfDirectory(atPath: stick.path)
        #expect(names.filter { $0.hasSuffix(".mp4") && !$0.hasPrefix("._") || $0.hasPrefix(".unfinished") } == ["My Video.mp4"])
    }

    private func run(_ tool: String, _ arguments: String...) throws {
        let process = try Process.run(URL(filePath: tool), arguments: arguments)
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
    }

    private func failure(of clip: Clip, to destination: MovieSaver.Destination) async -> (any Error)? {
        do { _ = try await MovieSaver.save([clip], to: destination) } catch { return error }
        return nil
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

    /// macOS sometimes never says that a file it was finishing has been given up.
    @Test(.timeLimit(.minutes(1))) func stoppingWhileTheFileIsFinishedNeverGetsStuck() async throws {
        let clip = try await clip(frames: 3), destination = try destination()
        for _ in 0..<60 {
            let task = Task {
                try await MovieSaver.save([clip], to: destination, progress: { _ in }) { reached in
                    if reached == .finishing { withUnsafeCurrentTask { $0?.cancel() } }
                }
            }
            await #expect(throws: CancellationError.self) { try await task.value }
        }
        #expect(try saved == [])
    }

    /// The first moments matter most: that is when stopping once got stuck forever.
    @Test(.timeLimit(.minutes(1))) func stoppingAtAnyMomentIsQuick() async throws {
        let clip = try await clip(frames: 300), destination = try destination()
        for milliseconds in 0..<60 {
            let task = Task { try await MovieSaver.save([clip], to: destination) }
            try await Task.sleep(for: .milliseconds(milliseconds))
            task.cancel()
            let stopped = ContinuousClock.now
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(ContinuousClock.now - stopped < .seconds(2))
        }
        #expect(try saved == [])
    }

    @Test func stoppingWhileLookingForAFreeNameLeavesOnlyTheOldFiles() async throws {
        let clip = try await clip(), destination = try destination()
        for name in ["My Video.mp4", "My Video 2.mp4"] {
            try Data("old".utf8).write(to: destination.folder.appending(path: name))
        }
        let task = Task {
            var tries = 0
            return try await MovieSaver.save([clip], to: destination, progress: { _ in }) { reached in
                if reached == .publishing { tries += 1 }
                if tries == 3 { withUnsafeCurrentTask { $0?.cancel() } } // the third name is free
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try saved == ["My Video 2.mp4", "My Video.mp4"])
    }

    @Test func stoppingAfterTheFileHasItsNameStillReportsIt() async throws {
        let clip = try await clip(), destination = try destination()
        let task = Task {
            try await MovieSaver.save([clip], to: destination, progress: { _ in }) { reached in
                if reached == .published { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        #expect(try await task.value.url.lastPathComponent == "My Video.mp4")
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

    @Test(arguments: [("Tết ở quê", "Tết ở quê"), ("  Tết  ", "Tết"), ("1/1/2026 10:30", "1-1-2026 10-30"), ("Hai\ndòng\tchữ", "Hai dòng chữ"),
                      ("Tết.mp4", "Tết"), ("Tết.MP4.mp4 ", "Tết"), (".tết", "tết"), ("..", nil), ("", nil), (" \n", nil), (".mp4", nil),
                      ("../../etc", "-..-etc"), ("Bà 80 tuổi! 🎂", "Bà 80 tuổi! 🎂")])
    func typedNamesBecomeNamesOfFiles(typed: String, name: String?) {
        #expect(MovieSaver.Destination.cleanName(typed) == name)
    }

    /// To Swift, a letter and the accents behind it are one. To the disk, a "/" with an accent is still a "/".
    @Test(arguments: ["Test/\u{301}name", "a:\u{301}b", "a/\u{200D}b", ".\u{301}hidden", ".\u{A0} .", ".\u{A0}.Tết", "\u{200B}.a",
                      "\u{301}/", "../\u{302}../x", "a\u{2028}\u{301}b", " .\u{3000}. mp4", "x\u{A0}.mp4"])
    func whateverIsTypedBecomesOneVisibleFileInTheChosenFolder(typed: String) async throws {
        let folder = try destination().folder, name = MovieSaver.Destination.cleanName(typed) ?? "Suggested"
        #expect(!name.unicodeScalars.contains { $0 == "/" || $0 == ":" })
        // Saving there would go wrong if a separator were left.
        try FileManager.default.createDirectory(at: folder.appending(path: "Test"), withIntermediateDirectories: false)
        let url = try await MovieSaver.save([try await clip()], to: .init(folder: folder, name: name)) { _ in }.url
        let visible = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        #expect(visible.map(\.lastPathComponent).sorted() == ["Test", url.lastPathComponent].sorted())
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "Test").path).isEmpty)
    }

    @Test func aVeryLongNameIsCutBetweenLettersAndCanBeSaved() async throws {
        let name = try #require(MovieSaver.Destination.cleanName(String(repeating: "ễ", count: 300)))
        #expect(name.utf8.count <= 200 && name.allSatisfy { $0 == "ễ" })
        let destination = MovieSaver.Destination(folder: try destination().folder, name: name)
        let clip = try await clip()
        #expect(try await MovieSaver.save([clip], to: destination) { _ in }.url.lastPathComponent == name + ".mp4")
        #expect(try await MovieSaver.save([clip], to: destination) { _ in }.url.lastPathComponent == name + " 2.mp4")
    }
}
