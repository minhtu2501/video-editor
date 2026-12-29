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
    private func openApp() -> AppModel { AppModel(unfinished: UnfinishedWork(file: file)) }
    private func close(_ model: AppModel) { model.updates.handOver() }
    /// What would be offered if the app were closed now and opened again.
    private func offer(after model: AppModel) -> EditPlan? {
        close(model)
        let next = openApp()
        defer { close(next) }
        return next.workOfLastTime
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
        let model = openApp()
        await model.carryOn()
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
        let next = openApp()
        await next.carryOn()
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
        let model = openApp()
        await model.carryOn()
        #expect(model.rejections.map(\.problem) == [.changed])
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
        await #expect(throws: ClipProblem.changed) { _ = try await Assembly([marked]) }
        await #expect(throws: ClipProblem.changed) { _ = try await MovieSaver.save([marked], to: .init(folder: folder.url, name: "x")) }
        model.show(.choose)
        while model.rejections.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.rejections.map(\.problem) == [.changed])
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
        // Nothing is lost when a photo is another one. It is still shown as long as the user said.
        try FileManager.default.removeItem(at: photo)
        try FileManager.default.moveItem(at: try Fixture(id: 2).writePhoto(in: folder), to: photo)
        while !model.clips[1].isFileUntouched { await model.lookForFiles() }
        #expect(model.clips[1].duration == CMTime(value: 7, timescale: 1))
        #expect(model.rejections.isEmpty)
    }

    @Test func aFileThatMayNotBeOpenedOrWasMovedCanBeChosenAgain() async throws {
        let before = openApp()
        let (photo, video) = try await workOnSomething(in: before)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: video.path)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: photo.path)
        close(before)
        let model = openApp()
        await model.carryOn()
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
        #expect(model.rejections.map(\.problem) == [.changed])
        #expect(model.clips[0].isKeptInFull)
    }

    /// Taking away the permission leaves no trace in the file, so only opening it shows it.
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
}
