@preconcurrency import AVFoundation
@testable import EditorCore

/// A finished video, fully decoded: what a player would really show and play.
struct DecodedVideo {
    var markers: [Marker] = []
    var pictureTimes: [CMTime] = []
    /// Brightness just inside the left and top edges, to check the black bars.
    var edges: [(left: Int, top: Int)] = []
    var left: [Float] = []
    var right: [Float] = []
    var duration = CMTime.zero

    /// `sizes` gives the original picture size of each clip number.
    init(_ url: URL, sizes: [Int: CGSize] = [:]) async throws {
        let asset = AVURLAsset(url: url)
        duration = try await asset.load(.duration)
        let video = try await asset.loadTracks(withMediaType: .video)[0]
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: video, outputSettings:
            [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        reader.startReading()
        while let sample = output.copyNextSampleBuffer() {
            guard let picture = CMSampleBufferGetImageBuffer(sample) else { continue }
            // Clips of an unusual shape sit between black bars; try each known shape and accept the one that names itself.
            let shapes = sizes.isEmpty ? [1: CGSize(width: 16, height: 9)] : sizes
            let marker = shapes.map { id, size in
                (id, Marker(reading: picture, in: CGRect(origin: .zero, size: size).applying(Assembly.aspectFit(size))))
            }.first { $0.0 == $0.1.clip || sizes.isEmpty }?.1
            markers.append(marker ?? Marker(clip: -1, frame: -1))
            pictureTimes.append(sample.presentationTimeStamp)
            edges.append((brightness(of: picture, x: 4, y: 540), brightness(of: picture, x: 960, y: 4)))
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
            while left.count < start { left.append(0); right.append(0) }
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
