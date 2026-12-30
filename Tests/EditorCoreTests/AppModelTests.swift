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
        #expect(model.wouldLoseWork)
        #expect(try names(in: movies) == [])
    }

    /// A save that got stuck: what the window shows, and what is said.
    @Test func startingAgainIsShownAndSaid() async throws {
        let model = AppModel(), (steps, tell) = AsyncStream.makeStream(of: MovieSaver.Progress.self)
        model.saver = { _, _, progress in
            for await step in steps { progress(step) }
            throw SaveProblem.failed
        }
        model.save(to: .init(folder: folder.url, name: "x"))
        var before = MovieSaver.Progress(), said: [String?] = []
        for step in [MovieSaver.Progress(fraction: 0.8), .init(hasStartedAgain: true), .init(fraction: 0.3, hasStartedAgain: true),
                     .init(fraction: 0.98, hasStartedAgain: true), .init(fraction: nil, hasStartedAgain: true)] {
            tell.yield(step)
            while true {
                guard case .working(let shown) = model.saving else { Issue.record("no longer saving"); return }
                if shown == step { break }
                await Task.yield()
            }
            said.append(AppModel.news(in: step, after: before)?.key)
            before = step
        }
        #expect(said == ["Three quarters are done.", AppModel.startedAgain.key, "A quarter is done.", "Almost done…", AppModel.finishing.key])
        // Whoever only hears about the end still hears that much.
        #expect(AppModel.news(in: .init(fraction: nil), after: .init(fraction: 0.5))?.key == AppModel.finishing.key)
        #expect(AppModel.news(in: .init(fraction: nil, hasStartedAgain: true), after: .init(fraction: 0.5))?.key == AppModel.finishing.key)
        tell.finish()
        while model.isSaving { await Task.yield() }
        guard case .failed = model.saving else { Issue.record("\(model.saving as Any)"); return }
    }

    @Test func newsOfAnEarlierSaveNeverShowsUpInTheNext() async throws {
        let model = AppModel(), earlier = Earlier()
        model.saver = { _, _, progress in
            earlier.tell = progress
            progress(.init(fraction: 0.9))
            throw SaveProblem.failed
        }
        model.save(to: .init(folder: folder.url, name: "x"))
        while model.isSaving { await Task.yield() }
        model.saver = { _, _, _ in
            try await Task.sleep(for: .seconds(100))
            throw SaveProblem.failed
        }
        model.save(to: .init(folder: folder.url, name: "x"))
        earlier.tell?(.init(fraction: 0.95))
        for _ in 0..<1000 { await Task.yield() }
        guard case .working(let shown) = model.saving, shown == .init() else { Issue.record("\(model.saving as Any)"); return }
        await model.stopSaving()
        #expect(!model.isSaving)
    }

    private final class Earlier: @unchecked Sendable { var tell: (@Sendable (MovieSaver.Progress) -> Void)? }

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
        #expect(!model.wouldLoseWork)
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
        let deadline = ContinuousClock.now + .seconds(120)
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
        for (place, isPhoto) in [true, false, true, false].enumerated() where model.clips[place].isPhoto != isPhoto {
            model.move(model.clips[place...].first { $0.isPhoto == isPhoto }!.id, toPlaceOf: model.clips[place].id)
        }
        #expect(model.clips.map(\.isPhoto) == [true, false, true, false])
        #expect(model.clips.map { model.number(of: $0.id) } == [1, 2, 3, 4])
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

    @Test func chosenFilesComeInTheOrderOfTheirNames() async throws {
        let model = AppModel()
        let names = ["IMG_10.jpg", "IMG_9.jpg", "img_1.jpg", "IMG_2.jpg"]
        let urls = try names.map { name in
            let url = folder.url.appending(path: name)
            try FileManager.default.moveItem(at: try Fixture().writePhoto(in: folder), to: url)
            return url
        }
        await model.open(Array(urls[..<2]))
        #expect(model.clips.map(\.url.lastPathComponent) == ["IMG_9.jpg", "IMG_10.jpg"])
        // Files added later go to the end, and the order made by hand stays.
        model.move(model.clips[0], by: 1)
        await model.open(Array(urls[2...]))
        #expect(model.clips.map(\.url.lastPathComponent) == ["IMG_10.jpg", "IMG_9.jpg", "img_1.jpg", "IMG_2.jpg"])
        #expect(!model.isSorted(by: .name))
        model.sort(by: .name)
        #expect(model.isSorted(by: .name))
        #expect(model.clips.map(\.url.lastPathComponent) == ["img_1.jpg", "IMG_2.jpg", "IMG_9.jpg", "IMG_10.jpg"])
        model.undo()
        #expect(model.clips.map(\.url.lastPathComponent) == ["IMG_10.jpg", "IMG_9.jpg", "img_1.jpg", "IMG_2.jpg"])
    }

    /// Every kept part is a place to jump to, and the parts are named by where they come from.
    @Test func thePreviewGoesFromPartToPart() async throws {
        let model = AppModel(), player = model.player
        await model.open([try await Fixture(frames: 90).write(in: folder)])
        model.show(.pick)
        try await waitUntilReady(player)
        for (start, end) in [(0.0, 0.5), (1.0, 2.0)] {
            player.seek(to: CMTime(seconds: start, preferredTimescale: 600)); model.keepFromHere()
            player.seek(to: CMTime(seconds: end, preferredTimescale: 600)); model.stopKeepingHere()
        }
        await model.open([try Fixture().writePhoto(in: folder)])
        let ids = model.clips.map(\.id)
        model.show(.preview)
        try await waitUntilReady(player)
        #expect(player.pieces.map(\.clip) == [ids[0], ids[0], ids[1]])
        #expect(player.pieces.map(\.start.seconds) == [0, 0.5, 4.0 / 3]) // once the one before is gone
        #expect(player.duration.seconds == 6)
        #expect(player.currentPiece == 0)
        player.showPiece(1)
        #expect(player.currentPiece == 1)
        #expect(player.time.seconds == 0.5)
        player.showPiece(1)
        player.showPiece(1) // there is none
        #expect(player.currentPiece == 2)
        player.seek(to: CMTime(value: 1, timescale: 1)) // anywhere in between
        #expect(player.currentPiece == 1)
        player.showPiece(-1)
        #expect(player.time == .zero)
    }

    private func waitUntilReady(_ player: PlayerModel) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while player.state != .ready, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(player.state == .ready)
    }

    @Test func timesReadTheSameInFiguresAndInWords() {
        #expect([0, 0.4, 11.97, 59.6, 75, 3725].map { CMTime(seconds: $0, preferredTimescale: 600).onTheClock }
                == ["0:00", "0:00", "0:12", "1:00", "1:15", "1:02:05"])
        #expect(CMTime(seconds: 11.97, preferredTimescale: 600).inWords.contains("12"))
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

    /// After a failure, too, the user first sees where the video would go, and only then saves.
    @Test func nothingIsSavedElsewhereBeforeThePlaceIsShown() async throws {
        let model = try await modelWithOneVideo(frames: 10)
        let movies = folder.url.appending(path: "Movies")
        func finish() async throws { while model.isSaving { try await Task.sleep(for: .milliseconds(5)) } }
        model.use(folder: folder.url.appending(path: "gone"))
        model.save()
        try await finish()
        guard case .failed = model.saving else { Issue.record("saved into nowhere"); return }
        try FileManager.default.createDirectory(at: movies, withIntermediateDirectories: true)
        model.use(folder: movies)
        guard case .failed = model.saving else { Issue.record("saved without asking"); return }
        #expect(model.destination.folder == movies)
        let day = model.destination.name
        #expect(try names(in: movies) == [])
        // Something else takes the shown name at the last moment.
        try Data("mine".utf8).write(to: movies.appending(path: day + ".mp4"))
        model.save()
        try await finish()
        guard case .done(let url) = model.saving else { Issue.record("not saved"); return }
        #expect(url.lastPathComponent == day + " 2.mp4") // which the screen then says
        #expect(try Data(contentsOf: movies.appending(path: day + ".mp4")) == Data("mine".utf8))
        // The next one is announced under the name it gets.
        #expect(model.destination.name == day + " 3")
        model.save()
        try await finish()
        #expect(try names(in: movies).sorted() == [day + " 2.mp4", day + " 3.mp4", day + ".mp4"])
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

    // MARK: Steps

    @Test func theStepBarOnlyLeadsBackToWhatIsDone() async throws {
        let model = try await modelWithOneVideo(frames: 30)
        #expect(AppModel.Step.allCases.filter(model.canGoBack) == [])
        model.goBack(to: .preview) // never forward
        #expect(model.step == .choose)
        model.show(.preview)
        #expect(AppModel.Step.allCases.filter(model.canGoBack) == [.choose, .pick])
        model.goBack(to: .pick)
        #expect(model.step == .pick)
        #expect(AppModel.Step.allCases.filter(model.isDone) == [.choose])
        model.goBack(to: .choose)
        #expect(model.step == .choose)
        // Not while saving, which has a button of its own for that.
        _ = try startSaving(model)
        #expect(AppModel.Step.allCases.filter(model.canGoBack) == [])
        model.goBack(to: .choose)
        #expect(model.step == .save)
        while model.isSaving { try await Task.sleep(for: .milliseconds(5)) }
        #expect(AppModel.Step.allCases.filter(model.canGoBack) == [.choose, .pick, .preview])
    }

    @Test func withPhotosAloneThereIsNoStepForPartsToGoBackTo() async throws {
        let model = AppModel()
        await model.open([try Fixture().writePhoto(in: folder)])
        model.show(.preview)
        #expect(!model.isDone(.pick))
        #expect(AppModel.Step.allCases.filter(model.canGoBack) == [.choose])
    }

    @Test func aCardLeadsStraightToItsVideo() async throws {
        let model = AppModel()
        await model.open([try await Fixture(frames: 10).write(in: folder), try await Fixture(id: 2, frames: 10).write(in: folder),
                          try Fixture().writePhoto(in: folder)])
        let photo = try #require(model.clips.first { $0.isPhoto }), last = model.videos[1]
        model.pickParts(of: photo)
        #expect(model.step == .choose)
        model.pickParts(of: last)
        #expect(model.step == .pick)
        #expect(model.currentClip == last)
    }

    /// The buttons next to a part move its edge, show the picture there, and are undone like everything else.
    @Test func movingAnEdgeShowsThePictureThere() async throws {
        let model = AppModel(), player = model.player
        await model.open([try await Fixture(frames: 120).write(in: folder)])
        model.show(.pick)
        try await waitUntilReady(player)
        player.seek(to: CMTime(value: 1, timescale: 1)); model.keepFromHere()
        player.seek(to: CMTime(value: 2, timescale: 1)); model.stopKeepingHere()
        let before = try #require(model.currentClip?.moments.first)
        player.togglePlaying()
        model.shift(.end, of: before, by: 1)
        #expect(player.player.rate == 0)
        #expect(player.pictureTime == CMTime(value: 89, timescale: 30))
        model.shift(.start, of: before, by: -1)
        #expect(player.pictureTime == .zero)
        #expect(model.currentClip?.keptRanges == [CMTimeRange(start: .zero, end: CMTime(value: 3, timescale: 1))])
        #expect(!model.canShift(.start, of: before, by: -1))
        model.undo()
        model.undo()
        #expect(model.currentClip?.moments == [before])
        #expect(model.step == .pick)
    }

    /// One press, heard at once. The preview and the saved video leave the sound away, see `LookTests`.
    @Test func aClipIsMutedWhereItIsWatched() async throws {
        let model = AppModel(), player = model.player
        await model.open([try await Fixture(frames: 30, sound: .init()).write(in: folder)])
        await model.open([try await Fixture(frames: 30).write(in: folder)])
        #expect(model.clips.map(\.hasSound) == [true, false]) // the second gets no such button
        let first = model.clips[0].id
        model.show(.pick)
        model.setMuted(true)
        #expect(model.currentClip?.isMuted == true && player.isMuted)
        model.showClip(model.clips[1].id)
        #expect(!player.isMuted)
        model.undo() // shows the clip it is about
        #expect(model.currentClip?.id == first && model.currentClip?.isMuted == false && !player.isMuted)
        // The player as a whole is never silent on the watch step, only the parts of that clip are.
        model.setMuted(true)
        model.show(.preview)
        #expect(!player.isMuted)
        model.undo()
        #expect(model.step == .pick && model.currentClip?.id == first && !player.isMuted)
    }

    /// The movement in photos is the only thing about the look that depends on the Mac, and only when a video is begun.
    @Test func photosStayStillForThoseWhoWantLessMotion() async throws {
        final class Mac { var reducesMotion = true }
        let mac = Mac(), model = AppModel(reducesMotion: { mac.reducesMotion }), player = model.player, photo = try Fixture().writePhoto(in: folder)
        await model.open([photo])
        #expect(model.look == Look(hasPhotoMotion: false))
        #expect(model.canUndo)
        // What is watched is what is saved, whatever happens to the setting in the meantime.
        mac.reducesMotion = false
        await model.open([photo])
        model.show(.preview)
        try await waitUntilReady(player)
        #expect(player.plan?.look.hasPhotoMotion == false && model.look.hasPhotoMotion == false)
        // Anyone can turn it on all the same.
        mac.reducesMotion = true
        model.changeLook { $0.hasPhotoMotion = true }
        model.watchAgain()
        try await waitUntilReady(player)
        #expect(player.plan?.look.hasPhotoMotion == true)
        await model.open([photo])
        #expect(model.look.hasPhotoMotion)
        // The next video begins anew, and so does one of which everything was undone.
        model.startNewVideo()
        mac.reducesMotion = false
        await model.open([photo])
        #expect(model.look == Look())
        model.undo()
        #expect(model.clips.isEmpty && !model.canUndo)
        mac.reducesMotion = true
        await model.open([photo])
        #expect(!model.look.hasPhotoMotion)
    }

    /// The preview shows every change of the look, goes on where it was, and Undo works there, too.
    @Test func theLookIsChangedAndUndoneWhileWatching() async throws {
        let model = AppModel(reducesMotion: { false }), player = model.player
        await model.open([try Fixture().writePhoto(in: folder), try Fixture().writePhoto(in: folder)])
        model.show(.preview)
        try await waitUntilReady(player)
        #expect(player.duration.seconds == 9.5)
        player.seek(to: CMTime(value: 7, timescale: 1))
        model.watchAgain() // nothing has changed
        #expect(player.state == .ready)
        model.changeLook { $0.title = "Tết" }
        model.watchAgain()
        #expect(player.state == .loading)
        try await waitUntilReady(player)
        #expect(player.duration.seconds == 12.5 && player.pieces.first?.content == .title)
        #expect(player.time.seconds == 7)
        model.undo()
        try await waitUntilReady(player)
        #expect(player.duration.seconds == 9.5 && model.step == .preview && model.look == Look())
        // From anywhere else, it goes to where the look is seen.
        model.changeLook { $0.backdrop = .cream }
        model.goBackAndChange()
        model.undo()
        #expect(model.step == .preview && model.look.backdrop == .soft)
        // Undo never works while saving.
        model.changeLook { $0.hasFades = false }
        model.saver = { plan, _, _ in
            #expect(!plan.look.hasFades) // what was watched is what is saved
            throw SaveProblem.failed
        }
        _ = try startSaving(model)
        #expect(!model.canUndo)
        while model.isSaving { await Task.yield() }
    }

    @Test func afterAFileStoppedSavingOnlyTheListIsLeft() async throws {
        let model = try await modelWithOneVideo(frames: 30)
        try FileManager.default.removeItem(at: model.clips[0].url)
        _ = try startSaving(model)
        while model.isSaving { try await Task.sleep(for: .milliseconds(5)) }
        guard case .failed(ClipProblem.missing) = model.saving else { Issue.record("\(model.saving as Any)"); return }
        #expect(AppModel.Step.allCases.filter(model.canGoBack) == [.choose])
        #expect(AppModel.Step.allCases.filter(model.isDone) == [.choose, .pick, .preview]) // it says so all the same
        model.goBack(to: .preview)
        #expect(model.step == .save)
        model.goBack(to: .choose)
        #expect(model.step == .choose)
    }

    // MARK: The saved video

    /// "Watch", "Send" and "Show in Finder" ask this first.
    @Test(arguments: ["tagged", "moved and put back", "deleted", "renamed", "replaced", "replaced by a copy", "replaced by a link", "changed"]) func onlyTheSavedVideoItselfIsSent(fate: String) async throws {
        let model = try await modelWithOneVideo(frames: 30), files = FileManager.default
        _ = try startSaving(model)
        while model.isSaving { try await Task.sleep(for: .milliseconds(5)) }
        guard case .done(let url) = model.saving, let video = model.savedVideo else { Issue.record("not saved"); return }
        #expect(model.isSavedVideoThere() && video.url == url)
        _ = try await video.poster()
        let elsewhere = folder.url.appending(path: "elsewhere.mp4")
        switch fate {
        case "tagged": try #require(setxattr(url.path, "com.apple.metadata:_kMDItemUserTags", "x", 1, 0, 0) == 0)
        case "moved and put back":
            try files.moveItem(at: url, to: elsewhere)
            #expect(model.savedVideo?.isThere == false)
            try files.moveItem(at: elsewhere, to: url)
        case "deleted": try files.removeItem(at: url)
        case "renamed": try files.moveItem(at: url, to: elsewhere)
        case "replaced by a copy":
            try files.moveItem(at: url, to: elsewhere)
            try files.copyItem(at: elsewhere, to: url)
        case "replaced by a link":
            try files.moveItem(at: url, to: elsewhere)
            try files.createSymbolicLink(at: url, withDestinationURL: elsewhere)
        case "changed":
            let file = try FileHandle(forUpdating: url)
            try file.write(contentsOf: Data([0]))
            try file.close()
        default:
            try files.removeItem(at: url)
            try files.copyItem(at: try await Fixture(id: 2, frames: 30, fileType: .mp4).write(in: folder), to: url)
        }
        if ["tagged", "moved and put back"].contains(fate) { return #expect(model.isSavedVideoThere()) } // still the same
        #expect(!model.isSavedVideoThere())
        guard case .gone(url) = model.saving else { Issue.record("\(model.saving as Any)"); return }
        await #expect(throws: ClipProblem.self) { _ = try await video.poster() } // no picture of another one
        // It can be saved once more, and what has the name by now stays.
        model.save()
        _ = await model.stopSaving()
        #expect(files.fileExists(atPath: url.path) == (!["deleted", "renamed"].contains(fate)))
        #expect(model.clips.count == 1)
    }

    // MARK: Name

    @Test func theTypedNameIsUsedAndNeverReplacesAFile() async throws {
        let model = try await modelWithOneVideo(frames: 10)
        let movies = folder.url.appending(path: "Movies")
        try FileManager.default.createDirectory(at: movies, withIntermediateDirectories: true)
        model.use(folder: movies)
        #expect(model.name == model.suggestedName)
        model.name = " Tết 2026: ông/bà.mp4 "
        #expect(model.destination.name == "Tết 2026- ông-bà")
        try Data("mine".utf8).write(to: movies.appending(path: "Tết 2026- ông-bà.mp4"))
        #expect(model.destination.name == "Tết 2026- ông-bà 2")
        model.save()
        while model.isSaving { try await Task.sleep(for: .milliseconds(5)) }
        guard case .done(let url) = model.saving else { Issue.record("not saved"); return }
        #expect(url.lastPathComponent == "Tết 2026- ông-bà 2.mp4")
        #expect(try Data(contentsOf: movies.appending(path: "Tết 2026- ông-bà.mp4")) == Data("mine".utf8))
        // Nothing usable is the same as nothing typed.
        for name in ["", "   ", "...", ".mp4"] {
            model.name = name
            #expect(model.destination.name == model.suggestedName)
        }
        model.name = "Another"
        model.startNewVideo()
        #expect(model.name == model.suggestedName)
    }

    @Test func progressIsSaidOncePerMilestone() {
        let seen = zip([0, 0.1, 0.24, 0.26, 0.3, 0.8, 0.96, 0.98], [0.1, 0.24, 0.26, 0.3, 0.8, 0.96, 0.98, 1])
            .map { AppModel.Milestone(reached: $1, after: $0) }
        #expect(seen == [nil, nil, .quarter, nil, .threeQuarters, nil, .almostAll, nil])
    }
}
