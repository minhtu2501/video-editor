// Used by scripts/prepare-music.sh, built together with the engine.
@preconcurrency import AVFoundation
import CryptoKit

let song = URL(filePath: CommandLine.arguments[1]), result = URL(filePath: CommandLine.arguments[2]), id = CommandLine.arguments[3]

/// The same sound as everything the app saves: AAC, 48,000 samples a second, stereo, 128 kbit/s.
func write(_ sound: SoundTrack) throws {
    let file = try AVAudioFile(forWriting: result, settings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: MovieWriter.sampleRate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: MovieWriter.soundBitRate,
    ], commonFormat: .pcmFormatFloat32, interleaved: true)
    try sound.read { samples in
        guard !samples.isEmpty else { return true }
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(samples.count / 2))!
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        try file.write(from: buffer)
        return true
    }
}

do {
    try write(try await SongFile(url: song).sound)
    var loudness = Loudness()
    let sound = try await SongFile(url: result).sound
    try sound.read { loudness.add($0); return true }
    guard let level = loudness.level else { throw SongProblem.unreadable }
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
          "loudness": \((level * 10).rounded() / 10),
          "sha256": "\(sum)"
        }
        """)
    FileHandle.standardError.write(Data("\(Int(sound.range.duration.seconds)) seconds\n".utf8))
} catch {
    FileHandle.standardError.write(Data("This song cannot be used: \(error)\n".utf8))
    exit(1)
}
