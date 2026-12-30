@preconcurrency import AVFoundation
import Testing
@testable import EditorCore

/// A finished video, fully decoded: what a player would really show and play.
struct DecodedVideo {
    var markers: [Marker] = []
    var pictureTimes: [CMTime] = []
    /// For every picture, whether its four corners sit exactly where they belong: white just inside, black just outside.
    /// Only means something for markers whose corner squares are all white.
    var cornersFit: [Bool] = []
    var left: [Float] = []
    var right: [Float] = []
    var duration = CMTime.zero

    var size = CGSize.zero

    /// `areas` tells where the picture of each clip number belongs in the result, if not everywhere.
    init(_ url: URL, areas: [Int: CGRect] = [:]) async throws {
        let asset = AVURLAsset(url: url)
        duration = try await asset.load(.duration)
        let video = try await asset.loadTracks(withMediaType: .video)[0]
        size = try await video.load(.naturalSize)
        let wholePicture = CGRect(origin: .zero, size: size)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: video, outputSettings:
            [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        reader.startReading()
        while let sample = output.copyNextSampleBuffer() {
            guard let picture = CMSampleBufferGetImageBuffer(sample) else { continue }
            // Try each known area and accept the marker that names the clip belonging there.
            let known = areas.lazy.map { (id: $0, area: $1, marker: Marker(reading: picture, in: $1)) }.first { $0.id == $0.marker.clip }
            let area = known?.area ?? wholePicture
            markers.append(known?.marker ?? Marker(reading: picture, in: area))
            cornersFit.append([area.minX, area.maxX - 1].allSatisfy { x in
                [area.minY, area.maxY - 1].allSatisfy { y in
                    let inX = x == area.minX ? 6.0 : -6, inY = y == area.minY ? 6.0 : -6
                    func light(_ x: CGFloat, _ y: CGFloat) -> Int? {
                        wholePicture.contains(CGPoint(x: x, y: y)) ? brightness(of: picture, x: Int(x), y: Int(y)) : nil
                    }
                    return light(x + inX, y + inY)! > 200 && (light(x - inX, y + inY) ?? 0) < 30 && (light(x + inX, y - inY) ?? 0) < 30
                }
            })
            pictureTimes.append(sample.presentationTimeStamp)
        }
        if let error = reader.error { throw error }

        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return }
        let audioReader = try AVAssetReader(asset: asset)
        let audio = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false])
        audioReader.add(audio)
        audioReader.startReading()
        while let sample = audio.copyNextSampleBuffer() {
            let start = Int((sample.presentationTimeStamp.seconds * 48_000).rounded())
            #expect(start == left.count, "the sound has a hole or an overlap")
            let bytes = try sample.dataBuffer!.dataBytes()
            bytes.withUnsafeBytes { raw in
                let values = raw.bindMemory(to: Float.self)
                for index in stride(from: 0, to: values.count, by: 2) {
                    left.append(values[index]); right.append(values[index + 1])
                }
            }
        }
        if let error = audioReader.error { throw error }
    }

    /// Start and end, in seconds, of every stretch where the tone is heard.
    func tones(in channel: [Float]? = nil) -> [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        var start: Int?, lastLoud = 0
        for (index, value) in (channel ?? left).enumerated() {
            if abs(value) > 0.2 {
                if start == nil { start = index }
                lastLoud = index
            } else if let first = start, index - lastLoud > 480 {
                result.append(Double(first) / 48_000...Double(lastLoud + 1) / 48_000)
                start = nil
            }
        }
        if let first = start { result.append(Double(first) / 48_000...Double(lastLoud + 1) / 48_000) }
        return result
    }

    /// How high the sound is around a moment, in Hz, counted from how often the wave crosses zero in 20 ms.
    func pitch(at time: Double, in channel: [Float]? = nil) -> Double {
        let middle = Int(time * 48_000), samples = (channel ?? left).dropFirst(max(middle - 480, 0)).prefix(960)
        let crossings = zip(samples, samples.dropFirst()).count { ($0 < 0) != ($1 < 0) }
        return Double(crossings) / 2 / (Double(samples.count) / 48_000)
    }
}

/// The left side of an assembly's sound, as preview and saving get it. Empty without any. Read as slowly as while saving, which
/// waits for the encoder: what macOS hands over depends on that.
func mixedSound(of assembly: Assembly) async throws -> [Float] { try mixedSound(of: assembly.composition, with: assembly.audioMix) }

func mixedSound(of composition: AVComposition, with mix: AVAudioMix?) throws -> [Float] {
    let tracks = composition.tracks(withMediaType: .audio)
    guard !tracks.isEmpty else { return [] }
    let reader = try AVAssetReader(asset: composition)
    let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false])
    output.audioMix = mix
    reader.add(output)
    #expect(reader.startReading())
    var samples: [Float] = []
    while let sample = output.copyNextSampleBuffer() {
        #expect(Int((sample.presentationTimeStamp.seconds * 48_000).rounded()) == samples.count, "the sound has a hole or an overlap")
        try sample.dataBuffer!.dataBytes().withUnsafeBytes { bytes in
            let values = bytes.bindMemory(to: Float.self)
            samples += stride(from: 0, to: values.count, by: 2).map { values[$0] }
        }
        usleep(2000)
    }
    if let error = reader.error { throw error }
    return samples
}

/// How strong a tone of this pitch is in some sound: its height, if there is nothing else.
func strength(of pitch: Double, in part: ArraySlice<Float>) -> Double {
    var sine = 0.0, cosine = 0.0
    for (index, value) in part.enumerated() {
        let angle = Double(index) * 2 * .pi * pitch / 48_000
        sine += Double(value) * sin(angle); cosine += Double(value) * cos(angle)
    }
    return 2 * (sine * sine + cosine * cosine).squareRoot() / Double(part.count)
}
