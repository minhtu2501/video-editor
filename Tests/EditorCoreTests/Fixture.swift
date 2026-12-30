@preconcurrency import AVFoundation
import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import VideoToolbox
@testable import EditorCore

/// A small generated video. Every picture carries its clip number and its own number as a 4x4 grid of
/// black and white squares, so a decoded picture can be traced back to exactly where it came from.
struct Fixture: Sendable {
    enum Light { case ordinary, hlg, pq }

    /// Red, green and blue of each stripe, as stored in the file.
    static let stripes: [(Double, Double, Double)] = [(0, 0, 0), (0.25, 0.25, 0.25), (0.5, 0.5, 0.5), (0.75, 0.75, 0.75),
                                                      (1, 1, 1), (0.75, 0, 0), (0.2, 0.6, 0.2), (0.65, 0.5, 0.42)]

    struct Sound: Sendable {
        var sampleRate = 48_000.0
        var channels = 2
        var isAAC = true
        /// The kind of AAC that stores half as many samples a second and makes up the other half.
        var isHalfAAC = false
        /// Without AAC: stores numbers that may be higher than 1.
        var isFloat = false
        /// When a tone is heard, in seconds on the clip's clock. Everything else is silent.
        var tones: [ClosedRange<Double>] = []
        var length: Double?
        /// How long after the picture the sound begins.
        var delay = 0.0
        /// Of the left channel. The right one is half as high again, so the two cannot be mixed up.
        var pitch = 1000.0
        /// How high the tone is, where 1 is the most a file can hold.
        var height = 16_000.0 / 32_768
        /// Stores every fiftieth of a second by itself, far from the next one. Many files from the web have it that way,
        /// between large pictures, while phones store half a second or more together.
        var isScattered = false
    }

    var id = 1
    /// As it should be seen, whichever way round the file stores it.
    var size = CGSize(width: 640, height: 360)
    /// Quarter turns a player has to make to show the stored picture upright, as when the phone was held differently.
    var turns = 0
    var mirrored = false
    var frameDuration = CMTime(value: 1, timescale: 30)
    var frames = 90
    var codec = AVVideoCodecType.h264
    var fileType = AVFileType.mov
    var sound: Sound?
    /// How long after the sound the first picture appears.
    var pictureDelay = CMTime.zero
    /// How finely the file states its own length. Zero leaves it to the system.
    var lengthScale: CMTimeScale = 0
    var light = Light.ordinary
    /// Shows eight upright stripes of known colours instead of the squares.
    var showsStripes = false
    /// Width to height of a single pixel, as in some older camcorder files.
    var pixelShape: (Int, Int)?
    /// Extra time each picture stays on screen, to break the steady rhythm.
    var stretch: @Sendable (Int) -> CMTime = { _ in .zero }

    /// A phone's idea of 30 pictures per second in poor light: anything from 1/60 to 1/10 of a second, never on a round time.
    static let phoneRhythm: @Sendable (Int) -> CMTime = { CMTime(value: [7, 0, 11, 29, 3, 50, 13][$0 % 7], timescale: 600) }

    /// When each picture appears, counted from the first one. The last entry is when the last picture ends.
    var pictureEdges: [CMTime] {
        (0..<frames).reduce(into: [.zero]) { $0.append($0.last! + frameDuration + stretch($1)) }
    }

    func write(in folder: TemporaryFolder) async throws -> URL {
        let url = folder.url.appending(path: "\(UUID()).\(fileType == .mp4 ? "mp4" : "mov")")
        nonisolated(unsafe) let writer = try AVAssetWriter(url: url, fileType: fileType)
        writer.movieTimeScale = lengthScale
        let (storedSize, transform) = stored
        var video: [String: Any] = [AVVideoCodecKey: codec, AVVideoWidthKey: storedSize.width, AVVideoHeightKey: storedSize.height]
        // One key picture at the very start, so almost every cut lands away from a key picture.
        if codec == .h264 || codec == .hevc {
            var compression: [String: Any] = [AVVideoMaxKeyFrameIntervalKey: 10_000]
            if codec == .hevc {
                // Left to itself, the encoder sometimes makes 10-bit files out of 8-bit pictures.
                compression[AVVideoProfileLevelKey] = (light != .ordinary ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel) as String
            }
            video[AVVideoCompressionPropertiesKey] = compression
        }
        if let pixelShape {
            var compression = video[AVVideoCompressionPropertiesKey] as! [String: Any]
            compression[AVVideoPixelAspectRatioKey] = [AVVideoPixelAspectRatioHorizontalSpacingKey: pixelShape.0,
                                                       AVVideoPixelAspectRatioVerticalSpacingKey: pixelShape.1]
            video[AVVideoCompressionPropertiesKey] = compression
        }
        let isHDR = light != .ordinary
        video[AVVideoColorPropertiesKey] = isHDR ? [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
            AVVideoTransferFunctionKey: light == .hlg ? AVVideoTransferFunction_ITU_R_2100_HLG : AVVideoTransferFunction_SMPTE_ST_2084_PQ,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
        ] : [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ]
        nonisolated(unsafe) let pictures = AVAssetWriterInput(mediaType: .video, outputSettings: video)
        pictures.mediaTimeScale = frameDuration.timescale
        pictures.transform = transform
        nonisolated(unsafe) let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: pictures, sourcePixelBufferAttributes: nil)
        writer.add(pictures)

        var audioInput: AVAssetWriterInput?
        if let sound {
            var settings: [String: Any] = [AVFormatIDKey: sound.isHalfAAC ? kAudioFormatMPEG4AAC_HE : sound.isAAC ? kAudioFormatMPEG4AAC : kAudioFormatLinearPCM,
                                           AVSampleRateKey: sound.sampleRate, AVNumberOfChannelsKey: sound.channels]
            if !sound.isAAC {
                settings.merge([AVLinearPCMBitDepthKey: sound.isFloat ? 32 : 16, AVLinearPCMIsFloatKey: sound.isFloat, AVLinearPCMIsBigEndianKey: false,
                                AVLinearPCMIsNonInterleaved: false, AVChannelLayoutKey: sound.layoutData]) { $1 }
            }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
            if sound.isScattered { input.preferredMediaChunkDuration = CMTime(value: 1, timescale: 100) }
            writer.add(input)
            audioInput = input
        }

        guard writer.startWriting() else { throw writer.error! }
        writer.startSession(atSourceTime: .zero)

        let pictureTimes = pictureEdges.dropLast().map { pictureDelay + $0 }
        let end = pictureDelay + pictureEdges.last!
        let pictureTask = Task { [id, showsStripes, light] in
            for (index, time) in pictureTimes.enumerated() {
                try await waitUntil(pause: .milliseconds(1)) { pictures.isReadyForMoreMediaData }
                let picture = showsStripes ? Self.drawStripes(size: storedSize, shownBy: transform)
                    : Marker(clip: id, frame: index).draw(size: storedSize, shownBy: transform, deep: isHDR)
                // The picture says what the file says, so that nothing is converted on the way in.
                let colors = light == .ordinary
                    ? (kCVImageBufferColorPrimaries_ITU_R_709_2, kCVImageBufferTransferFunction_ITU_R_709_2, kCVImageBufferYCbCrMatrix_ITU_R_709_2)
                    : (kCVImageBufferColorPrimaries_ITU_R_2020,
                       light == .hlg ? kCVImageBufferTransferFunction_ITU_R_2100_HLG : kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ,
                       kCVImageBufferYCbCrMatrix_ITU_R_2020)
                CVBufferSetAttachment(picture, kCVImageBufferColorPrimariesKey, colors.0, .shouldPropagate)
                CVBufferSetAttachment(picture, kCVImageBufferTransferFunctionKey, colors.1, .shouldPropagate)
                CVBufferSetAttachment(picture, kCVImageBufferYCbCrMatrixKey, colors.2, .shouldPropagate)
                guard adaptor.append(picture, withPresentationTime: time)
                else { throw writer.error! }
            }
            pictures.markAsFinished()
        }
        if let audioInput, let sound {
            let total = Int((sound.length ?? end.seconds) * sound.sampleRate)
            var position = Int(sound.delay * sound.sampleRate)
            while position < total {
                try await waitUntil(pause: .milliseconds(1)) { audioInput.isReadyForMoreMediaData }
                let count = min(4096, total - position)
                audioInput.append(try sound.buffer(from: position, count: count))
                position += count
            }
            audioInput.markAsFinished()
        }
        try await pictureTask.value
        writer.endSession(atSourceTime: end)
        await writer.finishWriting()
        if let error = writer.error { throw error }
        if sound?.isScattered == true { try scatterSound(in: url) }
        return url
    }

    /// Writes one picture as a photo. Like a phone, it stores the picture as `turns` and `mirrored` say and notes how to show it.
    func writePhoto(as type: UTType = .jpeg, frame: Int = 9, in folder: TemporaryFolder) throws -> URL {
        let (storedSize, transform) = stored
        let picture = showsStripes ? Self.drawStripes(size: storedSize, shownBy: transform)
            : Marker(clip: id, frame: frame).draw(size: storedSize, shownBy: transform)
        let whole = CGRect(origin: .zero, size: storedSize), space = CGColorSpace(name: CGColorSpace.sRGB)!
        let photo = CIContext().createCGImage(CIImage(cvPixelBuffer: picture, options: [.colorSpace: space]).settingAlphaOne(in: whole),
                                              from: whole, format: .RGBA8, colorSpace: space)!
        let orientation = (mirrored ? [2, 7, 4, 5] : [1, 6, 3, 8])[turns]
        let url = folder.url.appending(path: "\(UUID()).\(type.preferredFilenameExtension!)")
        let file = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(file, photo, [kCGImagePropertyOrientation: orientation,
                                                 kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        guard CGImageDestinationFinalize(file) else { throw CocoaError(.fileWriteUnknown) }
        return url
    }

    private static func drawStripes(size: CGSize, shownBy transform: CGAffineTransform) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let width = Int(size.width), height = Int(size.height)
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_64RGBAHalf,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        CVPixelBufferLockBaseAddress(buffer!, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer!, []) }
        let base = CVPixelBufferGetBaseAddress(buffer!)!, stride = CVPixelBufferGetBytesPerRow(buffer!)
        let shown = CGRect(origin: .zero, size: size).applying(transform)
        for y in 0..<height {
            let line = (base + y * stride).assumingMemoryBound(to: SIMD4<Float16>.self)
            for x in 0..<width {
                let seen = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5).applying(transform)
                let (red, green, blue) = stripes[Int((seen.x - shown.minX) * 8 / shown.width)]
                line[x] = SIMD4(Float16(red), Float16(green), Float16(blue), 1)
            }
        }
        return buffer!
    }

    /// The picture's size inside the file, and the transform that shows it as intended.
    private var stored: (size: CGSize, transform: CGAffineTransform) {
        let (cosine, sine) = [(1.0, 0.0), (0, 1), (-1, 0), (0, -1)][turns]
        let mirror = CGAffineTransform(scaleX: mirrored ? -1 : 1, y: 1)
        let transform = mirror.concatenating(CGAffineTransform(a: cosine, b: sine, c: -sine, d: cosine, tx: 0, ty: 0))
        let stored = turns % 2 == 0 ? size : CGSize(width: size.height, height: size.width)
        let shown = CGRect(origin: .zero, size: stored).applying(transform)
        return (stored, transform.concatenating(CGAffineTransform(translationX: -shown.minX, y: -shown.minY)))
    }

    /// Writes the video and describes it as a clip, without going through the app's own inspection.
    func clip(in folder: TemporaryFolder) async throws -> Clip {
        Clip(media: .video(try await write(in: folder)),
             duration: pictureEdges.last!, pictureStarts: pictureEdges.dropLast())
    }
}

extension Clip {
    /// A clip whose pictures all last equally long.
    init(media: Media, duration: CMTime, frameDuration: CMTime) {
        let count = Int((duration.seconds / frameDuration.seconds).rounded(.up))
        self.init(media: media, duration: duration,
                  pictureStarts: (0..<count).map { CMTimeMultiply(frameDuration, multiplier: Int32($0)) })
    }
}

/// Most tests are about the clips themselves, with nothing added to them.
extension EditPlan: ExpressibleByArrayLiteral {
    public init(arrayLiteral clips: Clip...) { self.init(clips: clips, look: .plain) }
}

extension Fixture.Sound {
    /// Four channels go around the listener, as in the spatial sound of iPhones.
    private var layout: AVAudioChannelLayout {
        AVAudioChannelLayout(layoutTag: [1: kAudioChannelLayoutTag_Mono, 4: kAudioChannelLayoutTag_Quadraphonic][channels] ?? kAudioChannelLayoutTag_Stereo)!
    }
    var layoutData: Data {
        withExtendedLifetime(layout) { Data(bytes: $0.layout, count: MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelDescriptions)!) }
    }

    func buffer(from position: Int, count: Int) throws -> CMSampleBuffer {
        let format = AVAudioFormat(commonFormat: isFloat ? .pcmFormatFloat32 : .pcmFormatInt16, sampleRate: sampleRate, interleaved: true, channelLayout: layout)
        var samples = [Double](repeating: 0, count: count * channels)
        for index in 0..<count {
            let time = Double(position + index) / sampleRate
            guard tones.contains(where: { $0.contains(time) }) else { continue }
            for channel in 0..<channels {
                samples[index * channels + channel] = sin(time * 2 * .pi * pitch * (1 + 0.5 * Double(channel))) * height
            }
        }
        var block: CMBlockBuffer?
        let data = isFloat ? samples.map(Float.init).withUnsafeBytes { Data($0) } : samples.map { Int16($0 * 32_767) }.withUnsafeBytes { Data($0) }
        let length = data.count
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: length, flags: 0,
                                           blockBufferOut: &block)
        _ = data.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: length) }
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block!, formatDescription: format.formatDescription, sampleCount: count,
            presentationTimeStamp: CMTime(value: CMTimeValue(position), timescale: CMTimeScale(sampleRate)),
            packetDescriptions: nil, sampleBufferOut: &buffer)
        return buffer!
    }
}

/// macOS has written a test video differently from what the tests know how to change.
struct UnknownLayout: Error, CustomStringConvertible { let description: String }

/// Moves the pieces of sound in a file apart: copies of them go to its end, with nothing but room between them.
private func scatterSound(in url: URL) throws {
    var file = try Data(contentsOf: url)
    func place(of name: String, after start: Int) throws -> Int {
        guard let found = file.range(of: Data(name.utf8), in: start..<file.count) else { throw UnknownLayout(description: "no “\(name)” in the test video") }
        return found.upperBound
    }
    func number(at place: Int) throws -> Int {
        guard place + 4 <= file.count else { throw UnknownLayout(description: "a table of the test video ends too early") }
        return file[place..<place + 4].reduce(0) { $0 << 8 | Int($1) }
    }
    func bytes(_ number: Int) -> Data { withUnsafeBytes(of: UInt32(number).bigEndian) { Data($0) } }
    // The tables of the sound: how large each packet is, and where each piece begins, which here is a single packet.
    guard let header = file.range(of: Data("moov".utf8), options: .backwards) else { throw UnknownLayout(description: "no “moov” in the test video") }
    let sound = try place(of: "soun", after: header.upperBound)
    let sizes = try place(of: "stsz", after: sound) + 12, places = try place(of: "stco", after: sound) + 8
    let count = try number(at: places - 4), packets = try number(at: sizes - 4)
    guard count > 1, count == packets, try number(at: sizes - 8) == 0 else {
        throw UnknownLayout(description: "\(count) pieces of sound with \(packets) packets in the test video, not one packet of its own size in each")
    }
    let end = file.count
    var copies = Data()
    for index in 0..<count {
        let start = try number(at: places + index * 4), size = try number(at: sizes + index * 4)
        guard start + size <= end else { throw UnknownLayout(description: "sound beyond the end of the test video") }
        copies += file[start..<start + size]
        file.replaceSubrange(places + index * 4..<places + index * 4 + 4, with: bytes(end + 8 + copies.count - size))
        copies += Data(count: 13_000)
    }
    try (file + bytes(copies.count + 8) + Data("mdat".utf8) + copies).write(to: url)
}

/// Changes when things are shown without touching the pictures and sounds themselves, as trimming on a phone does.
func edit(_ url: URL, in folder: TemporaryFolder, _ change: (AVMutableMovie) -> Void) throws -> URL {
    let movie = try AVMutableMovie(url: url, options: nil, error: ())
    change(movie)
    let result = folder.url.appending(path: "\(UUID()).mov")
    try movie.writeHeader(to: result, fileType: .mov, options: .truncateDestinationToMovieHeaderOnly)
    return result
}

/// Puts the pictures and sounds of several videos next to each other in one file.
func combine(_ parts: [(url: URL, isEnabled: Bool)], in folder: TemporaryFolder) async throws -> URL {
    let movie = AVMutableMovie()
    let url = folder.url.appending(path: "\(UUID()).mov")
    movie.defaultMediaDataStorage = AVMediaDataStorage(url: url)
    for part in parts {
        let asset = AVURLAsset(url: part.url)
        let range = CMTimeRange(start: .zero, duration: try await asset.load(.duration))
        for track in try await asset.load(.tracks) {
            let copy = movie.addMutableTrack(withMediaType: track.mediaType, copySettingsFrom: track)!
            try copy.insertTimeRange(range, of: track, at: .zero, copySampleData: true)
            copy.isEnabled = part.isEnabled
        }
    }
    try movie.writeHeader(to: url, fileType: .mov, options: .addMovieHeaderToDestination)
    return url
}

/// Which picture of which clip this is.
struct Marker: Equatable, CustomStringConvertible {
    var clip: Int
    var frame: Int
    var description: String { "\(clip):\(frame)" }

    private var bits: Int { clip << 12 | frame }

    /// `transform` is what a player will do to the picture; the squares are placed so that they look right afterwards.
    func draw(size: CGSize, shownBy transform: CGAffineTransform = .identity, deep: Bool = false) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let width = Int(size.width), height = Int(size.height)
        CVPixelBufferCreate(nil, width, height, deep ? kCVPixelFormatType_64ARGB : kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        CVPixelBufferLockBaseAddress(buffer!, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer!, []) }
        let base = CVPixelBufferGetBaseAddress(buffer!)!, stride = CVPixelBufferGetBytesPerRow(buffer!)
        let pixel = deep ? 8 : 4
        let shown = CGRect(origin: .zero, size: size).applying(transform)
        for row in 0..<4 {
            let top = row * height / 4, bottom = (row + 1) * height / 4
            let line = base + top * stride
            for column in 0..<4 {
                let seen = CGPoint(x: (CGFloat(column) + 0.5) * size.width / 4, y: (CGFloat(row) + 0.5) * size.height / 4)
                    .applying(transform)
                let square = Int((seen.y - shown.minY) * 4 / shown.height) * 4 + Int((seen.x - shown.minX) * 4 / shown.width)
                let on = bits >> square & 1 == 1
                let left = column * width / 4, right = (column + 1) * width / 4
                memset(line + left * pixel, on ? 235 : 20, (right - left) * pixel)
            }
            for y in (top + 1)..<bottom { memcpy(base + y * stride, line, width * pixel) }
        }
        return buffer!
    }

    /// Reads the marker back from a finished picture, given where the clip's picture sits inside it.
    init(reading buffer: CVPixelBuffer, in rect: CGRect) {
        var bits = 0
        for row in 0..<4 {
            for column in 0..<4 {
                let x = rect.minX + (CGFloat(column) + 0.5) * rect.width / 4
                let y = rect.minY + (CGFloat(row) + 0.5) * rect.height / 4
                if brightness(of: buffer, x: Int(x), y: Int(y)) > 128 { bits |= 1 << (row * 4 + column) }
            }
        }
        self.init(clip: bits >> 12, frame: bits & 0xFFF)
    }

    init(reading image: CGImage) {
        self.init(reading: image.pixels, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    init(clip: Int, frame: Int) {
        self.clip = clip
        self.frame = frame
    }
}

extension CGImage {
    private static let videoColors = CVImageBufferCreateColorSpaceFromAttachments([
        kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
        kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
        kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
    ] as CFDictionary)!.takeRetainedValue()

    /// The picture as 32BGRA, in the colours of ordinary video unless told otherwise.
    var pixels: CVPixelBuffer { pixels(in: Self.videoColors) }

    func pixels(in space: CGColorSpace) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
        CVPixelBufferLockBaseAddress(buffer!, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer!, []) }
        CGContext(data: CVPixelBufferGetBaseAddress(buffer!), width: width, height: height, bitsPerComponent: 8,
                  bytesPerRow: CVPixelBufferGetBytesPerRow(buffer!), space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            .draw(self, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer!
    }
}

/// Green channel of a 32BGRA picture.
func brightness(of buffer: CVPixelBuffer, x: Int, y: Int) -> Int {
    guard (0..<CVPixelBufferGetWidth(buffer)).contains(x), (0..<CVPixelBufferGetHeight(buffer)).contains(y) else { return 0 }
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
    return Int(base[y * CVPixelBufferGetBytesPerRow(buffer) + x * 4 + 1])
}

/// Something that a test waits for did not happen.
struct NothingHappened: Error {}

/// No wait may go on for ever, because then none of the tests ever ends. Whoever wants to see something that is soon over looks
/// again at once, without a `pause`.
func waitUntil(within limit: Duration = .seconds(60), pause: Duration? = .milliseconds(5), isolation: isolated (any Actor)? = #isolation,
               sourceLocation: SourceLocation = #_sourceLocation, _ isTrue: () throws -> Bool) async throws {
    let deadline = ContinuousClock.now + limit
    while try !isTrue() {
        guard .now < deadline else {
            Issue.record("waited in vain", sourceLocation: sourceLocation)
            throw NothingHappened()
        }
        if let pause { try await Task.sleep(for: pause) } else { await Task.yield() }
    }
}

extension Process {
    /// Ends it if it does not end by itself.
    func waitUntilOver(within seconds: Double = 120) {
        let end = DispatchWorkItem { [self] in terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: end)
        waitUntilExit()
        end.cancel()
    }
}

/// A folder that disappears with the test that made it.
final class TemporaryFolder: Sendable {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "EditorCoreTests-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    var fileNames: [String] {
        get throws { try FileManager.default.contentsOfDirectory(atPath: url.path).sorted() }
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}
