@preconcurrency import AVFoundation
import os
import Testing
import UniformTypeIdentifiers
@testable import EditorCore
@testable import VideoEditor

/// What the Photos app hands over, played by item providers that are made here, with pictures that are made here. Nothing in
/// here ever opens the Photos app or looks at anybody's photos.
@MainActor @Suite(.serialized, .timeLimit(.minutes(2))) struct PhotosCopiesTests {
    let folder = try! TemporaryFolder()

    private var place: URL { folder.url.appending(path: "support/From Photos") }
    private var work: URL { folder.url.appending(path: "support/unfinished.json") }

    private func copies(most: Int64 = 30_000_000_000, patience: Double = 20, longest: Double = 60, free: Int64 = 100_000_000_000) -> PhotosCopies {
        PhotosCopies(folder: place, most: most, spare: 2_000_000_000, patience: patience, longest: longest) { _ in free }
    }
    private func open(_ copies: PhotosCopies) -> AppModel {
        AppModel(updates: UpdateModel(updater: nil), unfinished: UnfinishedWork(file: work), copies: copies, reducesMotion: { false })
    }
    /// As quitting does it. The app itself has to be gone as well before the next one gets its folder.
    private func quit(_ model: AppModel) {
        model.close()
        model.updates.handOver()
    }

    enum Answer: Sendable {
        case file(URL), failing(any Error)
        /// It comes from the internet: a little every now and then, and all of it after so many seconds.
        case slow(URL, seconds: Double)
        /// Nothing ever happens. Whether it at least listens to a stop.
        case silent(isPolite: Bool)
        /// It does not listen to a stop, and comes when it is told to.
        case late(URL, Late)
    }
    final class Late: @unchecked Sendable {
        private let lock = NSLock()
        private var come: (() -> Void)?
        var isAsked: Bool { lock.withLock { come != nil } }
        func wait(_ come: @escaping () -> Void) { lock.withLock { self.come = come } }
        func arrive() { lock.withLock { come }?() }
    }

    private func item(_ name: String?, _ types: [UTType], _ answer: Answer) -> PhotosItem {
        let provider = NSItemProvider()
        provider.suggestedName = name
        for type in types {
            provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { done in
                let progress = Progress(totalUnitCount: 100)
                switch answer {
                case .file(let url): done(url, false, nil)
                case .failing(let error): done(nil, false, error)
                case .slow(let url, let seconds):
                    for step in 1...10 {
                        DispatchQueue.global().asyncAfter(deadline: .now() + seconds * Double(step) / 10) {
                            progress.completedUnitCount = Int64(step * 10)
                            if step == 10 { done(url, false, nil) }
                        }
                    }
                case .silent(let isPolite):
                    if isPolite { progress.cancellationHandler = { done(nil, false, CocoaError(.userCancelled)) } }
                case .late(let url, let late): late.wait { done(url, false, nil) }
                }
                return progress
            }
        }
        return PhotosItem(provider)
    }

    private func photo(_ size: CGSize = CGSize(width: 640, height: 360)) throws -> URL { try Fixture(size: size).writePhoto(in: folder) }
    private func picked(_ name: String) throws -> PhotosItem { item(name, [.jpeg], .file(try photo())) }

    /// All copies that there are, by the names that people know.
    private var there: [String] {
        let all = FileManager.default.enumerator(at: place, includingPropertiesForKeys: [.isRegularFileKey])
        return (all?.compactMap { $0 as? URL } ?? []).filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }.map(\.lastPathComponent).sorted()
    }
    /// The folders of open and closed copies of the app.
    private var folders: [String] { (try? FileManager.default.contentsOfDirectory(atPath: place.path)) ?? [] }

    // MARK: One of them

    @Test func whatIsPickedIsCopied() async throws {
        let original = try photo(), told = OSAllocatedUnfairLock(initialState: [Double]()), copies = copies()
        let copy = try await copies.fetch(item("IMG_0001", [.jpeg], .slow(original, seconds: 2))) { value in told.withLock { $0.append(value) } }
        #expect(copies.holds(copy) && !copies.holds(original) && copy.lastPathComponent == "IMG_0001.jpeg")
        #expect(try Data(contentsOf: copy) == Data(contentsOf: original))
        #expect(try FileManager.default.attributesOfItem(atPath: copy.path)[.posixPermissions] as? Int == 0o600)
        let session = copy.deletingLastPathComponent().deletingLastPathComponent()
        #expect(session.deletingLastPathComponent().path == place.path)
        #expect(try FileManager.default.attributesOfItem(atPath: session.path)[.posixPermissions] as? Int == 0o700)
        #expect(try copies.used() == Int64(Data(contentsOf: original).count))
        let progress = told.withLock { $0 }
        #expect(progress.count > 2 && progress == progress.sorted() && progress.allSatisfy { (0...1).contains($0) }, "\(progress)")
        // Two may have the same name.
        let other = try await copies.fetch(item("IMG_0001", [.jpeg], .file(try photo())))
        #expect(other != copy && other.lastPathComponent == copy.lastPathComponent)
        copies.delete(copy)
        #expect(there == ["IMG_0001.jpeg"] && FileManager.default.fileExists(atPath: other.path))
        copies.delete(original) // nothing of the user's own
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    /// The name comes from elsewhere, and becomes part of a place on the disk.
    @Test(arguments: [("../../unfinished", "-..-unfinished"), ("Tết 1/1", "Tết 1-1"), (".hidden", "hidden"), ("", nil), (nil, nil)] as [(String?, String?)])
    func noNameLeadsElsewhere(name: String?, expected: String?) async throws {
        let copies = copies(), copy = try await copies.fetch(item(name, [.jpeg], .file(try photo())))
        #expect(copy.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path == place.path)
        if let expected { #expect(copy.deletingPathExtension().lastPathComponent == expected) }
        #expect(there.count == 1 && !there[0].hasPrefix("."))
    }

    nonisolated static let failures: [(String, any Error, ClipProblem)] = [
        ("no reason", CocoaError(.fileReadUnknown), .notHandedOver),
        ("only online, and no developer certificate", NSError(domain: "PHPhotosErrorDomain", code: 3164), .notHandedOver),
        ("offline", URLError(.notConnectedToInternet), .offline),
        ("offline, said by the Photos app", NSError(domain: "PHPhotosErrorDomain", code: 3169, userInfo: [NSUnderlyingErrorKey: URLError(.networkConnectionLost)]), .offline),
        ("full", CocoaError(.fileWriteOutOfSpace), .noRoom),
        ("full, deeper", NSError(domain: "PHPhotosErrorDomain", code: 1, userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC)]), .noRoom),
    ]

    @Test(arguments: failures.indices) func everyFailureHasACalmAnswer(index: Int) async throws {
        let (name, error, problem) = Self.failures[index]
        await #expect(throws: problem, "\(name)") { try await copies().fetch(item(nil, [.jpeg], .failing(error))) }
        #expect(there == [])
    }

    @Test func whatIsNoPictureOrVideoIsNotAskedFor() async throws {
        let empty = folder.url.appending(path: "empty.jpeg")
        try Data().write(to: empty)
        await #expect(throws: ClipProblem.unsupported) { try await copies().fetch(item("a", [.pdf], .file(try photo()))) }
        await #expect(throws: ClipProblem.unsupported) { try await copies().fetch(item("a", [], .file(try photo()))) }
        await #expect(throws: ClipProblem.notHandedOver) { try await copies().fetch(item("a", [.jpeg], .file(empty))) }
        #expect(there == [])
    }

    /// Nothing moves on, or it does for ever. Nobody waits longer than was said.
    @Test func nobodyWaitsForGood() async throws {
        let clock = ContinuousClock(), begin = clock.now, original = try photo()
        await #expect(throws: ClipProblem.noAnswer) { try await copies(patience: 1).fetch(item("IMG", [.jpeg], .silent(isPolite: false))) }
        await #expect(throws: ClipProblem.noAnswer) { try await copies(patience: 1, longest: 1).fetch(item("IMG", [.jpeg], .slow(original, seconds: 30))) }
        #expect(clock.now - begin < .seconds(12))
        // Slow is not stuck.
        _ = try await copies(patience: 1.5).fetch(item("IMG", [.jpeg], .slow(original, seconds: 4)))
    }

    /// Whether the other side listens or not. What comes all the same is thrown away.
    @Test func aStopTakesEffectAtOnce() async throws {
        let late = Late(), original = try photo()
        for answer in [Answer.silent(isPolite: true), .silent(isPolite: false), .slow(original, seconds: 30), .late(original, late)] {
            let copies = copies(), item = item("IMG", [.jpeg], answer)
            let getting = Task { try await copies.fetch(item) }
            defer { getting.cancel() }
            try await Task.sleep(for: .milliseconds(300))
            let clock = ContinuousClock(), begin = clock.now
            getting.cancel()
            await #expect(throws: CancellationError.self) { try await getting.value }
            #expect(clock.now - begin < .seconds(4))
            #expect(there == [])
        }
        #expect(late.isAsked)
        late.arrive()
        try await Task.sleep(for: .seconds(1))
        #expect(there == [])
    }

    // MARK: Room

    @Test func aFullDiskIsSaidAndNothingIsHalfCopied() async throws {
        let original = try photo(), size = Int64(try Data(contentsOf: original).count)
        await #expect(throws: ClipProblem.noRoom) { try await copies(free: 1_999_999_999).fetch(item("IMG", [.jpeg], .file(original))) }
        #expect(folders == [])
        // It gets full on the way.
        let free = OSAllocatedUnfairLock(initialState: [Int64(3_000_000_000), 1_000_000_000])
        let shrinking = PhotosCopies(folder: place, spare: 2_000_000_000) { _ in free.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] } }
        await #expect(throws: ClipProblem.noRoom) { try await shrinking.fetch(item("IMG", [.jpeg], .file(original))) }
        #expect(there == [])
        // All that the app may keep. Those of another open copy of the app count, too.
        let one = copies(most: size * 2 + 10), other = copies(most: size * 2 + 10)
        let first = try await one.fetch(item("IMG", [.jpeg], .file(original)))
        _ = try await other.fetch(item("IMG", [.jpeg], .file(original)))
        await #expect(throws: ClipProblem.tooMuch) { try await other.fetch(item("IMG", [.jpeg], .file(original))) }
        #expect(there.count == 2)
        one.delete(first)
        _ = try await other.fetch(item("IMG", [.jpeg], .file(original)))
        // The real disk, wherever the folder is going to be.
        #expect(PhotosCopies.free(at: place.appending(path: "not/there/yet")) > 0)
    }

    // MARK: Every kind

    /// What the camera of a phone makes, and what else is in a library. The clip is the same as that of the file itself.
    @Test func everyKindBecomesWhatItShould() async throws {
        let small = CGSize(width: 320, height: 180)
        let video = try await Fixture(size: small, frames: 60, sound: .init(tones: [0.5...1])).write(in: folder)
        let hdr = try await Fixture(size: small, frames: 30, codec: .hevc, light: .hlg).write(in: folder)
        let fast = try await Fixture(size: small, frameDuration: CMTime(value: 1, timescale: 240), frames: 240).write(in: folder)
        let heic = try Fixture(size: small).writePhoto(as: .heic, in: folder), png = try Fixture(size: small).writePhoto(as: .png, in: folder)
        let livePhoto = try #require(UTType("com.apple.live-photo-bundle"))
        let kinds: [(String, [UTType], URL, Bool)] = [
            ("a photo", [.jpeg], try photo(small), true), ("HEIC", [.heic], heic, true), ("a picture of the screen", [.png], png, true),
            // Its picture is asked for, and nothing that moves.
            ("a Live Photo", [livePhoto, .heic, .quickTimeMovie], heic, true), ("a Live Photo, the other way round", [.quickTimeMovie, .heic], heic, true),
            ("a video", [.quickTimeMovie], video, false), ("HDR", [.quickTimeMovie], hdr, false), ("240 pictures a second", [.quickTimeMovie], fast, false),
        ]
        let copies = copies(), model = open(copies)
        for (index, (name, types, url, isPhoto)) in kinds.enumerated() {
            await model.take([item("IMG_\(index)", types, .file(url))], for: .more)
            #expect(model.rejections.isEmpty && model.clips.count == index + 1, "\(name): \(model.rejections)")
            let clip = try #require(model.clips.last), own = try await Clip(at: url)
            #expect(clip.isPhoto == isPhoto && model.isCopy(clip) && clip.isFileUntouched, "\(name)")
            #expect(clip.duration == own.duration && clip.pictureStarts == own.pictureStarts && clip.hasSound == own.hasSound, "\(name)")
            _ = try await clip.thumbnail(at: .zero)
        }
        #expect(model.clips[7].duration == CMTime(value: 1, timescale: 1)) // at the speed at which it was filmed
        // A phone can also hand over a slowed video in which the slow part is only described. The app cannot play that.
        let second = CMTime(value: 1, timescale: 1)
        let slow = try edit(video, in: folder) { $0.scale(CMTimeRange(start: .zero, duration: second), toDuration: CMTime(value: 4, timescale: 1)) }
        await model.take([item("IMG_SLOW", [.quickTimeMovie], .file(slow))], for: .more)
        #expect(model.rejections.map(\.problem) == [.unsupported] && model.rejections[0].url == nil && model.rejections[0].isFromPhotos && model.rejections[0].name == "IMG_SLOW")
        #expect(there.count == 8 && !there.contains { $0.hasPrefix("IMG_SLOW") })
        quit(model)
    }

    // MARK: Several, and what goes wrong with some of them

    @Test func whatComesIsUsedAndTheRestIsNamed() async throws {
        let model = open(copies(patience: 1))
        await model.take([try picked("B"), item("Broken", [.jpeg], .failing(URLError(.notConnectedToInternet))), try picked("A")], for: .more)
        // In the order in which they were picked.
        #expect(model.clips.map(\.url.friendlyName) == ["B", "A"] && model.fetching == nil && !model.isOpeningFiles)
        #expect(model.rejections.map(\.name) == ["Broken"] && model.rejections.map(\.problem) == [.offline])
        #expect(model.canUndo)
        model.undo()
        #expect(model.clips.isEmpty)
        model.rejections = []
        // Nothing was picked.
        await model.take([], for: .more)
        #expect(model.clips.isEmpty && model.rejections.isEmpty)
        // Two that do not answer are enough. Nobody waits for the others, but all are named.
        let clock = ContinuousClock(), begin = clock.now
        await model.take([try picked("C")] + (1...6).map { item("Silent \($0)", [.jpeg], .silent(isPolite: true)) }, for: .more)
        #expect(clock.now - begin < .seconds(12) && model.clips.map(\.url.friendlyName) == ["C"])
        #expect(model.rejections.count == 6 && model.rejections.allSatisfy { $0.problem == .noAnswer })
        quit(model)
    }

    @Test func afterAStopWhatHasArrivedStays() async throws {
        let model = open(copies()), slow = item("Slow", [.jpeg], .slow(try photo(), seconds: 40)), items = [try picked("A"), slow, try picked("B")]
        let taking = Task { await model.take(items, for: .more) }
        defer { taking.cancel() }
        try await waitUntil(within: .seconds(20)) { model.fetching?.number == 2 }
        #expect(model.isOpeningFiles && model.fetching?.count == 3 && model.clips.isEmpty)
        model.stopFetching()
        await taking.value
        #expect(model.clips.map(\.url.friendlyName) == ["A"] && model.rejections.isEmpty && model.fetching == nil && there.count == 1)
        quit(model)
    }

    // MARK: They go when nobody needs them any more

    /// Undo can bring a clip back, so its copy stays until that is over.
    @Test func aRemovedClipCanComeBackUntilTheVideoIsOver() async throws {
        let model = open(copies())
        await model.take([try picked("A"), try picked("B")], for: .more)
        model.remove(model.clips[0])
        await model.take([try picked("C")], for: .more) // which looks for what can go
        #expect(there == ["A.jpeg", "B.jpeg", "C.jpeg"])
        model.undo()
        model.undo()
        #expect(model.clips.map(\.url.friendlyName) == ["A", "B"] && model.clips.allSatisfy(\.isFileUntouched))
        await model.lookForFiles()
        #expect(model.troubles.isEmpty)
        // Nobody can go forward again, so that one is over.
        await model.take([try picked("D")], for: .more)
        #expect(there == ["A.jpeg", "B.jpeg", "D.jpeg"])
        model.startNewVideo()
        #expect(there == [])
        quit(model)
    }

    @Test func afterSavingTheyStayAsLongAsTheVideoCanBeChanged() async throws {
        let model = open(copies())
        await model.take([try picked("A")], for: .more)
        model.save(to: .init(folder: folder.url, name: "result"))
        try await waitUntil { !model.isSaving }
        guard case .done(let result) = model.saving else { Issue.record("\(model.saving as Any)"); return }
        model.goBackAndChange()
        #expect(there == ["A.jpeg"])
        quit(model)
        // Saved and closed: nothing is left but the video.
        #expect(there == [] && FileManager.default.fileExists(atPath: result.path) && !FileManager.default.fileExists(atPath: work.path))
    }

    @Test func unfinishedWorkKeepsWhatItNeeds() async throws {
        var model: AppModel? = open(copies())
        await model?.take([try picked("A"), try picked("B"), try picked("C")], for: .more)
        model?.showLonger(try #require(model?.clips[1]), by: 2)
        model?.remove(try #require(model?.clips[0]))
        let before = try #require(model?.clips)
        model.map(quit)
        #expect(there == ["B.jpeg", "C.jpeg"]) // nobody can undo that any more
        model = nil
        // Asked, and nothing is decided yet.
        var next: AppModel? = open(copies())
        #expect(there == ["B.jpeg", "C.jpeg"])
        await next?.carryOn()
        #expect(next?.clips == before && next?.rejections.isEmpty == true && next?.troubles.isEmpty == true)
        next?.remove(try #require(next?.clips[0]))
        next?.undo()
        #expect(there == ["B.jpeg", "C.jpeg"])
        next.map(quit)
        next = nil
        // Thrown away: still there until something new is chosen, like the work itself.
        let last = open(copies())
        last.startFresh()
        #expect(there == ["B.jpeg", "C.jpeg"])
        await last.take([try picked("D")], for: .more)
        #expect(there == ["D.jpeg"])
        quit(last)
    }

    /// The app has crashed, or the power was gone: nothing was tidied up.
    @Test func whatACrashLeavesGoesAtTheNextStart() async throws {
        var model: AppModel? = open(copies())
        await model?.take([try picked("A"), try picked("B")], for: .more)
        model?.remove(try #require(model?.clips[0]))
        model?.updates.handOver()
        weak let gone = model
        model = nil
        try await waitUntil(within: .seconds(10)) { gone == nil } // its last news may still be on the way
        #expect(there == ["A.jpeg", "B.jpeg"])
        let next = open(copies())
        #expect(there == ["B.jpeg"])
        await next.carryOn()
        #expect(next.clips.map(\.url.friendlyName) == ["B"] && next.troubles.isEmpty)
        next.startNewVideo()
        #expect(there == [])
        quit(next)
    }

    /// Two copies of the app are open. Neither takes away anything of the other.
    @Test func anotherOpenAppKeepsItsOwn() async throws {
        let first = open(copies()), second = open(copies())
        await first.take([try picked("A")], for: .more)
        await second.take([try picked("B")], for: .more)
        first.remove(first.clips[0])
        second.startNewVideo()
        #expect(there == ["A.jpeg"])
        first.undo()
        #expect(first.clips.count == 1)
        first.startNewVideo()
        #expect(there == [])
        quit(first)
        quit(second)
    }

    /// An app writes its work before it closes. So what is needed is only asked once nobody has the folder any more.
    @Test func workThatWasWrittenAtTheLastMomentKeepsItsCopies() async throws {
        var first: PhotosCopies? = copies()
        let copy = try #require(try await first?.fetch(try picked("A"))), work = PhotosCopies.Needed(work: "…/\(copy.deletingLastPathComponent().lastPathComponent)/A.jpeg")
        let second = copies(), third = copies()
        second.tidy { Issue.record("asked too early"); return .init() }
        #expect(there == ["A.jpeg"])
        withExtendedLifetime(first) {}
        first = nil
        second.tidy { work }
        #expect(there == ["A.jpeg"])
        // Only whoever carries on with that work holds the folder from then on.
        third.tidy { .init(here: [copy]) }
        second.tidy { Issue.record("asked too early"); return .init() }
        #expect(there == ["A.jpeg"])
        third.tidy { .init() }
        #expect(there == [] && folders == [])
    }

    /// What is needed cannot be found out, so nothing goes.
    @Test func nothingGoesIfTheWorkCannotBeRead() async throws {
        var model: AppModel? = open(copies())
        await model?.take([try picked("A")], for: .more)
        model.map(quit)
        model = nil
        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: work.path)
        var next: AppModel? = open(copies())
        #expect(next?.isLastWorkUnreadable == true && there == ["A.jpeg"])
        next.map(quit)
        next = nil
        #expect(there == ["A.jpeg"])
        // From a later version of the app, or damaged: what is mentioned stays.
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: work.path)
        let text = String(decoding: try Data(contentsOf: work), as: UTF8.self)
        #expect(text.contains("\"version\":1"))
        try Data(text.replacing("\"version\":1", with: "\"version\":2").utf8).write(to: work)
        let last = open(copies())
        #expect(last.isLastWorkUnreadable && there == ["A.jpeg"])
        quit(last)
    }

    /// Only folders that the app has made are its own to delete.
    @Test func nothingElseInTheFolderIsTouched() async throws {
        let mine = place.appending(path: "Mine"), left = place.appending(path: "\(UUID())/\(UUID())")
        for place in [mine, left] {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: place.appending(path: "note.txt"))
        }
        let model = open(copies())
        #expect(folders == ["Mine"] && there == ["note.txt"])
        quit(model)
    }

    // MARK: Choosing one again

    @Test func whatIsChosenAgainKeepsTheMarks() async throws {
        let model = open(copies()), video = try await Fixture(size: CGSize(width: 320, height: 180), frames: 60).write(in: folder)
        await model.take([item("Film", [.quickTimeMovie], .file(video))], for: .more)
        model.show(.pick)
        try await waitUntil(within: .seconds(30)) { model.player.state == .ready }
        model.player.seek(to: CMTime(value: 1, timescale: 2))
        model.keepFromHere()
        model.show(.choose)
        let marked = model.clips[0].keptRanges
        #expect(marked.count == 1 && marked[0].start == CMTime(value: 1, timescale: 2))
        // Somebody has tidied up in the folder.
        try FileManager.default.removeItem(at: model.clips[0].url)
        await model.lookForFiles()
        #expect(model.troubles[model.clips[0].id] == .missing)
        model.chooseAgain(model.clips[0])
        guard case .again(let clip)? = model.photosRequest else { Issue.record("no way to choose it again"); return }
        model.photosRequest = nil
        // It does not come.
        await model.take([item("Film", [.quickTimeMovie], .failing(URLError(.notConnectedToInternet)))], for: .again(clip))
        #expect(model.rejections.map(\.problem) == [.offline] && model.troubles.count == 1 && model.clips.count == 1)
        model.rejections = []
        await model.take([item("Film", [.quickTimeMovie], .file(video))], for: .again(clip))
        #expect(model.troubles.isEmpty && model.rejections.isEmpty && model.clips.count == 1 && model.clips[0].keptRanges == marked && there == ["Film.mov"])
        quit(model)
    }
}
