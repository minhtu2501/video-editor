import CoreMedia
import EditorCore
import Foundation
import Testing
@testable import VideoEditor

/// What the user sees when a save is stopped, by the button or by closing the window.
@MainActor @Suite(.serialized) struct AppModelTests {
    let folder = try! TemporaryFolder()

    private func modelWithOneVideo(frames: Int) async throws -> AppModel {
        let model = AppModel()
        await model.open([try await Fixture(frames: frames, sound: .init()).write(in: folder)])
        #expect(model.clips.count == 1)
        return model
    }

    private func startSaving(_ model: AppModel) throws -> URL {
        let movies = folder.url.appending(path: "Movies")
        try FileManager.default.createDirectory(at: movies, withIntermediateDirectories: true)
        model.save(to: .init(folder: movies, name: "My Video"))
        #expect(model.isSaving)
        return movies
    }

    private func names(in movies: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: movies.path) }

    @Test func stopSavingGoesBackToThePreviewAndLeavesNoFile() async throws {
        let model = try await modelWithOneVideo(frames: 300)
        let movies = try startSaving(model)
        while try names(in: movies).isEmpty { await Task.yield() }
        await model.stopSaving()
        #expect(!model.isSaving)
        #expect(model.step == .preview)
        #expect(model.hasUnsavedWork)
        #expect(try names(in: movies) == [])
    }

    @Test func closingWhileSavingStopsFirst() async throws {
        let model = try await modelWithOneVideo(frames: 300)
        let movies = try startSaving(model)
        while try names(in: movies).isEmpty { await Task.yield() }
        await model.closeAnyway()
        #expect(model.mayClose)
        #expect(!model.isSaving)
        #expect(try names(in: movies) == [])
    }

    @Test func stoppingTooLateShowsTheFinishedVideo() async throws {
        let model = try await modelWithOneVideo(frames: 10)
        let movies = try startSaving(model)
        // Named files are saved files, even if the window has not heard about it yet.
        while try !names(in: movies).contains("My Video.mp4") { await Task.yield() }
        await model.stopSaving()
        guard case .done(let url) = model.saving else { Issue.record("the saved video is not shown"); return }
        #expect(url.lastPathComponent == "My Video.mp4")
        #expect(!model.hasUnsavedWork)
    }

    /// There is nothing to pick from a photo, so that step only shows the videos.
    @Test func photosSkipPickingParts() async throws {
        let video = Fixture(frames: 10), photo = Fixture(id: 2)
        let model = AppModel()
        await model.open([try photo.writePhoto(in: folder), try await video.write(in: folder), try photo.writePhoto(in: folder),
                          try await video.write(in: folder)])
        #expect(model.clips.map(\.isPhoto) == [true, false, true, false])
        #expect(model.clips.map(model.number(of:)) == [1, 1, 2, 2])
        let photoID = model.clips[2].id
        model.showLonger(model.clips[2], by: 1)
        model.show(.pick)
        #expect(model.currentClip == model.clips[1])
        #expect(model.currentIndex == 0)
        model.showNeighbor(1)
        #expect(model.currentClip == model.clips[3])
        model.showNeighbor(1)
        #expect(model.currentClip == model.clips[3])
        // Undoing something about a photo goes to where photos are changed.
        model.undo()
        #expect(model.step == .choose)
        #expect(model.clips.first { $0.id == photoID }?.duration == CMTime(value: 5, timescale: 1))
    }

    @Test func photosAloneGoStraightToThePreviewAndBack() async throws {
        let model = AppModel()
        await model.open([try Fixture().writePhoto(in: folder)])
        model.show(.pick)
        #expect(model.step == .choose)
        model.show(.preview)
        #expect(model.step == .preview)
        model.goBackAndChange()
        #expect(model.step == .choose)
    }

    @Test func theNameCarriesTheDayOnTheUsersClock() throws {
        let justAfterMidnight = try Date("2026-12-28T17:01:00Z", strategy: .iso8601) // 00:01 on the 29th in Vietnam
        let vietnam = try #require(TimeZone(identifier: "Asia/Ho_Chi_Minh"))
        #expect(AppModel.videoName(on: justAfterMidnight, in: vietnam).hasSuffix(" 2026-12-29"))
    }

    @Test func aVideoLeftBehindCannotDisturbTheOneOnScreen() async throws {
        let missing = Clip(media: .video(folder.url.appending(path: "gone.mov")), duration: CMTime(value: 1, timescale: 1),
                           frameDuration: CMTime(value: 1, timescale: 30))
        let good = try await Fixture(frames: 30).clip(in: folder)
        let player = PlayerModel()
        player.load([missing])
        player.load([good])
        var seen: [PlayerModel.State] = []
        let deadline = ContinuousClock.now + .seconds(10)
        while seen.last != .ready, ContinuousClock.now < deadline {
            if seen.last != player.state { seen.append(player.state) }
            await Task.yield()
        }
        #expect(seen == [.loading, .ready])
    }
}
