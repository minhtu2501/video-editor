// Used by scripts/prepare-music.sh, built together with the engine.
@preconcurrency import AVFoundation
import CryptoKit

let song = URL(filePath: CommandLine.arguments[1]), result = URL(filePath: CommandLine.arguments[2]), id = CommandLine.arguments[3]

/// The same sound as everything the app saves: AAC, 48,000 samples a second, stereo, 128 kbit/s.
func write(_ sound: SoundTrack) throws {
    let file = try AVAudioFile(forWriting: result, settings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: MovieWriter.sampleRate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: MovieWriter.soundBitRate,
    ], commonFormat: .pcmFormatFloat32, interleaved: true)
    try sound.readAll { samples in
        guard !samples.isEmpty else { return }
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(samples.count / 2))!
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        try file.write(from: buffer)
    }
}

/// All of a file, from the first sample to the last, or an error.
func listen(to url: URL) async throws -> (seconds: Double, level: Double, peak: Double) {
    let sound = try await SongFile(url: url).sound
    var loudness = Loudness()
    try sound.readAll { loudness.add($0) }
    guard let level = loudness.level else { throw SongProblem.unreadable }
    return (sound.range.duration.seconds, level, loudness.peak)
}

struct Different: Error, CustomStringConvertible { let description: String }

do {
    let before = try await listen(to: song)
    try write(try await SongFile(url: song).sound)
    let after = try await listen(to: result)
    guard abs(before.seconds - after.seconds) < 0.2, abs(before.level - after.level) < 0.5 else {
        throw Different(description: "it came out as \(after) instead of \(before)")
    }
    let sum = SHA256.hash(data: try Data(contentsOf: result)).map { String(format: "%02x", $0) }.joined()
    print("""
        {
          "id": "\(id)",
          "title": { "en": "", "vi": "" },
          "mood": { "en": "", "vi": "" },
          "author": "",
          "licence": "CC0 1.0 Universal",
          "licenceURL": "https://creativecommons.org/publicdomain/zero/1.0/",
          "source": "",
          "verified": "",
          "loudness": \((after.level * 10).rounded() / 10),
          "peak": \((after.peak * 100).rounded(.up) / 100),
          "sha256": "\(sum)"
        }
        """)
    FileHandle.standardError.write(Data("\(Int(after.seconds.rounded())) seconds\n".utf8))
} catch {
    FileHandle.standardError.write(Data("This song cannot be used: \(error)\n".utf8))
    exit(1)
}
