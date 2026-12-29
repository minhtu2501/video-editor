import AVFoundation
import Foundation
import Testing
@testable import EditorCore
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

    /// The player shows 30 pictures per second. When the video has more, some are never on screen, and its clock is
    /// mostly between two that are. A mark has to mean the picture the user sees.
    @Test(arguments: [false, true])
    func marksMeanThePictureOnScreen(isUneven: Bool) async throws {
        let fixture = isUneven ? Fixture(frameDuration: CMTime(value: 10, timescale: 600), frames: 90, stretch: Fixture.phoneRhythm)
            : Fixture(frameDuration: CMTime(value: 1, timescale: 60), frames: 180)
        let model = AppModel(), player = model.player
        await model.open([try await fixture.write(in: folder)])
        model.show(.pick)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        let deadline = ContinuousClock.now + .seconds(30)
        while player.state != .ready, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(player.player.currentItem).add(output)

        func pictureOnScreen() async throws -> Marker {
            var picture: CVPixelBuffer?
            while picture == nil, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100)) // whatever is still on its way
                picture = output.copyPixelBuffer(forItemTime: player.player.currentTime(), itemTimeForDisplay: nil)
            }
            return Marker(reading: try #require(picture), in: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        }

        for (start, end) in [(0.5167, 1.2835), (0.27, 0.95), (0.6499, 1.1499), (1.0834, 1.3167), (0.4, 1.0)] {
            player.seek(to: CMTime(seconds: start, preferredTimescale: 90_000))
            model.keepFromHere()
            let first = try await pictureOnScreen()
            player.seek(to: CMTime(seconds: end, preferredTimescale: 90_000))
            #expect(model.canStopKeepingHere)
            model.stopKeepingHere()
            let next = try await pictureOnScreen()

            let clip = try #require(model.currentClip), kept = clip.keptRanges[0]
            #expect(kept.start == clip.pictureStarts[first.frame], "\(start)")
            #expect(kept.end == clip.pictureStarts[next.frame], "\(end)")
            let url = folder.url.appending(path: "\(UUID()).mp4")
            try await MovieWriter.write(try await Assembly([clip]), to: url) { _ in }
            let saved = try await DecodedVideo(url).markers
            #expect(saved.first == first)
            #expect(saved.allSatisfy { $0.frame < next.frame })
            model.remove(clip.moments[0])
        }

        // The same after pausing wherever the video happens to be.
        player.startOver()
        while player.player.currentTime().seconds < 0.4, ContinuousClock.now < deadline { await Task.yield() }
        player.togglePlaying()
        let seen = try await pictureOnScreen()
        model.keepFromHere()
        #expect(model.currentClip?.keptRanges[0].start == model.currentClip?.pictureStarts[seen.frame])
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
