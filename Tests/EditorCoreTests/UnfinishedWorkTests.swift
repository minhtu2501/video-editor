import AVFoundation
import Foundation
import Testing
@testable import EditorCore
@testable import VideoEditor

/// Closing the app and opening it again, with files that may have changed in between.
@MainActor @Suite(.serialized) struct UnfinishedWorkTests {
    let folder = try! TemporaryFolder()

    private var file: URL { folder.url.appending(path: "support/unfinished.json") }
    /// The app as it is after being opened.
    private func openApp() -> AppModel { AppModel(unfinished: UnfinishedWork(file: file)) }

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
        let next = openApp()
        await next.carryOn()
        #expect(next.clips.map(\.url) == [video])
        #expect(next.rejections.isEmpty)
    }

    @Test func anotherVideoUnderTheSameNameIsKeptWhole() async throws {
        let (_, video) = try await workOnSomething(in: openApp())
        try FileManager.default.removeItem(at: video)
        try FileManager.default.moveItem(at: try await Fixture(id: 2, frames: 12).write(in: folder), to: video)
        let model = openApp()
        await model.carryOn()
        #expect(model.rejections.map(\.problem) == [.changed])
        #expect(model.troubles.isEmpty)
        #expect(model.clips[0].keptRanges == [CMTimeRange(start: .zero, duration: CMTime(value: 12, timescale: 30))])
    }

    @Test func startingFreshOnlyForgetsOnceSomethingNewIsChosen() async throws {
        let (photo, _) = try await workOnSomething(in: openApp())
        let undecided = openApp()
        undecided.startFresh()
        #expect(undecided.clips.isEmpty)
        #expect(undecided.canEdit)
        #expect(!undecided.wouldLoseWork)
        await undecided.open([folder.url.appending(path: "gone.jpg")])
        #expect(undecided.rejections.map(\.problem) == [.missing])
        #expect(!undecided.isAboutLastTime)
        let model = openApp()
        #expect(model.workOfLastTime?.clips.count == 2)
        model.startFresh()
        await model.open([photo])
        #expect(openApp().workOfLastTime?.clips.map(\.url) == [photo])
    }

    @Test func nothingIsLeftOnceTheVideoIsSavedOrTheListIsEmpty() async throws {
        let model = openApp()
        await model.open([try Fixture().writePhoto(in: folder)])
        #expect(openApp().workOfLastTime != nil)
        model.remove(model.clips[0])
        #expect(openApp().workOfLastTime == nil)
        model.undo()
        #expect(openApp().workOfLastTime != nil)

        model.save(to: .init(folder: folder.url, name: "My Video"))
        #expect(model.wouldLoseWork) // the video that is being saved
        while model.isSaving { try await Task.sleep(for: .milliseconds(5)) }
        guard case .done = model.saving else { Issue.record("not saved"); return }
        #expect(!model.wouldLoseWork)
        #expect(openApp().workOfLastTime == nil)
        // Going back and changing something is work again.
        model.goBackAndChange()
        model.showLonger(model.clips[0], by: 1)
        #expect(openApp().workOfLastTime == EditPlan(clips: model.clips.map { clip in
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

    @Test func aDamagedOrForeignFileIsNoReasonToAsk() throws {
        let work = UnfinishedWork(file: file)
        try work.keep(EditPlan(clips: [Clip(photo: folder.url)]))
        #expect(work.find()?.clips.count == 1)
        for text in ["", "{", #"{"clips":[]}"#, #"{"clips":[{"id":1}]}"#, #"{"songs":[]}"#] {
            try Data(text.utf8).write(to: file)
            #expect(work.find() == nil, "\(text)")
        }
        try work.forget()
        try work.forget() // already gone
    }
}
