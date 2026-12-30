@preconcurrency import AVFoundation
import Testing
@testable import EditorCore

/// The colours and shapes of the result, and whether the preview shows the same as the saved file.
@Suite(.serialized, .timeLimit(.minutes(5))) struct ComposerTests {
    let folder = try! TemporaryFolder()

    typealias Color = SIMD3<Int>

    /// What each stripe of `Fixture.stripes` should look like in an ordinary video. For HDR these are the colours
    /// `AVAssetExportSession`, and so QuickTime, gives the same files.
    static let ordinary = [Color(0, 0, 0), Color(64, 64, 64), Color(128, 128, 128), Color(191, 191, 191), Color(255, 255, 255),
                           Color(191, 0, 0), Color(51, 153, 51), Color(166, 128, 107)]
    static let expected: [Fixture.Light: [Color]] = [
        .ordinary: ordinary,
        .hlg: [Color(0, 0, 0), Color(54, 54, 54), Color(98, 98, 98), Color(153, 153, 153), Color(254, 254, 254),
               Color(199, 0, 2), Color(0, 123, 8), Color(146, 89, 75)],
        .pq: [Color(0, 0, 0), Color(54, 54, 54), Color(183, 183, 183), Color(254, 254, 254), Color(254, 254, 254),
              Color(253, 0, 0), Color(1, 254, 0), Color(253, 139, 106)],
    ]

    private func clip(_ light: Fixture.Light, size: CGSize = CGSize(width: 640, height: 360), turns: Int = 0, frames: Int = 12) async throws -> Clip {
        try await Clip(at: Fixture(size: size, turns: turns, frames: frames, codec: light == .ordinary ? .h264 : .hevc,
                                        light: light, showsStripes: true).write(in: folder))
    }

    private func save(_ assembly: Assembly) async throws -> URL {
        let url = folder.url.appending(path: "result.mp4")
        try await MovieWriter.write(assembly, to: url) { _ in }
        return url
    }

    /// Every picture of a file as a player without any knowledge of this app decodes it.
    private func pictures(of url: URL) async throws -> [CVPixelBuffer] {
        let asset = AVURLAsset(url: url)
        let output = AVAssetReaderTrackOutput(track: try await asset.loadTracks(withMediaType: .video)[0], outputSettings:
            [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        let reader = try AVAssetReader(asset: asset)
        reader.add(output)
        #expect(reader.startReading())
        var pictures: [CVPixelBuffer] = []
        while let sample = output.copyNextSampleBuffer() { if let picture = sample.imageBuffer { pictures.append(picture) } }
        #expect(reader.status == .completed)
        return pictures
    }

    private func color(of picture: CVPixelBuffer, x: Double, y: Double) -> Color {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        let base = CVPixelBufferGetBaseAddress(picture)!.assumingMemoryBound(to: UInt8.self)
        let pixel = base + Int(y) * CVPixelBufferGetBytesPerRow(picture) + Int(x) * 4
        return Color(Int(pixel[2]), Int(pixel[1]), Int(pixel[0]))
    }

    private func distance(_ one: Color, _ other: Color) -> Int {
        let difference = one &- other
        return max(abs(difference.x), abs(difference.y), abs(difference.z))
    }

    private func stripes(of picture: CVPixelBuffer) -> [Color] {
        let width = Double(CVPixelBufferGetWidth(picture)), height = Double(CVPixelBufferGetHeight(picture))
        return (0..<8).map { color(of: picture, x: (Double($0) + 0.5) * width / 8, y: height / 2) }
    }

    /// The pictures macOS hands over belong to macOS, which may show them again.
    @Test(arguments: ["all labels", "no labels", "one label", "labels that stay with the picture", "a colour space", "a colour space that stays with the picture"])
    func convertingLeavesTheSourcePictureAsItWas(having labels: String) throws {
        let source = Marker(clip: 1, frame: 1).draw(size: CGSize(width: 64, height: 64), deep: true)
        CVBufferRemoveAllAttachments(source)
        func set(_ key: CFString, _ value: CFTypeRef, _ mode: CVAttachmentMode = .shouldPropagate) { CVBufferSetAttachment(source, key, value, mode) }
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3)!
        switch labels {
        case "all labels": StoredColors.ordinary.label(source)
        case "one label": set(kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2)
        case "labels that stay with the picture":
            set(kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldNotPropagate)
            set(kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        case "a colour space": set(kCVImageBufferCGColorSpaceKey, colorSpace)
        case "a colour space that stays with the picture": set(kCVImageBufferCGColorSpaceKey, colorSpace, .shouldNotPropagate)
        default: break
        }
        func attachments() -> [NSDictionary] {
            [CVAttachmentMode.shouldPropagate, .shouldNotPropagate].map { CVBufferCopyAttachments(source, $0) as NSDictionary? ?? [:] }
        }
        let before = attachments()
        let hlg = StoredColors(primaries: kCVImageBufferColorPrimaries_ITU_R_2020 as String,
                               transfer: kCVImageBufferTransferFunction_ITU_R_2100_HLG as String,
                               matrix: kCVImageBufferYCbCrMatrix_ITU_R_2020 as String)
        let converted = try ColorConverter().ordinary(source, storedIn: hlg)
        #expect(converted !== source)
        #expect(attachments() == before)
    }

    @Test func iPhoneLikeFilesReallyCarryDolbyVision() async throws {
        let track = try await SourceTracks(url: try await clip(.hlg).url).video
        let atoms = try await track.load(.formatDescriptions)[0].extensions[.sampleDescriptionExtensionAtoms]
        #expect("\(atoms as Any)".contains("dvvC"))
        #expect(try await track.load(.mediaCharacteristics).contains(.containsHDRVideo))
    }

    /// Every single picture counts: macOS by itself leaves the first one after each change of clip unconverted.
    @Test func everyPictureHasOrdinaryColoursWhateverTheClipsAre() async throws {
        let order: [Fixture.Light] = [.hlg, .ordinary, .hlg, .pq, .ordinary, .pq, .hlg]
        var clips: [Fixture.Light: Clip] = [:]
        for light in Set(order) { clips[light] = try await clip(light) }
        let url = try await save(try await Assembly(order.map { clips[$0]! }))
        let pictures = try await pictures(of: url)
        #expect(pictures.count == order.count * 12)
        for (index, picture) in pictures.enumerated() {
            let light = order[index / 12], found = stripes(of: picture)
            #expect(zip(found, Self.expected[light]!).allSatisfy { distance($0, $1) <= 5 }, "\(light) at \(index): \(found)")
        }

        let format = try await AVURLAsset(url: url).loadTracks(withMediaType: .video)[0].load(.formatDescriptions)[0]
        #expect(format.mediaSubType == .h264)
        #expect(format.extensions[.transferFunction] == .transferFunction(.itu_R_709_2))
        #expect(format.extensions[.colorPrimaries] == .colorPrimaries(.itu_R_709_2))
        #expect(format.extensions[.yCbCrMatrix] == .yCbCrMatrix(.itu_R_709_2))
    }

    /// Shown by any app that respects colour labels, the photo in the video looks like the photo itself.
    @Test func photosKeepTheirColours() async throws {
        let photo = try await Clip(at: Fixture(size: CGSize(width: 2400, height: 1350), showsStripes: true).writePhoto(as: .png, in: folder))
        let asset = AVURLAsset(url: try await save(try await Assembly([photo])))
        let generator = AVAssetImageGenerator(asset: asset)
        let found = stripes(of: try await generator.image(at: CMTime(value: 1, timescale: 1)).image.pixels(in: CGColorSpace(name: CGColorSpace.sRGB)!))
        #expect(zip(found, Self.ordinary).allSatisfy { distance($0, $1) <= 4 }, "\(found)")
    }

    /// The stills come from another part of macOS that converts HDR a shade darker. Unconverted ones would be 30 off.
    @Test(arguments: [Fixture.Light.ordinary, .hlg, .pq], [0, 7])
    func stillsHaveAboutTheSameColoursAsTheVideo(light: Fixture.Light, frame: Int64) async throws {
        let still = try await clip(light).thumbnail(at: CMTime(value: frame, timescale: 30))
        let found = stripes(of: still.pixels)
        #expect(zip(found, Self.expected[light]!).allSatisfy { distance($0, $1) <= 16 }, "\(found)")
    }

    @MainActor @Test func previewShowsWhatIsSaved() async throws {
        let assembly = try await Assembly([clip(.hlg, size: CGSize(width: 360, height: 640), turns: 1), clip(.ordinary),
                                           clip(.pq), clip(.ordinary, size: CGSize(width: 360, height: 640), turns: 3),
                                           Clip(at: Fixture(size: CGSize(width: 1200, height: 900), showsStripes: true).writePhoto(in: folder)),
                                           Clip(at: Fixture(size: CGSize(width: 1600, height: 900), turns: 2, showsStripes: true).writePhoto(in: folder))])
        try await compare(assembly, count: 348, at: [0, 11, 12, 13, 24, 30, 36, 47, 48, 120, 197, 198, 340, 3])
    }

    /// Words, backdrops, fades and photos that move. The pictures are those before, in and after each fade.
    @MainActor @Test(arguments: [Look.Backdrop.soft, .cream]) func previewShowsWhatIsSavedWithTheWholeLook(backdrop: Look.Backdrop) async throws {
        var plan = EditPlan(clips: [try await clip(.hlg, size: CGSize(width: 360, height: 640), turns: 1), try await clip(.ordinary)])
        plan.clips.append(try await Clip(at: Fixture(size: CGSize(width: 900, height: 1200), showsStripes: true).writePhoto(in: folder)))
        for index in 0..<2 { plan.clips[index].duration = CMTime(value: 12, timescale: 30) } // too short to fade, so they just appear
        plan.clips.insert(try await Clip(at: Fixture(size: CGSize(width: 360, height: 640), turns: 3, frames: 60, codec: .hevc, light: .hlg, showsStripes: true).write(in: folder)), at: 2)
        plan.look.backdrop = backdrop
        (plan.look.title, plan.look.note) = ("Mừng thọ bà", "Hẹn gặp lại")
        // 105 of title, 12 and 12, then 60 and 150 that share 15, and 105 of note that share 15 more.
        try await compare(Assembly(plan), count: 414, at: [0, 7, 14, 15, 104, 105, 116, 117, 128, 129, 173, 174, 175, 181, 187, 188, 189, 250, 308, 309, 316, 323, 324, 383, 384, 400, 412, 413, 180])
    }

    /// While two videos turn into each other, each is converted by itself: one HDR into another, and that into ordinary colours.
    @MainActor @Test func previewShowsWhatIsSavedWhereVideosOfAllKindsMeet() async throws {
        let plan = EditPlan(clips: [try await clip(.hlg, frames: 45), try await clip(.pq, frames: 45), try await clip(.ordinary, frames: 45)])
        let assembly = try await Assembly(plan)
        #expect(assembly.scenes.map(\.shots.count) == [1, 2, 1, 2, 1])
        try await compare(assembly, count: 105, at: [0, 15, 29, 30, 31, 37, 44, 45, 46, 59, 60, 61, 67, 74, 75, 76, 104])
        // Alone, each has its own colours, so nothing of the fade is left in them.
        let saved = try await pictures(of: folder.url.appending(path: "result.mp4"))
        for (index, light) in [(29, Fixture.Light.hlg), (45, .pq), (59, .pq), (75, .ordinary)] {
            #expect(zip(stripes(of: saved[index]), Self.expected[light]!).allSatisfy { distance($0, $1) <= 5 }, "\(light) at \(index)")
        }
    }

    @MainActor private func compare(_ assembly: Assembly, count: Int, at indices: [Int]) async throws {
        let saved = try await pictures(of: save(assembly))
        #expect(saved.count == count)

        let item = AVPlayerItem(asset: assembly.composition)
        item.videoComposition = assembly.videoComposition
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        item.add(output)
        let player = AVPlayer(playerItem: item)
        let deadline = ContinuousClock.now + .seconds(20)
        while item.status == .unknown, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        for index in indices {
            let time = CMTime(value: CMTimeValue(index), timescale: 30)
            _ = await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
            while !output.hasNewPixelBuffer(forItemTime: time), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            let shown = try #require(output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil), "at \(index)")
            #expect(CVPixelBufferGetWidth(shown) == Int(assembly.pictureSize.width) && CVPixelBufferGetHeight(shown) == Int(assembly.pictureSize.height))
            // Off the lines between stripes, where compression alone makes a difference.
            for x in stride(from: 40.0, to: assembly.pictureSize.width, by: 80) {
                for y in [20.0, 300, 540, 1060, assembly.pictureSize.height - 20] {
                    let (one, other) = (color(of: shown, x: x, y: y), color(of: saved[index], x: x, y: y))
                    #expect(distance(one, other) <= 6, "at \(index), \(x), \(y): \(one) and \(other)")
                }
            }
        }
    }
}
