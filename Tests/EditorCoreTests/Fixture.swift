@preconcurrency import AVFoundation
import Foundation
import VideoToolbox
@testable import EditorCore

/// A small generated video. Every picture carries its clip number and its own number as a 4x4 grid of
/// black and white squares, so a decoded picture can be traced back to exactly where it came from.
struct Fixture: Sendable {
    struct Sound: Sendable {
        var sampleRate = 48_000.0
        var channels = 2
        var isAAC = true
        /// When a tone is heard, in seconds on the clip's clock. Everything else is silent.
        var tones: [ClosedRange<Double>] = []
        var length: Double?
        /// How long after the picture the sound begins.
        var delay = 0.0
        /// Of the left channel. The right one is half as high again, so the two cannot be mixed up.
        var pitch = 1000.0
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
    var isHDR = false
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
                compression[AVVideoProfileLevelKey] = (isHDR ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel) as String
            }
            video[AVVideoCompressionPropertiesKey] = compression
        }
        if let pixelShape {
            var compression = video[AVVideoCompressionPropertiesKey] as! [String: Any]
            compression[AVVideoPixelAspectRatioKey] = [AVVideoPixelAspectRatioHorizontalSpacingKey: pixelShape.0,
                                                       AVVideoPixelAspectRatioVerticalSpacingKey: pixelShape.1]
            video[AVVideoCompressionPropertiesKey] = compression
        }
        if isHDR {
            video[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ]
        }
        nonisolated(unsafe) let pictures = AVAssetWriterInput(mediaType: .video, outputSettings: video)
        pictures.mediaTimeScale = frameDuration.timescale
        pictures.transform = transform
        nonisolated(unsafe) let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: pictures, sourcePixelBufferAttributes: nil)
        writer.add(pictures)

        var audioInput: AVAssetWriterInput?
        if let sound {
            var settings: [String: Any] = [AVFormatIDKey: sound.isAAC ? kAudioFormatMPEG4AAC : kAudioFormatLinearPCM,
                                           AVSampleRateKey: sound.sampleRate, AVNumberOfChannelsKey: sound.channels]
            if !sound.isAAC {
                settings.merge([AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                                AVLinearPCMIsNonInterleaved: false]) { $1 }
            }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
            writer.add(input)
            audioInput = input
        }

        guard writer.startWriting() else { throw writer.error! }
        writer.startSession(atSourceTime: .zero)

        let pictureTimes = pictureEdges.dropLast().map { pictureDelay + $0 }
        let end = pictureDelay + pictureEdges.last!
        let pictureTask = Task { [id, isHDR] in
            for (index, time) in pictureTimes.enumerated() {
                while !pictures.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
                guard adaptor.append(Marker(clip: id, frame: index).draw(size: storedSize, shownBy: transform, deep: isHDR), withPresentationTime: time)
                else { throw writer.error! }
            }
            pictures.markAsFinished()
        }
        if let audioInput, let sound {
            let total = Int((sound.length ?? end.seconds) * sound.sampleRate)
            var position = Int(sound.delay * sound.sampleRate)
            while position < total {
                while !audioInput.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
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
        return url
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

extension Fixture.Sound {
    func buffer(from position: Int, count: Int) throws -> CMSampleBuffer {
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate,
                                   channels: AVAudioChannelCount(channels), interleaved: true)!
        var samples = [Int16](repeating: 0, count: count * channels)
        for index in 0..<count {
            let time = Double(position + index) / sampleRate
            guard tones.contains(where: { $0.contains(time) }) else { continue }
            for channel in 0..<channels {
                samples[index * channels + channel] = Int16(sin(time * 2 * .pi * pitch * (1 + 0.5 * Double(channel))) * 16_000)
            }
        }
        var block: CMBlockBuffer?
        let length = samples.count * 2
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: length, flags: 0,
                                           blockBufferOut: &block)
        CMBlockBufferReplaceDataBytes(with: samples, blockBuffer: block!, offsetIntoDestination: 0, dataLength: length)
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block!, formatDescription: format.formatDescription, sampleCount: count,
            presentationTimeStamp: CMTime(value: CMTimeValue(position), timescale: CMTimeScale(sampleRate)),
            packetDescriptions: nil, sampleBufferOut: &buffer)
        return buffer!
    }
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
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA, nil, &buffer)
        CVPixelBufferLockBaseAddress(buffer!, [])
        CGContext(data: CVPixelBufferGetBaseAddress(buffer!), width: image.width, height: image.height, bitsPerComponent: 8,
                  bytesPerRow: CVPixelBufferGetBytesPerRow(buffer!), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            .draw(image, in: whole)
        CVPixelBufferUnlockBaseAddress(buffer!, [])
        self.init(reading: buffer!, in: whole)
    }

    init(clip: Int, frame: Int) {
        self.clip = clip
        self.frame = frame
    }
}

/// Green channel of a 32BGRA picture.
func brightness(of buffer: CVPixelBuffer, x: Int, y: Int) -> Int {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
    return Int(base[y * CVPixelBufferGetBytesPerRow(buffer) + x * 4 + 1])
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
