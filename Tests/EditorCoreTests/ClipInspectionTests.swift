@preconcurrency import AVFoundation
import Testing
@testable import EditorCore

@Suite(.serialized) struct ClipInspectionTests {
    let folder = try! TemporaryFolder()

    private func problem(with url: URL) async -> ClipProblem? {
        do { _ = try await Clip(videoAt: url) } catch { return error }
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
        ("tall", Fixture(size: CGSize(width: 360, height: 640))),
        ("tall, stored sideways", Fixture(size: CGSize(width: 360, height: 640), turns: 1)),
    ]

    @Test(arguments: usable.indices)
    func ordinaryVideosAreAccepted(index: Int) async throws {
        let (name, fixture) = Self.usable[index]
        let clip = try await Clip(videoAt: fixture.write(in: folder))
        #expect(clip.frameDuration == fixture.frameDuration, "\(name)")
        // Files round their total length to 1/600 of a second.
        #expect(abs(clip.duration.seconds - fixture.frameDuration.seconds * 90) <= 1.0 / 600, "\(name)")
        #expect(clip.isKeptInFull)
    }

    @Test func aRhythmRoundedToTheFilesClockStillCountsAsSteady() async throws {
        // 29.97 pictures per second on a clock of 600 ticks: most last 20 ticks, one in fifty lasts 21.
        let fixture = Fixture(frameDuration: CMTime(value: 20, timescale: 600),
                              stretch: { $0 % 50 == 49 ? CMTime(value: 1, timescale: 600) : .zero })
        let clip = try await Clip(videoAt: fixture.write(in: folder))
        #expect(abs(clip.frameDuration.seconds - 1801.0 / 90 / 600) < 0.0001)
    }

    static let unusable: [(String, ClipProblem, Fixture)] = [
        ("hdr", .unsupported, Fixture(codec: .hevc, isHDR: true)),
        ("uneven", .unsupported, Fixture(stretch: { $0 % 7 == 3 ? CMTime(value: 1, timescale: 30) : .zero })),
        ("prores", .unsupported, Fixture(frames: 10, codec: .proRes422)),
    ]

    @Test(arguments: unusable.indices)
    func otherVideosAreTurnedDownForTheRightReason(index: Int) async throws {
        let (name, expected, fixture) = Self.unusable[index]
        #expect(await problem(with: try fixture.write(in: folder)) == expected, "\(name)")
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
        #expect(try await Clip(videoAt: fixture.write(in: folder)).duration == CMTime(value: 3, timescale: 1))
    }

    @Test func stillsAreUpright() async throws {
        let clip = try await Clip(videoAt: Fixture(id: 11, size: CGSize(width: 360, height: 640), turns: 1, frames: 12).write(in: folder))
        let still = try await clip.thumbnail(at: CMTime(value: 9, timescale: 30))
        #expect((still.width, still.height) == (270, 480))
        #expect(Marker(reading: still) == Marker(clip: 11, frame: 9))
    }

    @Test func widePixelsAreShownAtTheirRealShape() async throws {
        let clip = try await Clip(videoAt: Fixture(size: CGSize(width: 480, height: 360), frames: 5, pixelShape: (4, 3))
            .write(in: folder))
        let url = folder.url.appending(path: "result.mp4")
        try await MovieWriter.write(try await Assembly([clip]), to: url) { _ in }
        let result = try await DecodedVideo(url)
        #expect(result.markers == (0..<5).map { Marker(clip: 1, frame: $0) })
        #expect(result.markers.count == 5)
    }
}
