@preconcurrency import AVFoundation
import Testing
import UniformTypeIdentifiers
@testable import EditorCore

@Suite(.serialized) struct ClipInspectionTests {
    let folder = try! TemporaryFolder()

    private func problem(with url: URL) async -> ClipProblem? {
        do { _ = try await Clip(at: url) } catch { return error }
        return nil
    }

    static let usable: [(String, Fixture)] = [
        ("h264 mov", Fixture(sound: .init())),
        ("h264 mp4, mono", Fixture(fileType: .mp4, sound: .init(sampleRate: 44_100, channels: 1))),
        ("hevc mp4", Fixture(codec: .hevc, fileType: .mp4, sound: .init())),
        ("uncompressed sound", Fixture(sound: .init(isAAC: false))),
        ("no sound", Fixture()),
        ("29.97", Fixture(frameDuration: CMTime(value: 1001, timescale: 30_000))),
        ("4:3", Fixture(size: CGSize(width: 640, height: 480))),
        ("hdr as iPhones record it", Fixture(codec: .hevc, sound: .init(), light: .hlg)),
        ("other hdr", Fixture(codec: .hevc, fileType: .mp4, light: .pq)),
        ("tall", Fixture(size: CGSize(width: 360, height: 640))),
        ("tall, stored sideways", Fixture(size: CGSize(width: 360, height: 640), turns: 1)),
    ]

    @Test(arguments: usable.indices)
    func ordinaryVideosAreAccepted(index: Int) async throws {
        let (name, fixture) = Self.usable[index]
        let clip = try await Clip(at: fixture.write(in: folder))
        #expect(clip.pictureStarts == fixture.pictureEdges.dropLast(), "\(name)")
        // Files round their total length to 1/600 of a second.
        #expect(abs(clip.duration.seconds - fixture.frameDuration.seconds * 90) <= 1.0 / 600, "\(name)")
        #expect(clip.isKeptInFull)
    }

    @Test func unevenPicturesAreKnownOneByOne() async throws {
        let fixture = Fixture(frameDuration: CMTime(value: 10, timescale: 600), codec: .hevc, sound: .init(),
                              pictureDelay: CMTime(value: 7, timescale: 600), stretch: Fixture.phoneRhythm)
        let clip = try await Clip(at: fixture.write(in: folder))
        #expect(clip.pictureStarts == fixture.pictureEdges.dropLast())
        #expect(clip.duration > clip.pictureStarts.last!)
    }

    /// Trimming on a phone keeps all the pictures in the file and only notes which ones to show.
    @Test func trimmedVideosStartAndEndWhereTheyWereTrimmed() async throws {
        let fixture = Fixture(frameDuration: CMTime(value: 10, timescale: 600), stretch: Fixture.phoneRhythm)
        let edges = fixture.pictureEdges, start = edges[20] + CMTime(value: 4, timescale: 600), end = edges[50]
        let url = try edit(try await fixture.write(in: folder), in: folder) {
            $0.removeTimeRange(CMTimeRange(start: end, end: $0.duration))
            $0.removeTimeRange(CMTimeRange(start: edges[30], end: edges[40]))
            $0.removeTimeRange(CMTimeRange(start: .zero, end: start))
        }
        var clip = try await Clip(at: url)
        let expected = [.zero] + edges[21..<30].map { $0 - start } + edges[40..<50].map { $0 - (edges[40] - edges[30]) - start }
        #expect(clip.pictureStarts == expected)
        clip.keepFromHere(at: clip.pictureStarts[12])
        let result = folder.url.appending(path: "result.mp4")
        try await MovieWriter.write(try await Assembly([clip]), to: result) { _ in }
        #expect(try await DecodedVideo(result).markers.first == Marker(clip: 1, frame: 42))
    }

    @Test func slowMotionAndHolesAreTurnedDown() async throws {
        let url = try await Fixture().write(in: folder), second = CMTime(value: 1, timescale: 1)
        let slow = try edit(url, in: folder) { $0.scale(CMTimeRange(start: second, duration: second), toDuration: CMTime(value: 4, timescale: 1)) }
        #expect(await problem(with: slow) == .unsupported)
        let hole = try edit(url, in: folder) { $0.insertEmptyTimeRange(CMTimeRange(start: second, duration: second)) }
        #expect(await problem(with: hole) == .unsupported)
    }

    static let unusable: [(String, ClipProblem, Fixture)] = [
        ("prores", .unsupported, Fixture(frames: 10, codec: .proRes422)),
    ]

    @Test(arguments: unusable.indices)
    func otherVideosAreTurnedDownForTheRightReason(index: Int) async throws {
        let (name, expected, fixture) = Self.unusable[index]
        #expect(await problem(with: try fixture.write(in: folder)) == expected, "\(name)")
    }

    /// Some Dolby Vision files cannot be shown without Dolby's own colours. iPhones do not make them. Others say one
    /// thing about their colours in one place and something else in another.
    @Test(arguments: [(5, 0), (8, 1), (8, 2), (8, 3)])
    func dolbyVisionWithoutAFittingFallbackIsTurnedDown(profile: UInt8, fallback: UInt8) async throws {
        let url = try await Fixture(frames: 10, codec: .hevc, light: .hlg).write(in: folder)
        var file = try Data(contentsOf: url)
        let label = try #require(file.range(of: Data("dvvC".utf8))).upperBound
        file.replaceSubrange(label..<label + 5, with: [1, 0, profile << 1, 0b101, fallback << 4])
        try file.write(to: url)
        #expect(await problem(with: url) == .unsupported)
    }

    @Test func thingsThatAreNotVideosAreUnreadable() async throws {
        let text = folder.url.appending(path: "letter.mp4")
        try Data("Dear grandson".utf8).write(to: text)
        #expect(await problem(with: text) == .unreadable)
        try Data().write(to: text)
        #expect(await problem(with: text) == .unreadable)
        #expect(await problem(with: folder.url) == .unreadable)
        #expect(await problem(with: folder.url.appending(path: "gone.mov")) == .missing)
    }

    @Test func pictureDelayIsNotPartOfTheClip() async throws {
        let fixture = Fixture(sound: .init(), pictureDelay: CMTime(value: 12, timescale: 30))
        #expect(try await Clip(at: fixture.write(in: folder)).duration == CMTime(value: 3, timescale: 1))
    }

    @Test func stillsAreUpright() async throws {
        let clip = try await Clip(at: Fixture(id: 11, size: CGSize(width: 360, height: 640), turns: 1, frames: 12).write(in: folder))
        let still = try await clip.thumbnail(at: CMTime(value: 9, timescale: 30))
        #expect((still.width, still.height) == (270, 480))
        #expect(Marker(reading: still) == Marker(clip: 11, frame: 9))
    }

    @Test(arguments: [UTType.jpeg, .heic, .png])
    func photosAreAcceptedAndShownForAFewSeconds(type: UTType) async throws {
        let clip = try await Clip(at: Fixture(id: 11, size: CGSize(width: 360, height: 640), turns: 1).writePhoto(as: type, in: folder))
        #expect(clip.isPhoto)
        #expect(clip.duration == CMTime(value: 5, timescale: 1))
        let still = try await clip.thumbnail()
        #expect((still.width, still.height) == (270, 480))
        #expect(Marker(reading: still) == Marker(clip: 11, frame: 9))
    }

    /// The camera's own date counts, also when the file has been copied later. Without one, the file's date has to do.
    @Test func theDayItWasTakenComesFromTheCamera() async throws {
        let day = try Date("2021-05-04T03:02:01Z", strategy: .iso8601), copied = try Date("2024-01-01T00:00:00Z", strategy: .iso8601)
        func taken(_ url: URL) async throws -> Date? {
            try FileManager.default.setAttributes([.creationDate: copied], ofItemAtPath: url.path)
            return try await Clip(at: url).taken
        }
        let plain = try Fixture().writePhoto(in: folder)
        #expect(try await taken(plain) == copied)

        func photo(_ camera: [CFString: String]) throws -> URL {
            let url = folder.url.appending(path: "\(UUID()).jpg")
            let file = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
            let source = try #require(CGImageSourceCreateWithURL(plain as CFURL, nil))
            CGImageDestinationAddImageFromSource(file, source, 0, [kCGImagePropertyExifDictionary: camera] as CFDictionary)
            #expect(CGImageDestinationFinalize(file))
            return url
        }
        // In Vietnam it was seven hours later.
        #expect(try await taken(photo([kCGImagePropertyExifDateTimeOriginal: "2021:05:04 10:02:01",
                                       kCGImagePropertyExifOffsetTimeOriginal: "+07:00"])) == day)
        let onThisMac = Calendar.current.date(from: DateComponents(year: 2021, month: 5, day: 4, hour: 10, minute: 2, second: 1))
        #expect(try await taken(photo([kCGImagePropertyExifDateTimeOriginal: "2021:05:04 10:02:01"])) == onThisMac)
        #expect(try await taken(photo([kCGImagePropertyExifDateTimeOriginal: "0000:00:00 00:00:00"])) == copied)

        let video = try edit(try await Fixture(frames: 10).write(in: folder), in: folder) { movie in
            let date = AVMutableMetadataItem()
            date.identifier = .quickTimeMetadataCreationDate
            date.dataType = kCMMetadataBaseDataType_UTF8 as String
            date.value = "2021-05-04T10:02:01+0700" as NSString
            movie.metadata = [date]
        }
        #expect(try await taken(video) == day)
    }

    @Test func brokenPhotosAreUnreadable() async throws {
        let broken = folder.url.appending(path: "broken.jpg")
        for bytes in [Data("Dear grandson".utf8), Data()] {
            try bytes.write(to: broken)
            #expect(await problem(with: broken) == .unreadable)
        }
        #expect(await problem(with: folder.url.appending(path: "gone.heic")) == .missing)
    }

    @Test func widePixelsAreShownAtTheirRealShape() async throws {
        let clip = try await Clip(at: Fixture(size: CGSize(width: 480, height: 360), frames: 5, pixelShape: (4, 3))
            .write(in: folder))
        let url = folder.url.appending(path: "result.mp4")
        try await MovieWriter.write(try await Assembly([clip]), to: url) { _ in }
        let result = try await DecodedVideo(url)
        #expect(result.markers == (0..<5).map { Marker(clip: 1, frame: $0) })
        #expect(result.markers.count == 5)
    }
}
