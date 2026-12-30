import AVFoundation
import Foundation
import Testing
@testable import EditorCore
@testable import VideoEditor

/// Closing the app and opening it again, with files that may have changed in between.
@MainActor @Suite(.serialized) struct UnfinishedWorkTests {
    let folder = try! TemporaryFolder()

    private var file: URL { folder.url.appending(path: "support/unfinished.json") }
    /// The app as it is after being opened. The one before has to be closed first.
    private func openApp(reducesMotion: Bool = false) -> AppModel {
        AppModel(unfinished: UnfinishedWork(file: file), reducesMotion: { reducesMotion })
    }
    private func close(_ model: AppModel) { model.updates.handOver() }
    /// What would be offered if the app were closed now and opened again.
    private func offer(after model: AppModel) -> EditPlan? {
        close(model)
        let next = openApp()
        defer { close(next) }
        return next.workOfLastTime
    }

    /// Opens the app again and says yes. Stops the test, instead of all of them, if nothing was offered.
    private func carryOnInNewApp() async throws -> AppModel {
        let model = openApp()
        try #require(model.workOfLastTime?.clips.isEmpty == false)
        await model.carryOn()
        return model
    }

    /// A photo and a video with one part kept, in an order of the user's own.
    private func workOnSomething(in model: AppModel) async throws -> (photo: URL, video: URL) {
        let photo = try Fixture().writePhoto(in: folder), video = try await Fixture(frames: 60).write(in: folder)
        await model.open([photo])
        await model.open([video])
        model.move(model.clips[1], by: -1)
        model.showLonger(model.clips[1], by: 2)
        model.show(.pick)
        try await waitUntilReady(model.player)
        model.player.seek(to: CMTime(value: 1, timescale: 2))
        model.keepFromHere()
        return (photo, video)
    }

    private func waitUntilReady(_ player: PlayerModel) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while player.state != .ready, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(player.state == .ready)
    }

    private func waitForNews(in model: AppModel) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while model.rejections.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(!model.rejections.isEmpty)
    }

    @Test func everythingIsBackAfterCarryingOn() async throws {
        let before = openApp()
        #expect(before.workOfLastTime == nil)
        _ = try await workOnSomething(in: before)
        #expect(!before.wouldLoseWork) // so closing does not ask
        close(before)
        let model = openApp()
        #expect(model.workOfLastTime?.clips.count == 2)
        #expect(!model.canEdit) // until the question is answered
        await model.carryOn()
        #expect(model.workOfLastTime == nil)
        #expect(model.rejections.isEmpty)
        #expect(model.clips == before.clips)
        #expect(model.clips[0].keptRanges[0].start == CMTime(value: 1, timescale: 2))
        #expect(!model.canUndo)
        #expect(model.canEdit)
    }

    @Test func aMissingFileIsNamedAndTheRestIsKept() async throws {
        let before = openApp()
        let (photo, video) = try await workOnSomething(in: before)
        let away = folder.url.appending(path: "away.mov")
        try FileManager.default.moveItem(at: video, to: away)
        close(before)
        let model = try await carryOnInNewApp()
        #expect(model.rejections.map(\.name) == [video.friendlyName])
        #expect(model.rejections.map(\.problem) == [.missing])
        #expect(model.isAboutLastTime)
        #expect(model.clips.map(\.url) == [video, photo])
        #expect(model.troubles == [model.clips[0].id: .missing])

        // It is put back while the app is open: everything about it is still there.
        try FileManager.default.moveItem(at: away, to: video)
        await model.lookForFiles()
        #expect(model.troubles.isEmpty)
        #expect(model.clips == before.clips)

        // And the other way round.
        try FileManager.default.removeItem(at: photo)
        await model.lookForFiles()
        #expect(model.troubles == [model.clips[1].id: .missing])
        model.remove(model.clips[1])
        close(model)
        let next = try await carryOnInNewApp()
        #expect(next.clips.map(\.url) == [video])
        #expect(next.rejections.isEmpty)
    }

    /// The marks belong to one video. The length alone does not tell whether it still is that one.
    @Test(arguments: [Fixture(id: 2, frames: 12), Fixture(id: 2, frames: 60),
                      Fixture(frameDuration: CMTime(value: 20, timescale: 600), frames: 60, stretch: { CMTime(value: $0 % 2 == 0 ? 5 : -5, timescale: 600) })])
    func anotherVideoUnderTheSameNameIsKeptWhole(other: Fixture) async throws {
        let before = openApp()
        let (_, video) = try await workOnSomething(in: before)
        try FileManager.default.removeItem(at: video)
        try FileManager.default.moveItem(at: try await other.write(in: folder), to: video)
        close(before)
        let model = try await carryOnInNewApp()
        #expect(model.rejections.map(\.problem) == [.anotherVideo])
        #expect(model.troubles.isEmpty)
        #expect(model.clips[0].keptRanges == [CMTimeRange(start: .zero, duration: other.pictureEdges.last!)])
        #expect(model.clips[0].pictureStarts == other.pictureEdges.dropLast())
        // Told once.
        model.rejections = []
        await model.lookForFiles()
        #expect(model.rejections.isEmpty)
    }

    /// Whether the file is missing for a while first or not, and whichever screen the user is on.
    @Test(arguments: [false, true])
    func aVideoReplacedWhileTheAppIsOpenIsNoticedBeforeItsMarksAreUsed(isMissingFirst: Bool) async throws {
        let model = openApp()
        let (_, video) = try await workOnSomething(in: model)
        let marked = model.clips[0]
        try FileManager.default.removeItem(at: video)
        if isMissingFirst {
            model.show(.choose)
            await model.lookForFiles()
            while model.troubles.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
            #expect(model.troubles == [marked.id: .missing])
            #expect(model.rejections.isEmpty) // the list says it
        }
        try FileManager.default.moveItem(at: try await Fixture(id: 2, frames: 60).write(in: folder), to: video)
        // Neither preview nor saving use the old marks.
        await #expect(throws: ClipProblem.anotherVideo) { _ = try await Assembly([marked]) }
        await #expect(throws: ClipProblem.anotherVideo) { _ = try await MovieSaver.save([marked], to: .init(folder: folder.url, name: "x")) }
        model.show(.choose)
        try await waitForNews(in: model)
        #expect(model.rejections.map(\.problem) == [.anotherVideo])
        #expect(model.clips[0].isKeptInFull)
        _ = try await Assembly(model.clips)
        // Undoing does not bring the marks back.
        while model.canUndo { model.undo(); #expect(!model.clips.contains { !$0.isKeptInFull }) }
    }

    /// A copy put back in its place has another date, but it is the same video.
    @Test func theSameVideoPutBackKeepsItsMarks() async throws {
        let model = openApp()
        let (photo, video) = try await workOnSomething(in: model)
        let marks = model.clips[0].moments, copy = folder.url.appending(path: "copy.mov")
        try FileManager.default.copyItem(at: video, to: copy)
        try FileManager.default.removeItem(at: video)
        try FileManager.default.moveItem(at: copy, to: video)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: video.path)
        #expect(!model.clips[0].isFileUntouched)
        _ = try await Assembly(model.clips)
        model.show(.choose)
        while !model.clips[0].isFileUntouched { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.clips[0].moments == marks)
        // Nor is a copy of a photo another photo.
        let picture = try Data(contentsOf: photo)
        try FileManager.default.removeItem(at: photo)
        try picture.write(to: photo)
        #expect(!model.clips[1].isFileUntouched)
        _ = try await Assembly(model.clips)
        await model.lookForFiles()
        #expect(model.clips[1].isFileUntouched)
        #expect(model.clips[1].duration == CMTime(value: 7, timescale: 1))
        #expect(model.rejections.isEmpty)
        #expect(model.troubles.isEmpty)
    }

    /// Size and date do not tell videos apart. The other one either takes the place of the first or is written over it.
    @Test(arguments: [false, true])
    func anotherVideoOfTheSameSizeAndDateIsNoticed(isWrittenOver: Bool) async throws {
        let model = openApp()
        let (_, video) = try await workOnSomething(in: model)
        let marked = model.clips[0]
        var before = stat(), after = stat()
        try #require(stat(video.path, &before) == 0)
        // Filled up with a box that players skip.
        var other = try Data(contentsOf: try await Fixture(id: 2, frames: 12).write(in: folder))
        let missing = Int(before.st_size) - other.count
        try #require(missing >= 8)
        other += withUnsafeBytes(of: UInt32(missing).bigEndian) { Data($0) } + Data("free".utf8) + Data(count: missing - 8)
        if isWrittenOver {
            let file = try FileHandle(forWritingTo: video)
            try file.write(contentsOf: other)
            try file.close()
        } else {
            try FileManager.default.moveItem(at: video, to: folder.url.appending(path: "first.mov"))
            try other.write(to: video)
        }
        try #require(utimensat(AT_FDCWD, video.path, [before.st_atimespec, before.st_mtimespec], 0) == 0)
        try #require(stat(video.path, &after) == 0)
        #expect(after.st_size == before.st_size)
        #expect(after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec && after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec)
        #expect((after.st_ino == before.st_ino) == isWrittenOver)

        await #expect(throws: ClipProblem.anotherVideo) { _ = try await Assembly([marked]) }
        model.show(.choose)
        try await waitForNews(in: model)
        #expect(model.rejections.map(\.name) == [video.friendlyName])
        #expect(model.rejections.map(\.problem) == [.anotherVideo])
        #expect(model.clips[0].isKeptInFull)
    }

    private func replace(_ photo: URL, with other: Fixture) throws {
        try FileManager.default.removeItem(at: photo)
        try FileManager.default.moveItem(at: try other.writePhoto(in: folder), to: photo)
    }

    @Test func anotherPhotoUnderTheSameNameIsOnlyUsedOnceItIsChosen() async throws {
        let before = openApp()
        let (photo, video) = try await workOnSomething(in: before)
        let first = try Data(contentsOf: photo)
        try replace(photo, with: Fixture(id: 2))
        close(before)
        for _ in 0..<2 { // the same at every start
            let undecided = try await carryOnInNewApp()
            #expect(undecided.rejections.map(\.name) == [photo.friendlyName])
            #expect(undecided.rejections.map(\.problem) == [.anotherPhoto])
            #expect(undecided.isAboutLastTime)
            #expect(undecided.clips.map(\.id) == before.clips.map(\.id))
            #expect(undecided.clips.map(\.duration) == before.clips.map(\.duration))
            close(undecided)
        }
        let model = try await carryOnInNewApp()
        let id = model.clips[1].id
        #expect(model.troubles == [id: .anotherPhoto])
        await #expect(throws: ClipProblem.anotherPhoto) { _ = try await model.clips[1].thumbnail() }
        await #expect(throws: ClipProblem.anotherPhoto) { _ = try await Assembly(model.clips) }
        // Told once, but marked for as long as it lasts.
        model.rejections = []
        await model.lookForFiles()
        #expect(model.rejections.isEmpty)
        #expect(model.troubles == [id: .anotherPhoto])

        // The first one is put back.
        let other = folder.url.appending(path: "other.jpg")
        try FileManager.default.moveItem(at: photo, to: other)
        try first.write(to: photo)
        await model.lookForFiles()
        #expect(model.troubles.isEmpty)
        _ = try await Assembly(model.clips)

        // Or the other one is what the user wants, in its new place or in this one.
        for url in [other, photo] {
            if url == photo { try replace(photo, with: Fixture(id: 3)) }
            await model.use(url, for: id)
            #expect(model.rejections.isEmpty)
            #expect(model.troubles.isEmpty)
            #expect(model.clips.map(\.url) == [video, url])
            #expect(model.clips[1].id == id)
            #expect(model.clips[1].duration == CMTime(value: 7, timescale: 1))
            _ = try await model.clips[1].thumbnail()
            _ = try await Assembly(model.clips)
        }
        #expect(offer(after: model)?.clips.last?.duration == CMTime(value: 7, timescale: 1))
    }

    @Test func aPhotoReplacedAfterThePreviewIsNotSaved() async throws {
        let model = openApp()
        let (photo, _) = try await workOnSomething(in: model)
        model.show(.preview)
        try await waitUntilReady(model.player)
        model.show(.save)
        try replace(photo, with: Fixture(id: 2))
        let films = folder.url.appending(path: "films")
        try FileManager.default.createDirectory(at: films, withIntermediateDirectories: false)
        model.save(to: .init(folder: films, name: "My Video"))
        while model.isSaving { try await Task.sleep(for: .milliseconds(5)) }
        guard case .failed(ClipProblem.anotherPhoto) = model.saving else { Issue.record("\(model.saving as Any)"); return }
        #expect(try FileManager.default.contentsOfDirectory(atPath: films.path).isEmpty)
        // Going back leads to where it can be put right.
        model.goBackAndChange()
        #expect(model.step == .choose)
        try await waitForNews(in: model)
        #expect(model.rejections.map(\.name) == [photo.friendlyName])
        #expect(model.rejections.map(\.problem) == [.anotherPhoto])
        #expect(model.troubles == [model.clips[1].id: .anotherPhoto])
    }

    /// The app looks at the second file when the first one, just found missing, comes back.
    @Test func aFileThatComesBackDuringALookIsFound() async throws {
        let model = openApp()
        let (photo, video) = try await workOnSomething(in: model)
        let away = [video, photo].map { ($0, $0.appendingPathExtension("away")) }
        for (url, other) in away { try FileManager.default.moveItem(at: url, to: other) }
        @MainActor final class Seen { var isLooking = false }
        let seen = Seen()
        withObservationTracking { _ = model.troubles } onChange: {
            MainActor.assumeIsolated {
                for (url, other) in away { try? FileManager.default.moveItem(at: other, to: url) }
                Task { seen.isLooking = model.isLookingForFiles; await model.lookForFiles() }
            }
        }
        model.show(.choose)
        let deadline = ContinuousClock.now + .seconds(10)
        while !seen.isLooking || model.isLookingForFiles, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(seen.isLooking && model.troubles.isEmpty)
    }

    /// Such a file has to be refused before it is opened, because opening it would wait for a download. Nobody may open
    /// these ones, so trying would show as `noAccess`.
    @Test func aFileThatIsOnlyOnlineIsNotReadUntilItIsBack() async throws {
        let model = openApp()
        let (photo, video) = try await workOnSomething(in: model)
        let marks = model.clips[0].moments
        for (place, url) in [video, photo].enumerated() {
            let clip = model.clips[place]
            let loaded = try Photo(url: photo, file: model.clips[1].file)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
            try await URL.$standInsForOnlineFiles.withValue([url]) {
                await #expect(throws: ClipProblem.notOnThisMac) { _ = try await Assembly([clip]) }
                await #expect(throws: ClipProblem.notOnThisMac) { _ = try await clip.thumbnail() }
                if clip.isPhoto { #expect(throws: ClipProblem.notOnThisMac) { _ = try loaded.picture() } }
                model.show(.preview)
                while model.player.state == .loading { try await Task.sleep(for: .milliseconds(5)) }
                #expect(model.player.state == .failed(.notOnThisMac))
                model.save(to: .init(folder: folder.url, name: "My Video"))
                while model.isSaving { try await Task.sleep(for: .milliseconds(5)) }
                guard case .failed(ClipProblem.notOnThisMac) = model.saving else { Issue.record("\(model.saving as Any)"); return }
                model.goBackAndChange()
                #expect(model.step == .choose)
                let deadline = ContinuousClock.now + .seconds(10)
                while model.troubles.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
                #expect(model.troubles == [clip.id: .notOnThisMac])
            }
            // Downloaded.
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
            // Going back has started a look at every file. To that one the file stays online, as the stand-ins belong to its task.
            while model.isLookingForFiles { try await Task.sleep(for: .milliseconds(5)) }
            await model.lookForFiles()
            #expect(model.troubles.isEmpty)
            _ = try await Assembly(model.clips)
        }
        #expect(model.clips[0].moments == marks)
        // What comes back may be something else.
        try replace(photo, with: Fixture(id: 2))
        await #expect(throws: ClipProblem.anotherPhoto) { _ = try await Assembly(model.clips) }
    }

    /// Draws a picture the way the preview does.
    private nonisolated func draw(_ assembly: Assembly, at time: CMTime) async throws {
        let pictures = AVAssetImageGenerator(asset: assembly.composition)
        pictures.videoComposition = assembly.videoComposition
        _ = try await pictures.image(at: time)
    }

    /// A photo is only read when its turn comes, which can be long after a save or a preview has begun.
    @Test func aPhotoReplacedDuringASaveOrPreviewIsNotShown() async throws {
        let photo = try Fixture().writePhoto(in: folder)
        let clips = [try await Fixture(frames: 60).clip(in: folder), try await Clip(at: photo)]
        let assembly = try await Assembly(clips), turn = CMTime(value: 4, timescale: 1)
        try await draw(assembly, at: turn)
        let player = PlayerModel()
        player.load(clips)
        try await waitUntilReady(player)
        // Without a window, nothing would be drawn.
        player.player.currentItem?.add(AVPlayerItemVideoOutput())
        try replace(photo, with: Fixture(id: 2))
        await #expect(throws: ClipProblem.anotherPhoto) {
            try await MovieWriter.write(assembly, to: folder.url.appending(path: "x.mp4")) { _ in }
        }
        await #expect(throws: (any Error).self) { try await draw(assembly, at: turn) }
        // The preview says why, although the player just goes on.
        player.seek(to: turn)
        let deadline = ContinuousClock.now + .seconds(10)
        while player.state == .ready, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(player.state == .failed(.anotherPhoto))
        // That is over once something else is played.
        player.load([clips[0]])
        try await waitUntilReady(player)
    }

    @Test func aFileThatMayNotBeOpenedOrWasMovedCanBeChosenAgain() async throws {
        let before = openApp()
        let (photo, video) = try await workOnSomething(in: before)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: video.path)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: photo.path)
        close(before)
        let model = try await carryOnInNewApp()
        #expect(model.rejections.map(\.problem) == [.noAccess, .noAccess])
        #expect(model.clips.map(\.id) == before.clips.map(\.id))
        await #expect(throws: ClipProblem.noAccess) { _ = try await Assembly(model.clips) }

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: photo.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: video.path)
        let moved = folder.url.appending(path: "moved.mov")
        try FileManager.default.moveItem(at: video, to: moved)
        await model.use(moved, for: model.clips[0].id)
        await model.use(photo, for: model.clips[1].id)
        #expect(model.rejections.isEmpty)
        #expect(model.troubles.isEmpty)
        #expect(model.clips.map(\.url) == [moved, photo])
        #expect(model.clips[0].moments == before.clips[0].moments)
        #expect(offer(after: model)?.clips.map(\.url) == [moved, photo])

        // The wrong kind of file changes nothing, and another video is told apart.
        await model.use(photo, for: model.clips[0].id)
        #expect(model.rejections.map(\.problem) == [.unsupported])
        #expect(model.clips[0].url == moved)
        await model.use(try await Fixture(id: 2, frames: 60).write(in: folder), for: model.clips[0].id)
        #expect(model.rejections.map(\.problem) == [.anotherVideo])
        #expect(model.clips[0].isKeptInFull)
    }

    /// Whether or not the app is allowed to open a file does not always show from outside.
    @Test(arguments: [true, false]) func theListSaysWhatStoppedAPreviewOrASave(isSaving: Bool) async throws {
        let model = openApp()
        let (_, video) = try await workOnSomething(in: model)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: video.path)
        if isSaving {
            model.save(to: .init(folder: folder.url, name: "My Video"))
            while model.isSaving { try await Task.sleep(for: .milliseconds(5)) }
            guard case .failed(ClipProblem.noAccess) = model.saving else { Issue.record("\(model.saving as Any)"); return }
        } else {
            model.show(.preview)
            while model.player.state == .loading { try await Task.sleep(for: .milliseconds(5)) }
            #expect(model.player.state == .failed(.noAccess))
        }
        model.show(.choose)
        while model.troubles.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.troubles == [model.clips[0].id: .noAccess])
        #expect(!model.clips[0].isKeptInFull)
    }

    /// The app can be opened twice, although only on purpose. The second one never touches what the first one keeps.
    @Test func twoOpenAppsDoNotOverwriteEachOther() async throws {
        let first = openApp()
        await first.open([try Fixture().writePhoto(in: folder)])
        let second = openApp()
        #expect(!second.isAskingAboutLastTime) // the first one is still busy with it
        await second.open([try Fixture(id: 2).writePhoto(in: folder)])
        #expect(second.isKeepingWorkImpossible) // the list says so
        #expect(second.wouldLoseWork) // and closing asks
        first.showLonger(first.clips[0], by: 1)
        #expect(!first.wouldLoseWork)
        // The second one empties its list, then saves its video.
        second.remove(second.clips[0])
        second.undo()
        second.save(to: .init(folder: folder.url, name: "Second"))
        while second.isSaving { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!second.wouldLoseWork)
        #expect(offer(after: first)?.clips.map(\.duration.seconds) == [6])
        // Even once the first one is closed, its work waits for the next start.
        second.showLonger(second.clips[0], by: 1)
        #expect(second.wouldLoseWork)
        second.startNewVideo()
        #expect(offer(after: second)?.clips.map(\.duration.seconds) == [6])
    }

    /// A process that is being started has a copy of all open files for a moment, and with it the lock.
    @Test func closingLetsGoOfTheWorkEvenWhileAProcessIsBeingStarted() async throws {
        let first = openApp()
        await first.open([try Fixture().writePhoto(in: folder)])
        var place = stat(), other = stat()
        try #require(stat(file.deletingLastPathComponent().path, &place) == 0)
        let copies = (0..<getdtablesize()).filter { fstat($0, &other) == 0 && other.st_ino == place.st_ino && other.st_dev == place.st_dev }.map { dup($0) }
        defer { copies.forEach { Darwin.close($0) } }
        #expect(copies.count == 1)
        #expect(offer(after: first)?.clips.count == 1)
    }

    @Test func aSecondAppMayKeepItsWorkOnceTheFirstHasLeftNothing() async throws {
        let first = openApp(), second = openApp()
        await second.open([try Fixture().writePhoto(in: folder)])
        #expect(second.wouldLoseWork)
        close(first)
        second.showLonger(second.clips[0], by: 1)
        #expect(!second.wouldLoseWork)
        #expect(offer(after: second)?.clips.count == 1)
    }

    /// Nothing may be replaced while it cannot be read.
    @Test(arguments: [#"{"version":1,"plan":{"cli"#, #"{"version":2,"plan":{"clips":[]}}"#, #"{"version":1,"plan":{"clips":[]}}"#, "", "foreign"])
    func anUnreadableFileIsSetAsideAndTheUserIsTold(text: String) async throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        for _ in 0..<2 { // the same at every start
            let undecided = openApp()
            #expect(undecided.isLastWorkUnreadable)
            #expect(!undecided.canEdit)
            undecided.startFresh()
            #expect(undecided.canEdit)
            close(undecided)
        }
        #expect(try Data(contentsOf: file) == Data(text.utf8))
        let model = openApp()
        model.startFresh()
        await model.open([try Fixture().writePhoto(in: folder)])
        #expect(!model.wouldLoseWork)
        #expect(offer(after: model)?.clips.count == 1)
        model.remove(model.clips[0])
        let left = try FileManager.default.contentsOfDirectory(at: file.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        #expect(left.count == 1)
        #expect(try Data(contentsOf: left[0]) == Data(text.utf8))
    }

    @Test func aFileThatMayNotBeReadIsNotTakenForNothing() async throws {
        let before = openApp()
        await before.open([try Fixture().writePhoto(in: folder)])
        close(before)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let model = openApp()
        #expect(model.isLastWorkUnreadable)
    }

    @Test func onlyPlansThatMakeSenseAreUsed() async throws {
        var clip = Clip(media: .video(folder.url), duration: CMTime(value: 10, timescale: 1), pictureStarts: [])
        func isFound(_ clips: Clip...) throws -> Bool {
            let work = UnfinishedWork(file: file)
            try? FileManager.default.removeItem(at: file)
            try work.keep(EditPlan(clips: clips))
            guard case .plan(let plan) = work.find() else { return false }
            return plan.clips.map(\.moments) == clips.map(\.moments)
        }
        func moment(_ start: Int64, _ end: Int64?) -> Moment {
            Moment(start: CMTime(value: start, timescale: 1), end: end.map { CMTime(value: $0, timescale: 1) })
        }
        for (moments, isSound) in [([], true), ([moment(1, 2), moment(3, nil)], true), ([moment(0, 10)], true), ([moment(2, 2)], false),
                                   ([moment(3, 2)], false), ([moment(-1, 2)], false), ([moment(9, 11)], false), ([moment(10, nil)], false),
                                   ([moment(1, nil), moment(2, nil)], false)] {
            clip.moments = moments
            #expect(try isFound(clip) == isSound, "\(moments)")
        }
        clip.moments = []
        #expect(try isFound(clip, clip) == false)
        #expect(try isFound(Clip(media: .video(folder.url), duration: .zero, pictureStarts: [])) == false)
        #expect(try isFound(Clip(media: .video(folder.url), duration: CMTime(value: 1, timescale: 0), pictureStarts: [])) == false)
        #expect(try isFound(Clip(photo: folder.url)))
        #expect(try isFound(Clip(media: .photo(folder.url), duration: CMTime(value: 99, timescale: 1), pictureStarts: [])) == false)
    }

    @Test func startingFreshOnlyForgetsOnceSomethingNewIsChosen() async throws {
        let before = openApp()
        let (photo, _) = try await workOnSomething(in: before)
        close(before)
        let undecided = openApp()
        undecided.startFresh()
        #expect(undecided.clips.isEmpty)
        #expect(undecided.canEdit)
        #expect(!undecided.wouldLoseWork)
        await undecided.open([folder.url.appending(path: "gone.jpg")])
        #expect(undecided.rejections.map(\.problem) == [.missing])
        #expect(!undecided.isAboutLastTime)
        close(undecided)
        let model = openApp()
        #expect(model.workOfLastTime?.clips.count == 2)
        model.startFresh()
        await model.open([photo])
        #expect(offer(after: model)?.clips.map(\.url) == [photo])
    }

    @Test func nothingIsLeftOnceTheVideoIsSavedOrTheListIsEmpty() async throws {
        let model = openApp()
        await model.open([try Fixture().writePhoto(in: folder)])
        #expect(offer(after: model) != nil)
        model.remove(model.clips[0])
        #expect(offer(after: model) == nil)
        model.undo()
        #expect(offer(after: model) != nil)

        model.save(to: .init(folder: folder.url, name: "My Video"))
        #expect(model.wouldLoseWork) // the video that is being saved
        while model.isSaving { try await Task.sleep(for: .milliseconds(5)) }
        guard case .done = model.saving else { Issue.record("not saved"); return }
        #expect(!model.wouldLoseWork)
        #expect(offer(after: model) == nil)
        // Going back and changing something is work again.
        model.goBackAndChange()
        model.showLonger(model.clips[0], by: 1)
        #expect(offer(after: model) == EditPlan(clips: model.clips.map { clip in
            var clip = clip
            clip.pictureStarts = []
            return clip
        }))
    }

    @Test func closingAsksWhenTheWorkCannotBeKept() async throws {
        try Data().write(to: folder.url.appending(path: "support")) // no folder can be made there
        let model = openApp()
        #expect(!model.wouldLoseWork)
        await model.open([try Fixture().writePhoto(in: folder)])
        #expect(model.wouldLoseWork)
        #expect(!model.isEverythingChosenKept)
    }

    @Test func theNameComesBackWithTheRest() async throws {
        let first = openApp()
        _ = try await workOnSomething(in: first)
        first.name = "Tết ở quê"
        close(first)
        let second = try await carryOnInNewApp()
        #expect(second.name == "Tết ở quê")
        second.name = second.suggestedName // back to the suggested one, which goes with the day
        close(second)
        let third = try await carryOnInNewApp()
        #expect(third.typedName == nil)
        third.startNewVideo()
        #expect(offer(after: third) == nil)
    }

    /// The video is saved. Then the user goes back and only gives it another name.
    @Test func aNewNameAfterSavingIsKept() async throws {
        let first = openApp()
        _ = try await workOnSomething(in: first)
        first.name = "Tết"
        let movies = folder.url.appending(path: "Movies")
        try FileManager.default.createDirectory(at: movies, withIntermediateDirectories: true)
        first.save(to: .init(folder: movies, name: "Tết"))
        first.name = "Tết ở quê" // even while the other one is being saved
        while first.isSaving { try await Task.sleep(for: .milliseconds(5)) }
        guard case .done(let url) = first.saving else { Issue.record("not saved"); return }
        #expect(!first.wouldLoseWork && FileManager.default.fileExists(atPath: file.path))
        first.goBack(to: .preview)
        first.name = "Tết"
        #expect(!first.wouldLoseWork && !FileManager.default.fileExists(atPath: file.path)) // exactly what is saved
        first.name = "Tết ở quê"
        #expect(offer(after: first)?.clips.map(\.moments) == first.clips.map(\.moments))
        let second = try await carryOnInNewApp()
        #expect(second.name == "Tết ở quê")
        second.save(to: .init(folder: movies, name: "Tết ở quê"))
        while second.isSaving { try await Task.sleep(for: .milliseconds(5)) }
        #expect(offer(after: second) == nil)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    /// Where nothing can be kept, closing has to ask.
    @Test func aNewNameThatCannotBeKeptIsNotLostSilently() async throws {
        let first = openApp(), model = openApp() // the second one may not write
        _ = try await workOnSomething(in: model)
        model.save(to: .init(folder: folder.url, name: "Tết"))
        while model.isSaving { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!model.wouldLoseWork)
        model.name = "Tết ở quê"
        #expect(model.wouldLoseWork)
        close(first)
    }

    /// What version 1.1 left behind has no name in it.
    @Test func workOfAnEarlierVersionIsStillFound() async throws {
        let first = openApp()
        _ = try await workOnSomething(in: first)
        close(first)
        var contents = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(contents["name"] == nil)
        #expect(contents["version"] as? Int == 1) // so an earlier version can read it as well
        contents = contents.filter { ["version", "plan"].contains($0.key) }
        var plan = try #require(contents["plan"] as? [String: Any])
        #expect(plan.removeValue(forKey: "look") != nil) // nor does it say how the video looks
        contents["plan"] = plan
        try JSONSerialization.data(withJSONObject: contents).write(to: file)
        let second = try await carryOnInNewApp()
        #expect(second.clips == first.clips)
        #expect(second.name == second.suggestedName)
        #expect(second.look == Look())
        // Whoever has asked the Mac for less motion gets none here either, and what was decided once stays that way.
        close(second)
        try JSONSerialization.data(withJSONObject: contents).write(to: file)
        let third = openApp(reducesMotion: true)
        await third.carryOn()
        #expect(third.look == Look(hasPhotoMotion: false) && third.clips == first.clips)
        third.changeLook { $0.title = "Tết" }
        #expect(offer(after: third)?.look.hasPhotoMotion == false)
    }
}
