@preconcurrency import AVFoundation
import CryptoKit
import SwiftUI
import Testing
@testable import EditorCore
@testable import VideoEditor

/// Plays the place where the songs are, so that the real addresses and rules are used without any network.
private final class StandIn: URLProtocol, @unchecked Sendable {
    enum Answer: Sendable {
        /// Without a promise it does not say how much there is.
        case data(Data, promising: Int?), redirect(String), status(Int), failing(URLError.Code)
        /// So much of it, and then the connection is gone, or silent, or gives a little every 50 ms.
        case part(Data, of: Int, then: End)
    }
    enum End: Sendable { case broken, silence, trickle }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var answers: [String: Answer] = [:]
    nonisolated(unsafe) private static var asked: [URLRequest] = []
    private let mine = NSLock()
    private var isOver = false

    static func play(_ answers: [String: Answer]) { lock.withLock { self.answers = answers; asked = [] } }
    static func change(_ url: String, _ answer: Answer) { lock.withLock { answers[url] = answer } }
    static var requests: [URLRequest] { lock.withLock { asked } }
    static var addresses: [String] { requests.compactMap { $0.url?.absoluteString } }

    static let release = "https://github.com/minhtu2501/video-editor-music/releases/download/music-v1/"
    static let list = release + "music-catalog.json"
    static let storage = "https://release-assets.githubusercontent.com/"

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { mine.withLock { isOver = true } }

    private func later(_ seconds: Double, _ body: @escaping @Sendable () -> Void) {
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { if !self.mine.withLock({ self.isOver }) { body() } }
    }
    private func trickle(_ data: Data) {
        guard !data.isEmpty else { client?.urlProtocolDidFinishLoading(self); return }
        client?.urlProtocol(self, didLoad: Data(data.prefix(5000)))
        later(0.05) { self.trickle(Data(data.dropFirst(5000))) }
    }

    override func startLoading() {
        let url = request.url!
        let answer = Self.lock.withLock { Self.asked.append(request); return Self.answers[url.absoluteString] ?? .status(404) }
        func respond(_ status: Int, _ headers: [String: String] = [:]) -> HTTPURLResponse {
            HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        }
        switch answer {
        case .data(let data, let promised):
            client?.urlProtocol(self, didReceive: respond(200, promised.map { ["Content-Length": "\($0)"] } ?? [:]), cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
        case .part(let data, let count, let end):
            client?.urlProtocol(self, didReceive: respond(200, ["Content-Length": "\(count)"]), cacheStoragePolicy: .notAllowed)
            if end == .trickle { return trickle(data) }
            client?.urlProtocol(self, didLoad: data)
            if end == .broken { client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost)) }
            return
        case .redirect(let place):
            let response = respond(302, ["Location": place])
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: place)!), redirectResponse: response)
            // Only if nobody goes there. Said at once, it could overtake the answer from the new place.
            later(0.2) {
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocolDidFinishLoading(self)
            }
            return
        case .status(let status):
            client?.urlProtocol(self, didReceive: respond(status), cacheStoragePolicy: .notAllowed)
        case .failing(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
            return
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Songs that are not on this Mac yet. They are made here and are nothing but tones.
@Suite(.serialized, .timeLimit(.minutes(5))) struct OnlineMusicTests {
    private let folder = try! TemporaryFolder()
    private var kept: URL { folder.url.appending(path: "Online Music") }
    private let nobody: @Sendable () async -> [Music?] = { [] }

    private func music(room: Int = 150_000_000, patience: Double = 20, longest: Double = 600) -> OnlineMusic {
        OnlineMusic(server: ReleaseServer(protocols: [StandIn.self]), folder: kept, room: room, patience: patience, longest: longest)
    }

    /// The contents of an `.m4a` file.
    private func tone(_ pitch: Double = 400, height: Double = 0.2, seconds: Double = 6, rate: Double = 48_000) throws -> Data {
        let url = folder.url.appending(path: "\(UUID()).m4a")
        do {
            let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2],
                                       commonFormat: .pcmFormatFloat32, interleaved: false)
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(seconds * rate))!
            buffer.frameLength = buffer.frameCapacity
            for index in 0..<Int(buffer.frameLength) {
                let value = Float(height * sin(Double(index) * 2 * .pi * pitch / rate))
                buffer.floatChannelData![0][index] = value
                buffer.floatChannelData![1][index] = value
            }
            try file.write(from: buffer)
        }
        defer { try? FileManager.default.removeItem(at: url) }
        return try Data(contentsOf: url)
    }

    private static func sum(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    private static func record(_ id: String, _ data: Data, changing changes: [String: Any?] = [:]) -> [String: Any] {
        var record: [String: Any] = ["id": id, "title": ["en": "Song \(id)", "vi": "Bài \(id)"], "mood": "gentle", "author": "me", "licence": "CC0 1.0 Universal",
                                     "size": data.count, "seconds": 6, "loudness": -17, "peak": 0.2, "sha256": sum(data)]
        for (key, value) in changes { record[key] = value }
        return record
    }
    private static func list(_ records: [[String: Any]]) throws -> Data { try JSONSerialization.data(withJSONObject: ["songs": records]) }

    /// Puts songs online: the list and the files, behind the redirects that GitHub uses.
    @discardableResult private func publish(_ songs: [(id: String, data: Data)]) throws -> [OnlineSong] {
        let list = try Self.list(songs.map { Self.record($0.id, $0.data) })
        var answers: [String: StandIn.Answer] = [StandIn.list: .redirect(StandIn.storage + "list"), StandIn.storage + "list": .data(list, promising: list.count)]
        for song in songs {
            answers[StandIn.release + "\(song.id).m4a"] = .redirect(StandIn.storage + song.id)
            answers[StandIn.storage + song.id] = .data(song.data, promising: song.data.count)
        }
        StandIn.play(answers)
        return try OnlineMusic.songs(in: list)
    }

    private func names() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: kept.path)) ?? []).sorted() }

    /// What is no longer needed goes a moment later.
    private func settle() async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while names().contains(where: { $0.hasPrefix(".") }), .now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func photo(_ seconds: Int) throws -> Clip {
        var clip = Clip(photo: try Fixture(size: CGSize(width: 160, height: 90)).writePhoto(in: folder))
        clip.duration = CMTime(value: CMTimeValue(seconds), timescale: 1)
        return clip
    }

    // MARK: The list

    @Test func theListIsFetchedOnceAndRead() async throws {
        try publish([("sea", Data("a".utf8)), ("old-boat-2", Data("b".utf8))])
        let songs = try await music().songs()
        #expect(songs.map(\.id) == ["sea", "old-boat-2"] && songs[0].title(in: "vi") == "Bài sea" && songs[0].title(in: "en") == "Song sea" && songs[0].mood == "gentle")
        #expect(StandIn.addresses == [StandIn.list, StandIn.storage + "list"])
        // Nothing about the user, and nothing from an earlier request.
        for request in StandIn.requests { #expect(Set((request.allHTTPHeaderFields ?? [:]).keys).isSubset(of: ["Accept", "Accept-Encoding", "Accept-Language", "User-Agent"]), "\(request.allHTTPHeaderFields ?? [:])") }
        #expect(names() == [])
    }

    /// Before anything has been put online, and before any song has.
    @Test func nothingOnlineIsNoProblem() async throws {
        StandIn.play([:])
        #expect(try await music().songs() == [])
        try publish([])
        #expect(try await music().songs() == [])
    }

    @Test func aListThatIsNotRightIsNotUsed() async throws {
        let data = Data("a".utf8), good = Self.record("sea", data)
        let bad: [[[String: Any]]] = [
            [good, good], [good, Self.record("../sea", Data("b".utf8))],
            [Self.record("sea", data, changing: ["sha256": "abc"])], [Self.record("sea", data, changing: ["sha256": "../../" + String(repeating: "a", count: 58)])],
            [Self.record("sea", data, changing: ["size": 15_000_001])], [Self.record("sea", data, changing: ["size": 0])],
            [Self.record("sea", data, changing: ["title": ["en": "Sea"]])], [Self.record("sea", data, changing: ["mood": Any?.none])],
            [Self.record("sea", data, changing: ["seconds": 3])], [Self.record("Sea", data)], [Self.record("", data)], [Self.record("sea?x=1", data)],
            [Self.record("sea", data, changing: ["title": ["en": "Sea", "vi": String(repeating: "a", count: 101)]])], [Self.record("sea", data, changing: ["title": ["en": "Sea\n", "vi": "Biển"]])],
            [Self.record("sea", data, changing: ["title": ["en": "Sea\u{202e}", "vi": "Biển"]])], (0...200).map { Self.record("sea-\($0)", data) },
        ]
        // So that the tool that packs the songs refuses it, too.
        #expect(throws: (any Error).self) { try OnlineMusic.songs(in: Self.list([good]) + Data(repeating: 32, count: 500_000)) }
        #expect(try OnlineMusic.songs(in: Self.list((0..<200).map { Self.record("sea-\($0)", data) })).count == 200)
        for list in try bad.map(Self.list) + [Data("<html>".utf8), Data("{}".utf8), Data()] {
            StandIn.play([StandIn.list: .data(list, promising: list.count)])
            await #expect(throws: SongProblem.notReachable, "\(String(decoding: list, as: UTF8.self))") { try await music().songs() }
        }
    }

    private static let failures: [(String, StandIn.Answer, SongProblem)] = [
        ("offline", .failing(.notConnectedToInternet), .offline), ("no such place", .failing(.cannotFindHost), .offline),
        ("no secure connection", .failing(.serverCertificateUntrusted), .notReachable), ("server trouble", .status(500), .notReachable),
        ("too many requests", .status(429), .notReachable),
        ("said to be too large", .data(Data("{}".utf8), promising: 2_000_000_000), .notReachable), ("too large", .data(Data(count: 16_000_000), promising: nil), .notReachable),
        ("elsewhere", .redirect("https://example.com/x"), .notReachable), ("not encrypted", .redirect("http://release-assets.githubusercontent.com/x"), .notReachable),
        ("another port", .redirect("https://release-assets.githubusercontent.com:8443/x"), .notReachable), ("with a login", .redirect("https://me:secret@release-assets.githubusercontent.com/x"), .notReachable),
        ("another project", .redirect("https://github.com/other/video-editor/x"), .notReachable),
        ("broken off", .part(Data(count: 30_000), of: 60_000, then: .broken), .offline), ("cut off", .data(Data(count: 5000), promising: 6000), .notReachable),
        ("silent at once", .part(Data(), of: 60_000, then: .silence), .tooSlow), ("silent in the middle", .part(Data(count: 30_000), of: 60_000, then: .silence), .tooSlow),
        ("endless", .part(Data(count: 400_000), of: 400_000, then: .trickle), .tooSlow),
    ]

    /// The same for the list and for a song.
    @Test(arguments: failures.indices) func whatGoesWrongOnTheWayIsNoticed(index: Int) async throws {
        let (name, answer, problem) = Self.failures[index]
        let song = try #require(try publish([("sea", Data(count: 400_000))]).first), music = music(patience: 0.5, longest: 0.8)
        for address in [StandIn.list, StandIn.release + "sea.m4a"] { StandIn.change(address, answer) }
        let clock = ContinuousClock(), begin = clock.now
        await #expect(throws: problem, "\(name)") { try await music.songs() }
        await #expect(throws: problem, "\(name)") { try await music.get(song, needed: nobody) }
        #expect(clock.now - begin < .seconds(8), "\(name)")
        // Nobody went where they should not.
        #expect(StandIn.addresses == [StandIn.list, StandIn.release + "sea.m4a"], "\(name)")
        #expect(names() == [])
    }

    // MARK: A song

    @Test func aSongIsFetchedOnceAndIsAsLoudAsAnyOther() async throws {
        let data = try tone(997, height: 0.4), song = try #require(try publish([("sea", data)]).first)
        let told = Told()
        let found = try await music().get(song, needed: nobody) { told.add($0) }
        #expect(StandIn.addresses == [StandIn.release + "sea.m4a", StandIn.storage + "sea"])
        try await settle()
        #expect(names() == [Self.sum(data) + ".m4a"])
        let file = kept.appending(path: names()[0])
        #expect(try Data(contentsOf: file) == data && FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        #expect(!told.all.isEmpty && told.all == told.all.sorted() && told.all.allSatisfy { (0...1).contains($0) })
        // Like the same file as a song of the user's own.
        let own = try await Music(at: file)
        #expect(found.online == song && found.gain == own.gain && found.height == own.height && !found.isOwn)
        // And the second time without any request, even without a network.
        StandIn.play([:])
        #expect(try await music().get(song, needed: nobody) == found)
        #expect(StandIn.requests.isEmpty)
    }

    /// Under a photo, a clip with sound and another photo, long enough for the song to begin again: as loud as a built-in one at
    /// every moment, and the saved video sounds like the preview. The tool that packs the songs makes 48,000 samples a second, but
    /// the app would take others, too.
    @Test(arguments: [44_100.0, 48_000]) func inTheVideoItIsLikeABuiltInSong(rate: Double) async throws {
        let data = try tone(height: 0.4, rate: rate), song = try #require(try publish([("sea", data)]).first)
        let found = try await music().get(song, needed: nobody), builtIn = folder.url.appending(path: "Music")
        try FileManager.default.createDirectory(at: builtIn, withIntermediateDirectories: true)
        try data.write(to: builtIn.appending(path: "sea.m4a"))
        try Data(#"{"songs":[{"id":"sea","title":{"en":"Sea"},"mood":{"en":"Calm"},"loudness":-17,"peak":0.4}]}"#.utf8).write(to: builtIn.appending(path: "catalog.json"))
        StandIn.play([:])
        try await OnlineMusic.$current.withValue(music()) {
            try await SongCatalog.$current.withValue(SongCatalog(folder: builtIn)) {
                let clip = try await Fixture(size: CGSize(width: 160, height: 90), frames: 180, sound: .init(channels: 1, isAAC: false, tones: [0...9], pitch: 1000)).clip(in: folder)
                let plan = EditPlan(clips: [try photo(8), clip, try photo(6)], music: found)
                let watched = try await mixedSound(of: Assembly(plan))
                let like = try await mixedSound(of: Assembly(EditPlan(clips: plan.clips, music: Music(song: .builtIn("sea"), gain: found.gain, height: found.height))))
                // macOS does not round the last bit in the same way every time, not even for the very same plan, and it does not
                // begin a fade at exactly the same sample. At -80 dB nobody hears that.
                let apart = zip(watched, like).map { abs($0 - $1) }, wrong = apart.indices.filter { apart[$0] > 1e-4 }
                #expect(watched.count == like.count && wrong.isEmpty,
                        "\(wrong.count) samples from \(wrong.first ?? 0) to \(wrong.last ?? 0), up to \(apart.max() ?? 0)")
                let saved = try await DecodedVideo(MovieSaver.save(plan, to: .init(folder: folder.url, name: "x")).url)
                // Another number of samples a second may leave out a few at the very end of the mix. The file has silence for them.
                #expect(saved.left.count == 19 * 48_000 && (0...64).contains(saved.left.count - watched.count))
                func levels(_ samples: [Float]) -> [Double] { stride(from: 0, to: samples.count - 4799, by: 4800).map { strength(of: 400, in: samples[$0..<$0 + 4800]) } }
                let (preview, file) = (levels(watched), levels(saved.left)), full = preview[30], low = full * MusicBed.low / MusicBed.full
                #expect(zip(preview, file).allSatisfy { abs($0 - $1) < 0.006 })
                // Loud over the photo and low under the clip, each where only one round of the song is heard.
                #expect(preview[20..<35].allSatisfy { abs($0 - full) < full * 0.05 } && preview[107..<125].allSatisfy { abs($0 - low) < low * 0.1 }, "\(preview)")
                #expect(full > 0.05)
            }
        }
        #expect(StandIn.requests.isEmpty)
    }

    private final class Told: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Double] = []
        func add(_ value: Double) { lock.withLock { values.append(value) } }
        var all: [Double] { lock.withLock { values } }
    }

    /// It came as it was sent, and still it is not the song, or no song at all.
    @Test func onlyTheVeryFileThatWasPromisedIsUsed() async throws {
        let data = try tone(), song = try #require(try publish([("sea", data)]).first), address = StandIn.storage + "sea"
        var other = data
        other[other.count / 2] ^= 1
        for wrong in [other, Data(data.dropLast()), Data()] {
            StandIn.change(address, .data(wrong, promising: wrong.count))
            await #expect(throws: SongProblem.damagedOnTheWay) { try await music().get(song, needed: nobody) }
        }
        // Nor one that is shorter than was said, or longer.
        for (data, problem) in [(Data("This is not a song.".utf8), SongProblem.unreadable), (try tone(seconds: 2), .tooShort), (try tone(seconds: 7), .damagedOnTheWay), (try tone(height: 0), .unreadable)] {
            let song = try #require(try publish([("sea", data)]).first)
            await #expect(throws: problem) { try await music().get(song, needed: nobody) }
        }
        try await settle()
        #expect(names() == [])
        // There is no place for it.
        try Data().write(to: kept)
        try publish([("sea", data)])
        await #expect(throws: SongProblem.notKept) { try await music().get(song, needed: nobody) }
    }

    @Test func aFileThatWasChangedOnThisMacIsFetchedAgain() async throws {
        let data = try tone(), song = try #require(try publish([("sea", data)]).first), music = music()
        let found = try await music.get(song, needed: nobody), file = kept.appending(path: Self.sum(data) + ".m4a"), own = try #require(try music.file(of: song))
        #expect(own != file)
        var other = data
        other[other.count / 2] ^= 1
        // What is played is what was checked, whatever happens in the shared folder. And if macOS has tidied up, it comes from there again.
        try other.write(to: file)
        #expect(try music.file(of: song) == own && Data(contentsOf: own) == data)
        try data.write(to: file)
        try FileManager.default.removeItem(at: own.deletingLastPathComponent())
        let next = try #require(try music.file(of: song))
        #expect(try Data(contentsOf: next) == data)
        // Neither is what it was: another recording, a much larger file, another file altogether, something that never ends.
        for change in [{ try other.write(to: $0) }, { try (data + Data(count: 50_000_000)).write(to: $0) },
                       { try data.write(to: folder.url.appending(path: "real.m4a")); try FileManager.default.createSymbolicLink(at: $0, withDestinationURL: folder.url.appending(path: "real.m4a")) },
                       { #expect(mkfifo($0.path, 0o600) == 0) }, { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: false) }] as [(URL) throws -> Void] {
            for place in [file, next] {
                try? FileManager.default.removeItem(at: place)
                try change(place)
            }
            #expect(try music.file(of: song) == nil)
        }
        for place in [file, next] { try FileManager.default.removeItem(at: place) }
        await OnlineMusic.$current.withValue(music) { await #expect(throws: SongProblem.notHereAnyMore) { try await found.file() } }
        #expect(try await music.get(song, needed: nobody) == found)
        #expect(try Data(contentsOf: file) == data)
    }

    @Test func aStopTakesEffectAtOnce() async throws {
        let data = try tone(), song = try #require(try publish([("sea", data)]).first)
        StandIn.change(StandIn.storage + "sea", .part(data.prefix(40_000), of: data.count, then: .silence))
        let told = Told(), music = music()
        let getting = Task { try await music.get(song, needed: nobody) { told.add($0) } }
        defer { getting.cancel() } // even if nothing is ever told
        try await waitUntil { !told.all.isEmpty }
        let clock = ContinuousClock(), begin = clock.now
        getting.cancel()
        await #expect(throws: (any Error).self) { try await getting.value }
        #expect(clock.now - begin < .seconds(3))
        try await settle()
        #expect(names() == [])
    }

    /// All of it but the last few bytes, which are too few to count as a sign that nothing comes any more.
    @Test func theTimeIsUpEvenIfOnlyTheVeryEndIsMissing() async throws {
        let data = try tone(), song = try #require(try publish([("sea", data)]).first), clock = ContinuousClock(), begin = clock.now
        StandIn.change(StandIn.storage + "sea", .part(data.dropLast(100), of: data.count, then: .silence))
        await #expect(throws: SongProblem.tooSlow) { try await music(patience: 20, longest: 1).get(song, needed: nobody) }
        #expect(clock.now - begin < .seconds(5))
    }

    /// A small file that says that its sound is in another one, next to it. The checksum of the small one says nothing about that.
    @Test func theSoundIsInTheVeryFile() async throws {
        let far = folder.url.appending(path: "far.m4a"), near = folder.url.appending(path: "near.m4a"), written = folder.url.appending(path: "near.mov")
        try tone().write(to: far)
        let movie = AVMutableMovie(), asset = AVURLAsset(url: far)
        try movie.insertTimeRange(CMTimeRange(start: .zero, duration: try await asset.load(.duration)), of: asset, at: .zero, copySampleData: false)
        try movie.writeHeader(to: written, fileType: .mov, options: .addMovieHeaderToDestination)
        try FileManager.default.moveItem(at: written, to: near)
        // Otherwise it is a song like any other, and macOS plays it.
        #expect(try Data(contentsOf: near).count < 10_000)
        #expect(try await Music(at: near).gain > 0)
        let song = try #require(try publish([("sea", try Data(contentsOf: near))]).first)
        await #expect(throws: SongProblem.unreadable) { try await SongFile(url: near, isClosed: true) }
        await #expect(throws: SongProblem.unreadable) { try await music().get(song, needed: nobody) }
    }

    /// The part that is checked is as long as was said. But before it there is a long silence, and next to it another track that is
    /// longer and switched on, too. None of that was listened to, so none of it is ever played.
    @MainActor @Test func onlyWhatWasCheckedIsHeard() async throws {
        let song = folder.url.appending(path: "song.m4a"), more = folder.url.appending(path: "more.m4a"), written = folder.url.appending(path: "whole.mov")
        try tone(400).write(to: song)
        try tone(900, seconds: 40).write(to: more)
        let movie = AVMutableMovie(), silence = CMTime(value: 20, timescale: 1)
        movie.defaultMediaDataStorage = AVMediaDataStorage(url: written)
        for (url, start) in [(song, silence), (more, .zero)] {
            let asset = AVURLAsset(url: url), track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
            let copy = try #require(movie.addMutableTrack(withMediaType: .audio, copySettingsFrom: track))
            try copy.insertTimeRange(try await track.load(.timeRange), of: track, at: .zero, copySampleData: true)
            if start > .zero { copy.insertEmptyTimeRange(CMTimeRange(start: .zero, duration: start)) }
        }
        try movie.writeHeader(to: written, fileType: .mov, options: .addMovieHeaderToDestination)
        let whole = AVURLAsset(url: written), data = try Data(contentsOf: written)
        let (length, tracks) = try await whole.load(.duration, .tracks)
        #expect(length.seconds > 39 && tracks.count == 2)

        let online = try #require(try publish([("sea", data)]).first)
        try await OnlineMusic.$current.withValue(music()) {
            let model = AppModel()
            model.listening.player.isMuted = true
            await model.listen(to: online)
            #expect(model.songProblem == nil && model.listening.song?.online == online)
            let heard = try #require(model.listening.player.currentItem?.asset)
            model.listening.stop()
            let (length, tracks) = try await heard.load(.duration, .tracks)
            #expect(abs(length.seconds - 6) < 0.2 && tracks.count == 1)
            // From the first moment to the last it is the song, and nothing of the other track.
            let samples = try await sound(of: heard)
            #expect(abs(samples.count - 6 * 48_000) < 9600)
            for start in stride(from: 4800, to: samples.count - 14_400, by: 9600) {
                let part = samples[start..<start + 9600]
                #expect(strength(of: 400, in: part) > 0.15 && strength(of: 900, in: part) < 0.01, "at \(start)")
            }
        }
    }

    /// The left side of the only track.
    private func sound(of asset: AVAsset) async throws -> [Float] {
        let reader = try AVAssetReader(asset: asset), track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        reader.add(output)
        #expect(reader.startReading())
        var result: [Float] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let data = try sample.dataBuffer?.dataBytes() else { continue }
            data.withUnsafeBytes { let all = $0.bindMemory(to: Float.self); result += stride(from: 0, to: all.count, by: 2).map { all[$0] } }
        }
        return result
    }

    // MARK: How much is kept

    private func name(_ data: Data) -> String { Self.sum(data) + ".m4a" }

    /// There is room for one. Whoever comes later has to do without, and nobody loses anything.
    @Test func twoOpenCopiesOfTheAppDoNotTakeAwayEachOthersSongs() async throws {
        let data = try [tone(), tone(500)], songs = try publish([("sea", data[0]), ("boat", data[1])]), room = data.map(\.count).max()! + 1000
        var one: OnlineMusic? = music(room: room)
        let other = music(room: room), first = try #require(try await one?.get(songs[0], needed: nobody))
        await #expect(throws: SongProblem.notKept) { try await other.get(songs[1], needed: nobody) }
        #expect(try names() == [name(data[0])] && other.file(of: songs[1]) == nil)
        try await OnlineMusic.$current.withValue(try #require(one)) {
            let file = try await first.file()
            #expect(try Data(contentsOf: file) == data[0])
        }
        // Somebody has tidied up. It comes back even if another one has taken the room, as soon as that is not in use any more.
        try FileManager.default.removeItem(at: kept)
        _ = try await other.get(songs[1], needed: nobody)
        #expect(try one?.file(of: songs[0]) != nil && names() == [name(data[1])])
        await #expect(throws: SongProblem.notKept) { try await one?.get(songs[0], needed: nobody) }
        try FileManager.default.removeItem(at: #require(try other.file(of: songs[1])))
        _ = try await one?.get(songs[0], needed: nobody)
        #expect(names() == [name(data[0])])
        // Once it is closed, its song is only one that was used before.
        one = nil
        _ = try await other.get(songs[1], needed: nobody)
        #expect(names() == [name(data[1])])
        // At the same time, both want room.
        try FileManager.default.removeItem(at: kept)
        let (three, four) = (music(room: room), music(room: room))
        async let a = try? three.get(songs[0], needed: nobody), b = try? four.get(songs[1], needed: nobody)
        let got = await (a, b)
        #expect((got.0 == nil) != (got.1 == nil) && names() == [name(data[got.0 == nil ? 1 : 0])])
        #expect(try (three.file(of: songs[0]) != nil) == (got.0 != nil) && (four.file(of: songs[1]) != nil) == (got.1 != nil))
    }

    /// Between the moment in which a song has arrived and the one in which the plan with it is on the disk, only the app itself
    /// knows about it. Room for one, and the other copy of the app wants it at the worst moment.
    @MainActor @Test(arguments: [false, true]) func aSongThatWasJustChosenIsThereAfterClosing(isPlanLate: Bool) async throws {
        let data = try [tone(), tone(500)], songs = try publish([("sea", data[0]), ("boat", data[1])]), room = data.map(\.count).max()! + 1000
        let file = folder.url.appending(path: "support/unfinished.json"), plan = EditPlan(clips: [try photo(3)])
        let work = UnfinishedWork(file: file), readers = UnfinishedWork(file: file)
        try work.keep(plan)
        let needed = { @Sendable in [try readers.music()] }
        var mine: OnlineMusic? = music(room: room)
        let other = music(room: room), found = try #require(try await mine?.get(songs[0], needed: needed))
        func write() throws { var plan = plan; plan.music = found; try work.keep(plan) }
        if isPlanLate {
            // The other one comes first, while the plan still says that there is no music.
            await #expect(throws: SongProblem.notKept) { try await other.get(songs[1], needed: needed) }
            try write()
            withExtendedLifetime(mine) {}
            mine = nil
        } else {
            // The other one has to wait for the folder, and meanwhile the plan is written and this app closed. What the other one
            // knew before does not count.
            let hold = open(kept.path, O_RDONLY | O_EXLOCK), asked = StandIn.requests.count
            let getting = Task { try await other.get(songs[1], needed: needed) }
            defer { getting.cancel() }
            try await waitUntil { StandIn.requests.count == asked + 2 }
            try await Task.sleep(for: .seconds(1)) // by now it is listened to, and all that is missing is the folder
            try write()
            mine = nil
            close(hold)
            await #expect(throws: SongProblem.notKept) { try await getting.value }
        }
        work.handOver()
        // Opened again without a network.
        StandIn.play([:])
        try await OnlineMusic.$current.withValue(music(room: room)) {
            let next = AppModel(updates: UpdateModel(updater: nil), unfinished: UnfinishedWork(file: file))
            await next.carryOn()
            next.show(.preview)
            try await waitUntilReady(next.player)
            #expect(next.player.state == .ready && next.music?.online == songs[0] && StandIn.requests.isEmpty)
            _ = try await next.music?.file()
        }
    }

    /// The same in the app: the song was taken out, and comes back with Undo after another copy of the app wanted its room.
    @MainActor @Test func aSongThatComesBackWithUndoIsThereAfterClosing() async throws {
        let data = try [tone(), tone(500)], songs = try publish([("sea", data[0]), ("boat", data[1])]), room = data.map(\.count).max()! + 1000
        let file = folder.url.appending(path: "support/unfinished.json"), picture = try Fixture().writePhoto(in: folder)
        func open() -> AppModel { AppModel(updates: UpdateModel(updater: nil), unfinished: UnfinishedWork(file: file)) }
        await OnlineMusic.$current.withValue(music(room: room)) {
            let model = open()
            await model.open([picture])
            await model.use(songs[0])
            model.use(nil)
            await OnlineMusic.$current.withValue(music(room: room)) {
                let other = open()
                await other.open([picture])
                await other.use(songs[1])
                #expect(other.songProblem == .notKept && other.music == nil)
            }
            model.undo()
            #expect(model.music?.online == songs[0])
            model.updates.handOver()
        }
        StandIn.play([:])
        try await OnlineMusic.$current.withValue(music(room: room)) {
            let next = open()
            await next.carryOn()
            let there = try await next.music?.file()
            #expect(there != nil && next.music?.online == songs[0])
        }
    }

    /// Nobody can say what the work needs, so nothing goes for a new song. What fits all the same comes.
    @MainActor @Test func nothingGoesIfTheWorkCannotBeRead() async throws {
        let data = try [tone(), tone(500), tone(600)], songs = try publish(data.enumerated().map { ("song-\($0.offset)", $0.element) })
        let file = folder.url.appending(path: "support/unfinished.json"), work = UnfinishedWork(file: file), files = FileManager.default
        let store = music(room: data.map(\.count).max()! * 2 + 1000), needed = { @Sendable in [try work.music()] }
        _ = try await store.get(songs[0], needed: needed)
        try work.keep(EditPlan(clips: [try photo(3)]))
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        defer { try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        _ = try await store.get(songs[1], needed: needed)
        await #expect(throws: SongProblem.notKept) { try await store.get(songs[2], needed: needed) }
        #expect(Set(names()) == Set(data.prefix(2).map(name)))
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        _ = try await store.get(songs[2], needed: needed)
        #expect(names().count == 2 && names().contains(name(data[2])))
    }

    /// What it used goes with it. What was left by one that ended otherwise goes later, and nothing that is in use.
    @Test func theFoldersOfAppsThatAreGoneGo() async throws {
        let data = try tone(), song = try #require(try publish([("sea", data)]).first), one = music()
        _ = try await one.get(song, needed: nobody)
        let mine = try #require(try one.file(of: song)).deletingLastPathComponent()
        #expect(try FileManager.default.attributesOfItem(atPath: mine.path)[.posixPermissions] as? Int == 0o700)
        let left = FileManager.default.temporaryDirectory.appending(path: "com.minhtu2501.video-editor.songs-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: false)
        try data.write(to: left.appending(path: name(data)))
        // Named in a similar way, but not by this app.
        let foreign = FileManager.default.temporaryDirectory.appending(path: "com.minhtu2501.video-editor.songs-of-\(UUID())")
        try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: foreign) }
        var other: OnlineMusic? = music()
        let theirs = try #require(try other?.file(of: song)).deletingLastPathComponent()
        #expect(!FileManager.default.fileExists(atPath: left.path) && FileManager.default.fileExists(atPath: mine.path) && theirs != mine)
        #expect(FileManager.default.fileExists(atPath: foreign.path))
        other = nil
        #expect(!FileManager.default.fileExists(atPath: theirs.path) && FileManager.default.fileExists(atPath: mine.path))
    }

    @Test func nothingIsKeptThatDoesNotFit() async throws {
        let data = try [tone(), tone(500)], songs = try publish([("sea", data[0]), ("boat", data[1])]), files = FileManager.default
        let music = music(room: data.map(\.count).max()! + 1000), first = try await music.get(songs[0], needed: nobody), old = kept.appending(path: name(data[0]))
        func refuses(_ needed: @escaping @Sendable () async -> [Music?]) async {
            await #expect(throws: SongProblem.notKept) { try await music.get(songs[1], needed: needed) }
            #expect(files.fileExists(atPath: old.path) && !files.fileExists(atPath: kept.appending(path: name(data[1])).path))
        }
        await refuses { [first] }
        // One that cannot be deleted still takes its room.
        try files.setAttributes([.immutable: true], ofItemAtPath: old.path)
        await refuses(nobody)
        try files.setAttributes([.immutable: false], ofItemAtPath: old.path)
        // Nobody can tell how much is there.
        try files.setAttributes([.posixPermissions: 0o300], ofItemAtPath: kept.path)
        await refuses(nobody)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: kept.path)
        // Another copy of the app is at it, and does not come to an end.
        let hold = open(kept.path, O_RDONLY | O_EXLOCK)
        await refuses(nobody)
        close(hold)
        // Stopped while it was being found out what is needed.
        let told = Told()
        let getting = Task { try await music.get(songs[1], needed: { told.add(1); try? await Task.sleep(for: .seconds(0.3)); return [] }) }
        defer { getting.cancel() }
        try await waitUntil { !told.all.isEmpty }
        getting.cancel()
        await #expect(throws: (any Error).self) { try await getting.value }
        #expect(names() == [name(data[0])])
        _ = try await music.get(songs[1], needed: nobody)
        #expect(names() == [name(data[1])])
    }

    @Test func onlySoManyAreKeptAndNeverWithoutThoseThatAreNeeded() async throws {
        let data = try (0..<5).map { try tone(300 + 100 * Double($0)) }
        let songs = try publish(data.enumerated().map { ("song-\($0.offset)", $0.element) })
        let music = music(room: data.map(\.count).max()! * 3 + 1000)
        func age(_ index: Int, _ hours: Double) throws {
            try FileManager.default.setAttributes([.modificationDate: Date.now - hours * 3600], ofItemAtPath: kept.appending(path: Self.sum(data[index]) + ".m4a").path)
        }
        func here() -> [Int] { data.indices.filter { names().contains(Self.sum(data[$0]) + ".m4a") } }
        var found: [Music] = []
        for index in 0..<3 {
            found.append(try await music.get(songs[index], needed: nobody))
            try age(index, 10 - Double(index))
        }
        // Not a song, and what a download that was cut short has left.
        try Data("x".utf8).write(to: kept.appending(path: "notes.txt"))
        let left = ".\(UUID()).m4a"
        for name in [left, ".mine.m4a"] { try Data("x".utf8).write(to: kept.appending(path: name)) }
        #expect(here() == [0, 1, 2])
        // The oldest is needed, so the next one goes.
        let first = found[0]
        _ = try await music.get(songs[3], needed: { [nil, first] })
        #expect(here() == [0, 2, 3])
        #expect(names().contains("notes.txt") && names().contains(".mine.m4a") && !names().contains(left))
        // Used again, so it is not the oldest any more.
        #expect(try music.file(of: songs[0]) != nil)
        _ = try await music.get(songs[4], needed: nobody)
        #expect(here() == [0, 3, 4])
    }

    // MARK: The plan

    @MainActor @Test func theSongIsKeptWithTheWork() async throws {
        let data = try tone(), song = try #require(try publish([("sea", data)]).first)
        let file = folder.url.appending(path: "support/unfinished.json"), found = try await music().get(song, needed: nobody)
        let plan = EditPlan(clips: [try photo(3)], music: found), work = UnfinishedWork(file: file)
        #expect(try work.music() == nil)
        try work.keep(plan)
        // Another copy of the app may look, too.
        #expect(try UnfinishedWork(file: file).music() == found)
        work.handOver()
        guard case .plan(let next) = UnfinishedWork(file: file).find() else { Issue.record("not found"); return }
        #expect(next.music == found && next.music?.online == song)
        // Anything that could lead somewhere else is not believed.
        let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        for (good, bad) in [("\"sea\"", "\"..\\/..\\/sea\""), (Self.sum(data), "..\\/unfinished"), ("\"size\":\(data.count)", "\"size\":999999999")] {
            #expect(text.contains(good))
            try Data(text.replacing(good, with: bad).utf8).write(to: file)
            #expect(UnfinishedWork(file: file).find() == .unreadable, "\(bad)")
            // Which songs it needs is not known then, and that is something else than none.
            #expect(throws: (any Error).self, "\(bad)") { try UnfinishedWork(file: file).music() }
        }
    }

    /// Written by version 1.4, with the names changed.
    @Test func workFromBeforeThereWereOnlineSongsKeepsItsMusic() throws {
        let clip = #"{"id":"6C0B1F9E-5B0F-4C39-9C3B-2D7C0E1A0003","media":{"photo":{"_0":"file:///tmp/b.jpg"}},"duration":{"value":5,"timescale":1},"pictureStarts":[{"value":0,"timescale":1}],"moments":[]}"#
        let look = #"{"backdrop":"cream","hasFades":true,"hasPhotoMotion":false,"title":"Tết","note":""}"#
        let old = #"{"clips":[\#(clip)],"look":\#(look),"music":{"song":{"builtIn":{"_0":"festive"}},"gain":1.25,"height":0.875}}"#
        let plan = try JSONDecoder().decode(EditPlan.self, from: Data(old.utf8))
        #expect(plan.music == Music(song: .builtIn("festive"), gain: 1.25, height: 0.875) && plan.music?.online == nil && plan.look.title == "Tết")
    }

    // MARK: On the screen

    @MainActor private func waitUntilReady(_ player: PlayerModel) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while player.state == .loading, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    }

    @MainActor private func found(_ model: AppModel) -> [String]? { if case .found(let songs) = model.onlineSongs { songs.map(\.id) } else { nil } }

    /// Everything the user can do, up to the moment in which they open the online songs.
    @MainActor @Test func nothingIsAskedBeforeTheUserOpensTheOnlineSongs() async throws {
        let song = try #require(try publish([("sea", try tone())]).first)
        try await OnlineMusic.$current.withValue(music()) {
            let file = folder.url.appending(path: "support/unfinished.json"), picture = try Fixture().writePhoto(in: folder)
            // Work of last time with an online song that is gone, which is the best reason there could be.
            let before = UnfinishedWork(file: file)
            try before.keep(EditPlan(clips: [try await Clip(at: picture)], music: Music(song: .online(song), gain: 1, height: 1)))
            before.handOver()
            let model = AppModel(updates: UpdateModel(updater: nil), unfinished: UnfinishedWork(file: file))
            await model.carryOn()
            model.show(.preview)
            try await waitUntilReady(model.player)
            #expect(model.player.state == .needsSong(.notHereAnyMore) && ["Bài sea", "Song sea"].contains(model.music?.name))
            model.finishing = .music
            await model.lookForSong()
            if case .unknown = model.onlineSongs {} else { Issue.record("looked for songs") }
            model.finishing = nil
            model.watchAgain()
            await model.lookForSong()
            await model.lookForFiles()
            try await waitUntilReady(model.player)
            model.save(to: .init(folder: folder.url, name: "x"))
            try await waitUntil { !model.isSaving }
            guard case .failed(SongProblem.notHereAnyMore) = model.saving else { Issue.record("\(model.saving as Any)"); return }
            model.goBackAndChange()
            model.use(nil)
            model.watchAgain()
            try await waitUntilReady(model.player)
            model.undo()
            model.save(to: .init(folder: folder.url, name: "y"))
            try await waitUntil { !model.isSaving }
            model.startNewVideo()
            #expect(StandIn.requests.isEmpty)

            // What the tab does as soon as it is seen. Coming back to it asks nothing more.
            await model.lookForOnlineSongs()
            #expect(found(model) == ["sea"] && StandIn.addresses == [StandIn.list, StandIn.storage + "list"])
            await model.lookForOnlineSongs()
            #expect(StandIn.requests.count == 2)
        }
    }

    @MainActor @Test func theListCanBeAskedForAgain() async throws {
        StandIn.play([StandIn.list: .failing(.notConnectedToInternet)])
        try await OnlineMusic.$current.withValue(music()) {
            let model = AppModel()
            await model.lookForOnlineSongs()
            guard case .problem(.offline) = model.onlineSongs else { Issue.record("\(model.onlineSongs)"); return }
            StandIn.play([:])
            await model.lookForOnlineSongs()
            #expect(found(model) == [] && model.songProblem == nil)
            try publish([("sea", Data("a".utf8))])
            await model.lookForOnlineSongs()
            #expect(found(model) == ["sea"])
            // Left before the answer came: that is nobody's problem, and the next time it is asked again.
            let next = AppModel()
            StandIn.play([StandIn.list: .part(Data(), of: 10, then: .silence)])
            let looking = Task { await next.lookForOnlineSongs() }
            defer { looking.cancel() }
            try await waitUntil { !StandIn.requests.isEmpty }
            looking.cancel()
            await looking.value
            guard case .looking = next.onlineSongs else { Issue.record("\(next.onlineSongs)"); return }
            try publish([("sea", Data("a".utf8))])
            await next.lookForOnlineSongs()
            #expect(found(next) == ["sea"])
        }
    }

    @MainActor @Test func anOnlineSongIsHeardUsedAndFoundAgain() async throws {
        let data = try tone(), other = try tone(700), songs = try publish([("sea", data), ("boat", other)])
        try await OnlineMusic.$current.withValue(music()) {
            let model = AppModel()
            model.player.player.volume = 0
            model.listening.player.isMuted = true
            await model.open([try Fixture().writePhoto(in: folder)])
            model.show(.preview)
            try await waitUntilReady(model.player)
            model.finishing = .music
            // To hear it, it has to come, but it does not get into the video.
            await model.listen(to: songs[0])
            #expect(model.listening.song?.online == songs[0] && model.music == nil && !model.isOpeningSong && StandIn.requests.count == 2)
            await model.listen(to: songs[0])
            #expect(model.listening.song == nil)
            await model.use(songs[0])
            #expect(model.music?.online == songs[0] && model.ownSong == nil && StandIn.requests.count == 2)

            // The next one does not come. The first stays, and trying again is for the same purpose.
            StandIn.change(StandIn.storage + "boat", .failing(.notConnectedToInternet))
            await model.listen(to: songs[1])
            #expect(model.songProblem == .offline && model.missedSong?.song == songs[1] && model.music?.online == songs[0] && model.listening.song == nil)
            await model.use(songs[1])
            #expect(model.songProblem == .offline && model.missedSong?.isForVideo == true && model.music?.online == songs[0])
            StandIn.change(StandIn.storage + "boat", .data(other, promising: other.count))
            await model.tryAgain()
            #expect(model.songProblem == nil && model.missedSong == nil && model.music?.online == songs[1])

            // Stopped, or something else decided, while it is on its way.
            try FileManager.default.removeItem(at: #require(try OnlineMusic.current.file(of: songs[0])))
            try FileManager.default.removeItem(at: kept)
            StandIn.change(StandIn.storage + "sea", .part(data.prefix(40_000), of: data.count, then: .silence))
            let decisions: [(Bool, @MainActor () -> Void)] = [(true, { model.stopOpeningSong() }), (true, { model.finishing = nil }), (true, { model.show(.save) }), (false, { model.stopListening() })]
            for (index, (isForVideo, decide)) in decisions.enumerated() {
                model.show(.preview)
                model.finishing = .music
                let coming = Task { if isForVideo { await model.use(songs[0]) } else { await model.listen(to: songs[0]) } }
                defer { coming.cancel() }
                try await waitUntil(within: .seconds(10)) { model.opening?.progress ?? 0 > 0 }
                #expect(model.opening?.online == songs[0] && model.opening?.isForVideo == isForVideo)
                decide()
                #expect(!model.isOpeningSong)
                await coming.value
                #expect(model.music?.online == songs[1] && model.songProblem == nil && model.listening.song == nil && !model.isOpeningSong, "\(index)")
            }
            // Looking for something to hear does not take away what was picked out. That is what the tabs and the moods do, and the
            // way to stop it stays in sight, because that knows nothing about them.
            @MainActor func status() -> CGFloat { NSHostingView(rootView: MusicStatus().environment(model)).fittingSize.height }
            model.finishing = .music
            #expect(status() == 0)
            let coming = Task { await model.use(songs[0]) }
            defer { coming.cancel() }
            try await waitUntil(pause: nil) { model.opening != nil }
            model.stopListening()
            #expect(model.isOpeningSong && status() > 0)
            model.stopOpeningSong()
            await coming.value
            #expect(status() == 0)
            // And so does what came of it.
            StandIn.change(StandIn.storage + "sea", .failing(.notConnectedToInternet))
            await model.use(songs[0])
            model.stopListening()
            #expect(model.songProblem == .offline && model.missedSong?.song == songs[0] && status() > 0)

            // It is gone, and there is no network: like a song of the user's own.
            model.finishing = nil
            try FileManager.default.removeItem(at: #require(try OnlineMusic.current.file(of: songs[1])).deletingLastPathComponent())
            try FileManager.default.removeItem(at: kept)
            model.show(.preview)
            try await waitUntilReady(model.player)
            #expect(model.player.state == .needsSong(.notHereAnyMore))
            StandIn.play([StandIn.release + "boat.m4a": .failing(.notConnectedToInternet)])
            let gone = try #require(model.music?.online)
            await model.use(gone)
            #expect(model.songProblem == .offline && model.player.state == .needsSong(.notHereAnyMore) && model.music?.online == gone)
            // And it comes back with one press, without anything to undo.
            let canUndo = model.session.canUndo
            try publish([("sea", data), ("boat", other)])
            await model.use(gone)
            try await waitUntilReady(model.player)
            #expect(model.player.state == .ready && model.songProblem == nil && model.session.canUndo == canUndo && model.player.plan?.music?.online == gone)
        }
    }

    /// There is room for two, but one is in the video, and one in the work that was not opened again.
    @MainActor @Test func theAppSaysWhichSongsAreNeeded() async throws {
        let data = try [tone(), tone(500), tone(600)], songs = try publish(data.enumerated().map { ("song-\($0.offset)", $0.element) })
        try await OnlineMusic.$current.withValue(music(room: data.map(\.count).max()! * 2 + 1000)) {
            let file = folder.url.appending(path: "support/unfinished.json"), picture = try Fixture().writePhoto(in: folder)
            func here() -> [Int] { data.indices.filter { names().contains(Self.sum(data[$0]) + ".m4a") } }
            let first = AppModel(unfinished: UnfinishedWork(file: file))
            await first.open([picture])
            await first.use(songs[0])
            // Another copy of the app, which cannot keep its work, and does not know what the first one is doing.
            let second = AppModel(unfinished: UnfinishedWork(file: file))
            await second.open([picture])
            await second.use(songs[1])
            await second.use(songs[2])
            #expect(here() == [0, 1] && second.songProblem == .notKept && second.music?.online == songs[1])
            second.use(nil)
            await second.use(songs[2])
            #expect(here() == [0, 2] && second.songProblem == nil && second.music?.online == songs[2])
        }
    }
}
