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
    var work: URL { folder.url.appending(path: "support/unfinished.json") }

    func copies(most: Int64 = 30_000_000_000, patience: Double = 20, longest: Double = 60, free: Int64 = 100_000_000_000) -> PhotosCopies {
        PhotosCopies(folder: place, most: most, spare: 2_000_000_000, patience: patience, longest: longest) { _, _ in free }
    }
    private func open(_ copies: PhotosCopies, updates: UpdateModel = UpdateModel(updater: nil), beforeRemoving: @escaping @Sendable () -> Void = {}) -> AppModel {
        AppModel(updates: updates, unfinished: UnfinishedWork(file: work, beforeRemoving: beforeRemoving), copies: copies, reducesMotion: { false })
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

    func photo(_ size: CGSize = CGSize(width: 640, height: 360)) throws -> URL { try Fixture(size: size).writePhoto(in: folder) }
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
        await #expect(throws: ClipProblem.noAnswer) { try await copies(patience: 20, longest: 2).fetch(item("IMG", [.jpeg], .slow(original, seconds: 30))) }
        #expect(clock.now - begin < .seconds(12))
        // The disk does not even say how much is free.
        let stuck = PhotosCopies(folder: place, patience: 1) { _, _ in
            Thread.sleep(forTimeInterval: 8)
            return 100_000_000_000
        }
        let later = clock.now
        await #expect(throws: ClipProblem.noAnswer) { try await stuck.fetch(item("IMG", [.jpeg], .file(original))) }
        #expect(clock.now - later < .seconds(4) && there == [])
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
        let shrinking = PhotosCopies(folder: place, spare: 2_000_000_000) { _, _ in free.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] } }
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
        #expect(PhotosCopies.free(at: place.appending(path: "not/there/yet"), isCertain: true) > 0)
    }

    /// Lets a copy begin, and keeps it from going on until it is told to.
    final class Gate: @unchecked Sendable {
        private let reached = OSAllocatedUnfairLock(initialState: false), opened = DispatchSemaphore(value: 0)
        var isReached: Bool { reached.withLock { $0 } }
        func pass() {
            reached.withLock { $0 = true }
            _ = opened.wait(timeout: .now() + 60)
        }
        func open() { opened.signal() }
    }

    /// The other copy of the app only looks at how much there is once the first one is done.
    @Test func twoAtOnceDoNotGetMoreThanThereIs() async throws {
        let original = try photo(), size = Int64(try Data(contentsOf: original).count), gate = Gate(), most = size + 10
        let one = PhotosCopies(folder: place, most: most, sharesRoom: false) { _, isCertain in
            if isCertain { gate.pass() }
            return 100_000_000_000
        }
        let other = copies(most: most), first = item("One", [.jpeg], .file(original))
        let getting = Task { try await one.fetch(first) }
        try await waitUntil(within: .seconds(20)) { gate.isReached }
        // Inside of one app, macOS hands over one after the other. Another app does not wait for that.
        let waiting = Task { try await Attempt.result(patience: 20) { try other.copy(original, called: "Other", for: $0) } }
        try await Task.sleep(for: .seconds(1))
        #expect(!there.contains("Other.jpeg"))
        gate.open()
        _ = try await getting.value
        await #expect(throws: ClipProblem.tooMuch) { try await waiting.value }
        #expect(there == ["One.jpeg"])
        #expect(try one.used() <= most)
    }

    /// Nobody waits for a copy that is on its way when the stop comes, and nothing is left of it.
    @Test func aCopyThatIsStoppedLeavesNothing() async throws {
        let gate = Gate(), item = try picked("Late")
        let copies = PhotosCopies(folder: place, sharesRoom: false) { _, isCertain in
            if isCertain { gate.pass() }
            return 100_000_000_000
        }
        let getting = Task { try await copies.fetch(item) }
        try await waitUntil(within: .seconds(20)) { gate.isReached }
        let clock = ContinuousClock(), begin = clock.now
        getting.cancel()
        await #expect(throws: CancellationError.self) { try await getting.value }
        #expect(clock.now - begin < .seconds(4))
        gate.open()
        try await Task.sleep(for: .seconds(1))
        #expect(there == [])
        // And the next one gets its turn.
        gate.open()
        _ = try await copies.fetch(item)
        #expect(there == ["Late.jpeg"])
    }

    @Test func anOrdinaryCopyNeedsRoomForAllOfIt() async throws {
        let original = try photo(), size = Int64(try Data(contentsOf: original).count), item = item("IMG", [.jpeg], .file(original))
        func copies(_ certain: Int64, most: Int64 = 30_000_000_000, sharesRoom: Bool = false) -> PhotosCopies {
            PhotosCopies(folder: place, most: most, spare: 1000, sharesRoom: sharesRoom) { _, isCertain in isCertain ? certain : 100_000_000_000 }
        }
        await #expect(throws: ClipProblem.noRoom) { try await copies(size + 999).fetch(item) }
        #expect(there == [])
        #expect(try Data(contentsOf: await copies(size + 1000).fetch(item)) == Data(contentsOf: original))
        _ = try await copies(0, sharesRoom: true).fetch(item) // that takes none
        // Too large all by itself, so nothing that the user could finish first would help.
        await #expect(throws: ClipProblem.tooLarge) { try await copies(size * 9, most: size - 1).fetch(item) }
        #expect(there.count == 2)
    }

    @Test func nothingIsAddedIfNobodyKnowsHowMuchThereIs() async throws {
        let copies = copies(), files = FileManager.default, closed = place.appending(path: "\(UUID())")
        #expect(try copies.used() == 0) // nothing there yet
        try files.createDirectory(at: closed, withIntermediateDirectories: true, attributes: [.posixPermissions: 0])
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: closed.path) }
        #expect(throws: (any Error).self) { try copies.used() }
        await #expect(throws: ClipProblem.notHandedOver) { try await copies.fetch(try picked("A")) }
        #expect(there == [])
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
        #expect(model.rejections.map(\.problem) == [.noAnswer, .noAnswer, .notTried, .notTried, .notTried, .notTried])
        quit(model)
    }

    /// Opening what has arrived is a part of it: it can be stopped, too, and nobody waits for good.
    @Test func openingWhatHasArrivedEndsAsWell() async throws {
        /// Files on a disk that does not answer, as far as their name says so.
        func stuck(_ patience: Double) -> @Sendable (URL) async throws -> Clip {
            { url in
                try await URL.$beforeLooking.withValue({ if $0.lastPathComponent.hasPrefix("Stuck") { Thread.sleep(forTimeInterval: 8) } }) {
                    try await Clip.open(url, patience: patience)
                }
            }
        }
        let model = open(copies()), clock = ContinuousClock(), items = [try picked("A"), try picked("Stuck"), try picked("B")]
        model.clipOpener = stuck(60)
        let taking = Task { await model.take(items, for: .more) }
        defer { taking.cancel() }
        try await waitUntil(within: .seconds(20)) { there.contains("Stuck.jpeg") }
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.fetching?.number == 2 && model.isOpeningFiles) // which is where there is a button to stop it
        var begin = clock.now
        model.stopFetching()
        await taking.value
        #expect(clock.now - begin < .seconds(4))
        #expect(model.clips.map(\.url.friendlyName) == ["A"] && model.rejections.isEmpty && !model.isOpeningFiles && there == ["A.jpeg"])
        // Nobody stops it.
        model.clipOpener = stuck(1)
        begin = clock.now
        await model.take([try picked("Stuck 1"), try picked("Stuck 2"), try picked("C")], for: .more)
        #expect(clock.now - begin < .seconds(7))
        #expect(model.rejections.map(\.problem) == [.stuck, .stuck, .notTried] && model.rejections.map(\.name) == ["Stuck 1", "Stuck 2", "C"])
        #expect(model.clips.count == 1 && there == ["A.jpeg"])
        // The same for files from a folder.
        let file = folder.url.appending(path: "Stuck.jpeg")
        try FileManager.default.copyItem(at: try photo(), to: file)
        begin = clock.now
        await model.open([file])
        #expect(clock.now - begin < .seconds(4) && model.rejections.map(\.problem) == [.stuck] && !model.isOpeningFiles)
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
        await model.tidying?.value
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
        await next.tidying?.value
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
        await second.tidying?.value
        #expect(there == ["A.jpeg"])
        first.undo()
        #expect(first.clips.count == 1)
        first.startNewVideo()
        await first.tidying?.value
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

    /// It is set aside once something new is chosen, and what it needs stays with it until the user throws it away.
    @Test func workThatCannotBeOpenedKeepsItsCopies() async throws {
        let size = Int64(try Data(contentsOf: photo()).count)
        var model: AppModel? = open(copies())
        await model?.take([try picked("A"), try picked("B")], for: .more)
        model.map(quit)
        model = nil
        let text = String(decoding: try Data(contentsOf: work), as: UTF8.self)
        try Data(text.replacing("\"version\":1", with: "\"version\":2").utf8).write(to: work)
        var next: AppModel? = open(copies())
        #expect(next?.isLastWorkUnreadable == true)
        next?.startFresh()
        await next?.take([try picked("C")], for: .more)
        #expect(there == ["A.jpeg", "B.jpeg", "C.jpeg"] && next?.rejections.isEmpty == true)
        next.map(quit)
        next = nil
        #expect(there == ["A.jpeg", "B.jpeg", "C.jpeg"])
        // It takes up room, and whoever needs that can have it.
        let last = open(copies(most: size * 3 + 10))
        await last.carryOn()
        await last.take([try picked("D")], for: .more)
        #expect(last.rejections.map(\.problem) == [.tooMuch] && last.offer?.count == 2 && last.offer?.work.isSetAside == true && there == ["A.jpeg", "B.jpeg", "C.jpeg"])
        await last.makeRoom()
        #expect(there == ["C.jpeg"] && last.clips.map(\.url.friendlyName) == ["C"] && last.rejections.isEmpty && last.offer == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: work.deletingLastPathComponent().path).filter { $0.hasSuffix(".json") } == ["unfinished.json"])
        await last.take([try picked("D")], for: .more)
        #expect(last.rejections.isEmpty && there == ["C.jpeg", "D.jpeg"])
        quit(last)
    }

    /// The work of last time takes up everything, and the user begins a new video.
    @Test func roomCanBeMadeForANewVideo() async throws {
        let size = Int64(try Data(contentsOf: photo()).count)
        var model: AppModel? = open(copies(most: size * 2 + 10))
        await model?.take([try picked("A"), try picked("B"), try picked("C")], for: .more)
        // This very video takes it, so there is nothing else to throw away.
        #expect(model?.rejections.map(\.problem) == [.tooMuch] && model?.offer == nil)
        // Neither has another copy of the app anything to offer: that one is still at work on it.
        let other = open(copies(most: size * 2 + 10))
        await other.take([try picked("C")], for: .more)
        #expect(other.rejections.map(\.problem) == [.roomTaken] && other.offer == nil)
        quit(other)
        model.map(quit)
        model = nil

        var next: AppModel? = open(copies(most: size * 2 + 10))
        next?.startFresh()
        await next?.take([try picked("C")], for: .more)
        #expect(next?.rejections.map(\.problem) == [.roomTaken] && next?.offer?.count == 2 && next?.offer?.work.isSetAside == false && next?.clips.isEmpty == true)
        // Nothing is thrown away unless the user says so.
        next?.rejections = []
        next.map(quit)
        next = nil
        #expect(there == ["A.jpeg", "B.jpeg"])
        let last = open(copies(most: size * 2 + 10))
        #expect(last.workOfLastTime?.clips.count == 2)
        last.startFresh()
        await last.take([try picked("C")], for: .more)
        await last.makeRoom()
        #expect(there == [] && !FileManager.default.fileExists(atPath: work.path) && last.rejections.isEmpty && last.photosRequest?.isForMore == true)
        last.photosRequest = nil
        await last.take([try picked("C"), try picked("D")], for: .more)
        #expect(last.rejections.isEmpty && there == ["C.jpeg", "D.jpeg"] && last.isEverythingChosenKept)
        quit(last)
    }

    /// Only what the user was told goes: this one video, as it was then, and only from the answer that said so.
    @Test func onlyTheVideoThatWasNamedIsThrownAway() async throws {
        let size = Int64(try Data(contentsOf: photo()).count), files = FileManager.default, support = work.deletingLastPathComponent()
        var aside: [String] { ((try? files.contentsOfDirectory(atPath: support.path)) ?? []).filter { $0.contains("unreadable") } }
        // Two that cannot be opened, with one and with two copies, and a third one that has none.
        for names in [["A"], ["B", "C"]] {
            var model: AppModel? = open(copies())
            model?.startFresh()
            for name in names { await model?.take([try picked(name)], for: .more) }
            model.map(quit)
            model = nil
            let text = String(decoding: try Data(contentsOf: work), as: UTF8.self)
            try Data(text.replacing("\"version\":1", with: "\"version\":2").utf8).write(to: work)
        }
        try Data("nothing in here".utf8).write(to: support.appending(path: "unfinished-unreadable-0.json"))
        let model = open(copies(most: size * 4 + 10))
        model.startFresh()
        await model.take([try picked("D")], for: .more)
        #expect(there == ["A.jpeg", "B.jpeg", "C.jpeg", "D.jpeg"] && aside.count == 3)

        // Nothing of the offer is left once the user has read it, or something else went wrong.
        await model.take([try picked("E")], for: .more)
        #expect(model.offer != nil && model.rejections.count == 1)
        model.rejections = []
        #expect(model.offer == nil)
        let text = folder.url.appending(path: "no picture.jpeg")
        try Data("x".utf8).write(to: text)
        await model.open([text])
        #expect(model.rejections.count == 1 && model.offer == nil)
        await model.makeRoom()
        #expect(there.count == 4 && aside.count == 3 && model.rejections.count == 1 && model.photosRequest == nil)

        // It has changed since the user was asked.
        await model.take([try picked("E")], for: .more)
        var offer = try #require(model.offer)
        let before = try Data(contentsOf: offer.work.file)
        try (before + Data(" ".utf8)).write(to: offer.work.file)
        await model.makeRoom()
        #expect(there.count == 4 && aside.count == 3 && model.offer == nil && model.throwingAway == .failed && !model.isMakingRoom && model.photosRequest == nil)
        try before.write(to: offer.work.file)

        // While one of them cannot be read, nobody knows whose copies they are.
        let closed = support.appending(path: "unfinished-unreadable-0.json")
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: closed.path)
        await model.take([try picked("E")], for: .more)
        #expect(model.rejections.map(\.problem) == [.tooMuch] && model.offer == nil)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: closed.path)

        // One after the other, and never the one without copies.
        for left in [1, 0] {
            await model.take([try picked("E"), try picked("F"), try picked("G")], for: .more)
            offer = try #require(model.offer)
            #expect(offer.work.isSetAside && model.throwingAway == nil)
            let gone = there.count
            await model.makeRoom()
            #expect(there.count == gone - offer.count && aside.count == left + 1 && !files.fileExists(atPath: offer.work.file.path) && model.photosRequest != nil)
            model.photosRequest = nil
        }
        #expect(there.contains("D.jpeg") && aside == ["unfinished-unreadable-0.json"] && model.clips.allSatisfy(\.isFileUntouched))
        quit(model)
    }

    /// What comes after the last item is disk work, too: looking for what takes the room, and tidying up.
    @Test func aDiskThatDoesNotAnswerHoldsNobodyUp() async throws {
        let size = Int64(try Data(contentsOf: photo()).count), gate = Gate(), isStuck = OSAllocatedUnfairLock(initialState: false), clock = ContinuousClock()
        let copies = PhotosCopies(folder: place, most: size * 2 + 10, free: { _, _ in 100_000_000_000 }, beforeDisk: { if isStuck.withLock({ $0 }) { gate.pass() } })
        let model = open(copies)
        isStuck.withLock { $0 = true }
        // Looking for what takes the room. There is a button to stop that.
        let items = [try picked("A"), try picked("B"), try picked("C")]
        let taking = Task { await model.take(items, for: .more) }
        defer { taking.cancel() }
        try await waitUntil(within: .seconds(20)) { gate.isReached }
        #expect(model.fetching?.number == 3 && model.isOpeningFiles)
        var begin = clock.now
        model.stopFetching()
        // The window is free again, although nothing has been tidied up.
        try await waitUntil(within: .seconds(20)) { !model.isOpeningFiles }
        #expect(clock.now - begin < .seconds(4) && model.fetching == nil && model.canEdit)
        #expect(model.clips.map(\.url.friendlyName) == ["A", "B"] && model.rejections.map(\.problem) == [.tooMuch] && model.offer == nil)
        model.rejections = []
        model.remove(model.clips[1])
        await taking.value // which would tidy up, and gives up after a while
        #expect(there == ["A.jpeg", "B.jpeg"])
        // Closing the app does not wait for good either.
        begin = clock.now
        model.close()
        #expect(clock.now - begin < .seconds(7))
        // Should the disk answer after all, everything is done as it was asked for.
        isStuck.withLock { $0 = false }
        gate.open()
        await copies.elsewhere {}
        #expect(there == ["A.jpeg"])
        model.updates.handOver()
    }

    /// The last video takes all the room, and the user begins a new one and wants to choose something.
    func offered(_ copies: PhotosCopies, updates: UpdateModel = UpdateModel(updater: nil), beforeRemoving: @escaping @Sendable () -> Void = {}) async throws -> AppModel {
        var last: AppModel? = open(self.copies())
        await last?.take([try picked("A"), try picked("B")], for: .more)
        last.map(quit)
        last = nil
        let model = open(copies, updates: updates, beforeRemoving: beforeRemoving)
        model.startFresh()
        await model.take([try picked("C")], for: .more)
        #expect(model.offer?.count == 2 && there == ["A.jpeg", "B.jpeg"])
        return model
    }

    /// The user was told that it did not work, so it must not happen later.
    @Test func whatWasGivenUpIsNotThrownAwayLater() async throws {
        let size = Int64(try Data(contentsOf: photo()).count), gate = Gate(), isStuck = OSAllocatedUnfairLock(initialState: false)
        let copies = PhotosCopies(folder: place, most: size * 2 + 10, free: { _, _ in 100_000_000_000 }, beforeDisk: { if isStuck.withLock({ $0 }) { gate.pass() } })
        let model = try await offered(copies), before = try Data(contentsOf: work)
        isStuck.withLock { $0 = true }
        await model.makeRoom()
        #expect(gate.isReached && model.throwingAway == .failed && model.offer == nil && !model.isMakingRoom && model.photosRequest == nil)
        isStuck.withLock { $0 = false }
        gate.open()
        await copies.elsewhere {}
        #expect(try Data(contentsOf: work) == before && there == ["A.jpeg", "B.jpeg"] && model.throwingAway == .failed)
        // It can be tried again.
        await model.take([try picked("C")], for: .more)
        #expect(model.offer?.count == 2 && model.throwingAway == nil)
        await model.makeRoom()
        #expect(!FileManager.default.fileExists(atPath: work.path) && there == [] && model.photosRequest != nil)
        quit(model)
    }

    enum Meanwhile: CaseIterable { case waits, waitsInVain, goesOn }
    /// It had begun when the time was over, so nobody can say what becomes of it until the disk answers.
    @Test(arguments: Meanwhile.allCases) func throwingAwayThatHasBegunIsLeftOpen(_ user: Meanwhile) async throws {
        let size = Int64(try Data(contentsOf: photo()).count), gate = Gate(), files = FileManager.default, support = work.deletingLastPathComponent().path
        let copies = copies(most: size * 2 + 10), model = try await offered(copies, beforeRemoving: gate.pass), before = try Data(contentsOf: work)
        let making = Task { await model.makeRoom() }
        try await waitUntil(within: .seconds(20)) { model.throwingAway != nil }
        #expect(gate.isReached && model.throwingAway == .open && model.offer == nil && model.isMakingRoom && model.photosRequest == nil)
        if user == .goesOn {
            // This belongs into the same file, and must not go with what was there.
            let taking = Task { await model.open([try photo()]) }
            try await waitUntil(within: .seconds(5)) { !model.clips.isEmpty }
            #expect(try Data(contentsOf: work) == before && !model.isEverythingChosenKept && model.throwingAway == nil)
            gate.open()
            try await taking.value
        } else {
            if user == .waitsInVain { try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: support) }
            gate.open()
        }
        await making.value
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: support)
        #expect(!model.isMakingRoom && model.photosRequest == nil)
        switch user {
        case .waits: #expect(model.throwingAway == .done && !files.fileExists(atPath: work.path) && there == [])
        case .waitsInVain: #expect(try model.throwingAway == .failed && Data(contentsOf: work) == before && there == ["A.jpeg", "B.jpeg"])
        case .goesOn:
            #expect(model.throwingAway == nil && model.isEverythingChosenKept && there == [])
            #expect(try UnfinishedWork(file: work).all().first?.text.contains(model.clips[0].url.lastPathComponent) == true)
        }
        quit(model)
    }

    /// Tidying up that was asked for before something arrived, and comes late.
    @Test func tidyingUpLateLeavesWhatIsNewer() async throws {
        let copies = copies(), old = try await copies.fetch(try picked("Old")), made = copies.made
        let new = try await copies.fetch(try picked("New"))
        copies.tidy(made: made) { .init() }
        #expect(there == ["New.jpeg"] && !FileManager.default.fileExists(atPath: old.path))
        copies.tidy { .init(here: [new]) }
        #expect(there == ["New.jpeg"])
        copies.tidy { .init() }
        #expect(there == [])
    }

    /// Files from a folder can be stopped, too. What is open already stays.
    @Test func openingFilesCanBeStopped() async throws {
        let model = open(copies()), names = ["1", "2 Stuck", "3"]
        let files = try names.map { name in
            let file = folder.url.appending(path: name + ".jpeg")
            try FileManager.default.copyItem(at: try photo(), to: file)
            return file
        }
        let isReached = OSAllocatedUnfairLock(initialState: false)
        model.clipOpener = { url in
            try await URL.$beforeLooking.withValue({ if $0 == files[1] { isReached.withLock { $0 = true }; Thread.sleep(forTimeInterval: 8) } }) { try await Clip.open(url) }
        }
        let opening = Task { await model.open(files) }
        defer { opening.cancel() }
        try await waitUntil(within: .seconds(20)) { isReached.withLock { $0 } }
        #expect(model.canStopOpening)
        let clock = ContinuousClock(), begin = clock.now
        model.stopOpening()
        await opening.value
        #expect(clock.now - begin < .seconds(4) && model.clips.map(\.url) == [files[0]] && model.rejections.isEmpty)
        #expect(!model.canStopOpening && !model.isOpeningFiles)
        quit(model)
    }

    /// Some of it still fits, and takes the place of the work of last time. Then there is room for the rest.
    @Test func whatDidNotFitBesideTheLastVideoFitsAfterwards() async throws {
        let most = Int64(try Data(contentsOf: photo()).count) * 3 + 10
        var model: AppModel? = open(copies(most: most))
        await model?.take([try picked("A"), try picked("B")], for: .more)
        model.map(quit)
        model = nil
        let next = open(copies(most: most))
        next.startFresh()
        await next.take([try picked("C"), try picked("D")], for: .more)
        #expect(next.clips.count == 1 && next.rejections.map(\.problem) == [.roomAgain] && next.offer == nil && there == ["C.jpeg"])
        await next.take([try picked("D")], for: .more)
        #expect(next.rejections.isEmpty && there == ["C.jpeg", "D.jpeg"])
        quit(next)
    }

    /// The app before an update is still closing when the new one asks. Whatever that one or a third one tidies up, Undo works.
    @Test func workGoesOnOnlyWithItsCopiesInHand() async throws {
        var old: AppModel? = open(copies())
        await old?.take([try picked("A"), try picked("B")], for: .more)
        old?.updates.handOver()
        let next = open(copies())
        #expect(next.workOfLastTime?.clips.count == 2)
        next.patienceWithOthers = .milliseconds(300)
        await next.carryOn()
        #expect(next.isLastWorkElsewhere && next.isAskingAboutLastTime && next.clips.isEmpty && !next.isOpeningFiles)
        next.patienceWithOthers = .seconds(20)
        let going = Task { await next.carryOn() }
        try await Task.sleep(for: .milliseconds(500))
        #expect(next.isOpeningFiles && next.clips.isEmpty)
        old?.close()
        weak let gone = old
        old = nil
        try await waitUntil(within: .seconds(10)) { gone == nil }
        await going.value
        #expect(next.clips.count == 2 && !next.isLastWorkElsewhere && !next.isAskingAboutLastTime)
        // The work that is kept does not name it any more.
        next.remove(next.clips[0])
        copies().tidy { .init(work: (try? String(contentsOf: self.work, encoding: .utf8)) ?? "") }
        #expect(there == ["A.jpeg", "B.jpeg"])
        next.undo()
        #expect(next.clips.map(\.url.friendlyName) == ["A", "B"] && next.clips.allSatisfy(\.isFileUntouched))
        quit(next)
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

    /// A disk may fail at any time, also only once. A folder that could not be looked into is not an empty one. It does not matter which
    /// look it is, or whether this app had the folder before.
    @Test(arguments: [1, 2], [false, true]) func aFolderThatCannotBeLookedIntoIsNotEmpty(_ look: Int, isHeldBefore: Bool) async throws {
        var first: PhotosCopies? = copies()
        let copy = try #require(try await first?.fetch(try picked("A"))), owner = copy.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
        first = nil
        let looks = OSAllocatedUnfairLock(initialState: 0)
        let next = PhotosCopies(folder: place, free: { _, _ in 100_000_000_000 }, list: { place in
            if place.lastPathComponent == owner, looks.withLock({ $0 += 1; return $0 }) == look { throw POSIXError(.EIO) }
            return try FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: nil)
        })
        if isHeldBefore { #expect(next.hold([copy])) }
        let needed = PhotosCopies.Needed(work: copy.path)
        next.tidy { needed }
        #expect(there == ["A.jpeg"] && looks.withLock { $0 } == look)
        // It keeps what it had, and nothing that it only took for this.
        #expect(copies().hold([copy]) == !isHeldBefore)
        next.tidy { needed }
        #expect(there == ["A.jpeg"])
        next.tidy { .init() }
        #expect(there == [] && folders == [])
    }

    /// Something else is in there, which looks like nothing to the app. It is not its own to delete.
    @Test func aFolderWithSomethingElseInItStays() async throws {
        let owner = place.appending(path: UUID().uuidString), copy = owner.appending(path: UUID().uuidString), other = owner.appending(path: "Other")
        for place in [copy, other] {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: place.appending(path: "note.txt"))
        }
        let next = copies()
        next.tidy { .init() }
        #expect(try FileManager.default.contentsOfDirectory(atPath: owner.path) == ["Other"] && Data(contentsOf: other.appending(path: "note.txt")) == Data("x".utf8))
        try FileManager.default.removeItem(at: other)
        next.tidy { .init() }
        #expect(folders == [])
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
        model.chooseFromPhotosAgain() // which is still about this clip
        #expect(model.rejections.isEmpty && model.photosRequest?.id == clip.id)
        model.photosRequest = nil
        await model.take([item("Film", [.quickTimeMovie], .file(video))], for: .again(clip))
        #expect(model.troubles.isEmpty && model.rejections.isEmpty && model.clips.count == 1 && model.clips[0].keptRanges == marked && there == ["Film.mov"])
        quit(model)
    }
}
